import Combine
import EventKit
import Foundation
import UserNotifications

extension Notification.Name {
    static let maxStartBriefing = Notification.Name("max.start.briefing")
    static let maxWidgetActivate = Notification.Name("max.widget.activate")
    static let maxQuickReply = Notification.Name("max.quick.reply")
}

@MainActor
final class BriefingService: ObservableObject {
    static let shared = BriefingService()
    nonisolated static let notificationID = "max.morning.briefing"
    nonisolated static let userInfoTypeKey = "max_notification_type"
    nonisolated static let briefingTypeValue = "morning_briefing"

    @Published private(set) var schedulingNotice: String?
    private var revision = UUID()
    private var scheduling: Task<Void, Never>?
    private init() {}

    func schedule(hour: Int, minute: Int, requestPermission: Bool = false) {
        guard (0...23).contains(hour), (0...59).contains(minute) else { return }
        let previous = scheduling
        previous?.cancel()
        let id = UUID()
        revision = id
        let scope = StorageService.shared.accountScope
        schedulingNotice = nil
        scheduling = Task {
            await previous?.value
            guard !Task.isCancelled else { return }
            let center = UNUserNotificationCenter.current()
            let allowed: Bool
            if requestPermission {
                allowed = (try? await center.requestAuthorization(options: [.alert, .sound])) == true
            } else {
                let status = await center.notificationSettings().authorizationStatus
                allowed = status == .authorized || status == .provisional || status == .ephemeral
            }
            guard !Task.isCancelled, id == revision, scope == StorageService.shared.accountScope else { return }
            guard allowed else {
                schedulingNotice = "Allow notifications in Settings to receive a briefing alert."
                return
            }
            let content = UNMutableNotificationContent()
            content.title = "Good morning"
            content.body = "Tap to see your morning briefing."
            content.sound = .default
            content.userInfo = [Self.userInfoTypeKey: Self.briefingTypeValue]
            var time = DateComponents()
            time.hour = hour
            time.minute = minute
            let request = UNNotificationRequest(identifier: Self.notificationID, content: content,
                                                trigger: UNCalendarNotificationTrigger(dateMatching: time, repeats: true))
            do {
                try await center.add(request)
                if id != revision || scope != StorageService.shared.accountScope {
                    center.removePendingNotificationRequests(withIdentifiers: [Self.notificationID])
                }
            } catch {
                if id == revision { schedulingNotice = "Couldn’t schedule this time. Check if a previous briefing is still enabled and try again." }
            }
        }
    }

    func cancel() {
        revision = UUID()
        scheduling?.cancel()
        schedulingNotice = nil
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: [Self.notificationID])
    }

    func rescheduleIfNeeded() {
        let settings = StorageService.shared.loadSettings()
        if settings.briefingEnabled { schedule(hour: settings.briefingHour, minute: settings.briefingMinute) }
        else { cancel() }
    }

    struct Snapshot {
        let text: String
        let spoken: String
        let credit: WeatherCredit?
    }

    func snapshot(now: Date = .now) async -> Snapshot {
        let store = StorageService.shared
        let scope = store.accountScope
        let calendar = Calendar.current
        let hour = calendar.component(.hour, from: now)
        let greeting = hour < 12 ? "Good morning" : hour < 17 ? "Good afternoon" : "Good evening"
        let start = calendar.startOfDay(for: now)
        let end = calendar.date(byAdding: .day, value: 1, to: start) ?? now
        var lines = ["\(greeting). Here’s your day at a glance."]
        async let weather = CurrentWeatherService.lookup(requestPermission: false)

        if EKEventStore.authorizationStatus(for: .event) == .fullAccess {
            let eventStore = EKEventStore()
            let predicate = eventStore.predicateForEvents(withStart: start, end: end, calendars: nil)
            let events = eventStore.events(matching: predicate)
                .filter { $0.endDate > now && $0.startDate < end }
                .sorted { $0.startDate < $1.startDate }
            let upcoming = events.prefix(5).map { event in
                let title = event.title ?? "Untitled event"
                return event.isAllDay ? title + " (all day)" : title + " at " + event.startDate.formatted(date: .omitted, time: .shortened)
            }
            lines.append(upcoming.isEmpty ? "Calendar: no more events today." : "Calendar: " + upcoming.joined(separator: "; "))
        } else { lines.append("Calendar: connect Apple Calendar from Your day.") }

        let reminders = store.loadReminders().filter { $0.completedAt == nil && $0.fireDate < end }.sorted { $0.fireDate < $1.fireDate }
        lines.append(reminders.isEmpty ? "Reminders: none due today or overdue." : "Reminders: " + reminders.prefix(5).map(\.title).joined(separator: "; "))

        var credit: WeatherCredit?
        let weatherResult = await weather
        if case .forecast(let report, let source) = weatherResult {
            lines.append(report)
            credit = source
        }
        let spoken = lines.joined(separator: "\n\n")
        if let commitments = try? CommitmentStore.shared.entries(scope: scope) {
            let open = commitments.filter { $0.resolution == .open }.sorted { ($0.dueDay ?? .distantFuture) < ($1.dueDay ?? .distantFuture) }
            if !open.isEmpty {
                lines.append("Open commitments: " + open.prefix(3).map(\.task).joined(separator: "; "))
            }
        }
        return Snapshot(text: lines.joined(separator: "\n\n"), spoken: spoken, credit: credit)
    }
}
