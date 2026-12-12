import EventKit
import Foundation

@MainActor
struct IslandCalendarChange {
    enum Operation: String { case create, reschedule, cancel }

    let operation: Operation
    let scope: String
    let title: String
    let start: Date
    let end: Date
    let eventID: String?
    let originalStart: Date?

    var summary: String {
        switch operation {
        case .create: return "Add ‘\(title)’ on \(Self.display(start))"
        case .reschedule: return "Move ‘\(title)’ to \(Self.display(start))"
        case .cancel: return "Cancel ‘\(title)’ on \(Self.display(start))"
        }
    }

    static func proposal(input: [String: Any], scope: String) throws -> Self {
        guard StorageService.shared.accountScope == scope, !Task.isCancelled else { throw CancellationError() }
        guard EKEventStore.authorizationStatus(for: .event) == .fullAccess else {
            throw IslandVoiceTurn.Notice("Open Max and give it full Calendar access before changing an event.")
        }
        let title = (input["title"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty, title.count <= 160,
              let action = input["action"] as? String, let operation = Operation(rawValue: action) else {
            throw IslandVoiceTurn.Notice("Tell me the event name and what you’d like to do.")
        }
        let formatter = ISO8601DateFormatter()
        let date = (input["startISO"] as? String).flatMap(formatter.date(from:))
        let now = Date()
        let store = EKEventStore()
        if operation == .create {
            guard let start = date, start > now,
                  let raw = input["durationMinutes"] as? String, let minutes = Int(raw), (1...1440).contains(minutes) else {
                throw IslandVoiceTurn.Notice("Tell me the start time and how long the event should last.")
            }
            return Self(operation: operation, scope: scope, title: title, start: start,
                        end: start.addingTimeInterval(Double(minutes) * 60), eventID: nil, originalStart: nil)
        }

        let until = Calendar.current.date(byAdding: .day, value: 30, to: now) ?? now
        let original = (input["originalStartISO"] as? String).flatMap(formatter.date(from:))
        let matches = store.events(matching: store.predicateForEvents(withStart: now, end: until, calendars: nil)).filter { event in
            event.title?.caseInsensitiveCompare(title) == .orderedSame && !event.isAllDay &&
            (original.map { abs(event.startDate.timeIntervalSince($0)) < 60 } ?? true)
        }
        guard matches.count == 1, let event = matches.first, let id = event.eventIdentifier,
              event.calendar?.allowsContentModifications == true else {
            throw IslandVoiceTurn.Notice(matches.count > 1 ? "That title matches multiple events. Which date and time should I use?" :
                                            "I couldn’t find a matching event I can change in the next 30 days.")
        }
        let start: Date
        if operation == .reschedule {
            guard let date, date > now else { throw IslandVoiceTurn.Notice("What is the new date and time?") }
            start = date
        } else {
            start = event.startDate
        }
        return Self(operation: operation, scope: scope, title: event.title ?? title, start: start,
                    end: start.addingTimeInterval(event.endDate.timeIntervalSince(event.startDate)),
                    eventID: id, originalStart: event.startDate)
    }

    func apply() -> String {
        guard StorageService.shared.accountScope == scope, !Task.isCancelled,
              EKEventStore.authorizationStatus(for: .event) == .fullAccess else { return "Your session or Calendar access changed." }
        let store = EKEventStore()
        do {
            if operation == .create {
                guard start > Date(), let calendar = store.defaultCalendarForNewEvents else {
                    return "Choose a future start time and set a writable default calendar."
                }
                let window = store.predicateForEvents(withStart: start.addingTimeInterval(-60), end: end, calendars: [calendar])
                guard !store.events(matching: window).contains(where: {
                    $0.title?.caseInsensitiveCompare(title) == .orderedSame && abs($0.startDate.timeIntervalSince(start)) < 60
                }) else { return "You already have an event with that name at this time." }
                let event = EKEvent(eventStore: store)
                event.calendar = calendar
                event.title = title
                event.startDate = start
                event.endDate = end
                try store.save(event, span: .thisEvent)
                return report("Event added")
            }

            guard let eventID, let originalStart, let event = store.event(withIdentifier: eventID),
                  event.title == title, event.startDate == originalStart, event.calendar?.allowsContentModifications == true else {
                return "That event changed since your review. Ask Max to find it again."
            }
            if operation == .cancel {
                try store.remove(event, span: .thisEvent)
                return report("Event cancelled")
            }
            guard start > Date() else { return "Choose a future start time." }
            event.startDate = start
            event.endDate = end
            try store.save(event, span: .thisEvent)
            return report("Event moved")
        } catch {
            return "Calendar couldn’t complete that change."
        }
    }

    private func report(_ status: String) -> String {
        LiveActivityService.shared.showToolCard(.init(kind: .calendar, line1: status,
                                                       line2: "\(title) · \(Self.display(start))", iconName: "calendar.badge.checkmark"))
        return "\(status). \(title), \(Self.display(start))."
    }

    private static func display(_ date: Date) -> String {
        date.formatted(.dateTime.weekday(.wide).month().day().hour().minute())
    }
}
