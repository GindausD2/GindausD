import Foundation

@MainActor
struct IslandReminderAction {
    enum Change {
        case create(String, Date)
        case reschedule(Reminder, String?, Date)
        case complete(Reminder)
        case cancel(Reminder)
        case undo(Reminder)
    }

    let change: Change
    let scope: String

    var summary: String {
        switch change {
        case let .create(title, date): return "Set ‘\(title)’ for \(Self.display(date))"
        case let .reschedule(reminder, title, date):
            return title == nil ? "Move ‘\(reminder.title)’ to \(Self.display(date))" :
                "Update ‘\(reminder.title)’ to ‘\(title ?? reminder.title)’ for \(Self.display(date))"
        case let .complete(reminder): return "Complete ‘\(reminder.title)’"
        case let .cancel(reminder): return "Cancel ‘\(reminder.title)’"
        case let .undo(reminder): return "Undo completion of ‘\(reminder.title)’"
        }
    }

    static func proposal(input: [String: Any], scope: String) throws -> Self {
        let storage = StorageService.shared
        guard scope == storage.accountScope, !Task.isCancelled else { throw CancellationError() }
        let operation = input["operation"] as? String
        let title = (input["title"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let newTitle = (input["newTitle"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        guard title.count <= 120, newTitle.map({ !$0.isEmpty && $0.count <= 120 }) ?? true else {
            throw IslandVoiceTurn.Notice("Use a reminder name of up to 120 characters.")
        }
        let now = Date()
        let iso = ISO8601DateFormatter()
        let absolute = (input["fireAt"] as? String).flatMap(iso.date(from:))
        let relative = (input["minutesFromNow"] as? String).flatMap(Double.init)
        let date = input["fireAt"] != nil && input["minutesFromNow"] != nil ? nil :
            absolute ?? relative.flatMap { $0.isFinite ? now.addingTimeInterval($0 * 60) : nil }

        if operation == "create" {
            guard !title.isEmpty, let date, date > now, date.timeIntervalSince(now) <= 365 * 86400 else {
                throw IslandVoiceTurn.Notice("Tell me what to remind you about and a future time within a year.")
            }
            return Self(change: .create(title, date), scope: scope)
        }
        let reminders = storage.loadReminders()
        if operation == "undo" {
            guard let recent = reminders.filter({ $0.completedAt != nil }).max(by: {
                ($0.completedAt ?? .distantPast, $0.id) < ($1.completedAt ?? .distantPast, $1.id)
            }) else { throw IslandVoiceTurn.Notice("There’s no completed reminder to undo.") }
            return Self(change: .undo(recent), scope: scope)
        }

        let matches = reminders.filter {
            $0.completedAt == nil && $0.title.compare(title, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
        }
        guard !title.isEmpty, matches.count == 1, let match = matches.first else {
            throw IslandVoiceTurn.Notice(matches.isEmpty ? "Which reminder should I change?" :
                "Several reminders have that name. Open Reminders in Max to choose one.")
        }
        let change: Change
        switch operation {
        case "complete": change = .complete(match)
        case "cancel": change = .cancel(match)
        case "edit", "reschedule":
            let isTimed = match.triggerKind == nil || match.triggerKind == "time"
            let proposedDate = date ?? (operation == "edit" && newTitle != nil && isTimed && input["fireAt"] == nil &&
                                        input["minutesFromNow"] == nil ? match.fireDate : nil)
            guard let proposedDate, proposedDate > now, proposedDate.timeIntervalSince(now) <= 365 * 86400 else {
                throw IslandVoiceTurn.Notice("Choose a future time within a year.")
            }
            change = .reschedule(match, newTitle, proposedDate)
        default: throw IslandVoiceTurn.Notice("Tell me how you’d like to change the reminder.")
        }
        return Self(change: change, scope: scope)
    }

    func apply() async -> String {
        let storage = StorageService.shared
        guard storage.accountScope == scope, !Task.isCancelled else { return "Your session changed." }
        let success: String
        switch change {
        case let .create(title, date):
            let result = await ToolsService.shared.scheduleConfirmedIslandReminder(title: title, date: date, scope: scope)
            if let error = result { return error }
            return "Reminder set for \(Self.display(date))."
        case let .complete(reminder):
            guard unchanged(reminder), ReminderActions.complete(reminder, scope: scope) else { return "This reminder changed. Please try again." }
            success = "Marked ‘\(reminder.title)’ complete."
        case let .cancel(reminder):
            guard unchanged(reminder), storage.deleteReminder(id: reminder.id) else { return "This reminder changed. Please try again." }
            success = "Cancelled ‘\(reminder.title)’."
        case let .reschedule(reminder, title, date):
            guard unchanged(reminder) else { return "This reminder changed. Please try again." }
            if let error = await ReminderActions.reschedule(reminder, to: date, scope: scope, requestPermission: false, title: title) {
                return error
            }
            success = "Updated ‘\(title ?? reminder.title)’ for \(Self.display(date))."
        case let .undo(reminder):
            guard unchanged(reminder) else { return "This reminder changed. Please try again." }
            if let error = await ReminderActions.undo(reminder, scope: scope, requestPermission: false) { return error }
            success = "Reopened ‘\(reminder.title)’."
        }
        guard storage.accountScope == scope else { return "Your session changed." }
        let status: String
        switch change {
        case .complete: status = "Reminder completed"
        case .cancel: status = "Reminder cancelled"
        case .undo: status = "Reminder reopened"
        case .create, .reschedule: status = "Reminder updated"
        }
        LiveActivityService.shared.showToolCard(.init(kind: .reminder, line1: status, line2: "", iconName: "checkmark.circle.fill"))
        return success
    }

    private func unchanged(_ expected: Reminder) -> Bool {
        StorageService.shared.loadReminders().contains {
            $0.id == expected.id && $0.title == expected.title && $0.fireDate == expected.fireDate &&
            $0.completedAt == expected.completedAt && $0.triggerKind == expected.triggerKind
        }
    }

    private static func display(_ date: Date) -> String {
        date.formatted(.dateTime.weekday(.wide).month().day().hour().minute())
    }
}
