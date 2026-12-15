import CoreLocation
import Foundation
import UIKit
import UserNotifications

@MainActor
enum ReminderActions {
    private static var updating: Set<String> = []

    static func complete(_ reminder: Reminder, scope: String) -> Bool {
        let storage = StorageService.shared
        guard storage.accountScope == scope, !updating.contains(reminder.id), var latest = storage.loadReminders().first(where: { $0.id == reminder.id }), latest.completedAt == nil else { return false }
        latest.completedAt = Date()
        guard storage.updateReminder(latest, accountScope: scope) else { return false }
        removeNotifications(id: reminder.id)
        if UIApplication.shared.applicationState == .active { UINotificationFeedbackGenerator().notificationOccurred(.success) }
        return true
    }

    static func removeNotifications(id: String) {
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: [id])
        center.removeDeliveredNotifications(withIdentifiers: [id])
    }

    static func undo(_ reminder: Reminder, scope: String, requestPermission: Bool = true,
                     schedule: ((UNNotificationRequest) async throws -> Void)? = nil) async -> String? {
        let storage = StorageService.shared
        guard storage.accountScope == scope, !Task.isCancelled,
              var latest = storage.loadReminders().first(where: { $0.id == reminder.id }),
              let completedAt = latest.completedAt else { return "This reminder isn’t completed." }
        guard updating.insert(latest.id).inserted else { return "This reminder is already being updated." }
        defer { updating.remove(latest.id) }

        let center = UNUserNotificationCenter.current()
        let request: UNNotificationRequest?
        switch latest.triggerKind {
        case "context":
            request = nil
        case "location":
            guard let place = storage.loadPlaceVisits().first(where: { $0.id == latest.placeID }),
                  let latitude = place.latitude, let longitude = place.longitude,
                  CLLocationManager().authorizationStatus == .authorizedAlways,
                  CLLocationManager.isMonitoringAvailable(for: CLCircularRegion.self) else {
                return "The saved place or location access is unavailable."
            }
            request = ReminderNotifications.arrivalRequest(for: latest, latitude: latitude, longitude: longitude)
        default:
            request = latest.fireDate > Date() ? ReminderNotifications.request(for: latest, at: latest.fireDate, scope: scope) : nil
        }
        if let request {
            if schedule == nil, !(await canSchedule(center, requestPermission: requestPermission)) {
                return "Allow notifications in Settings to restore this reminder."
            }
            guard storage.accountScope == scope, !Task.isCancelled,
                  storage.loadReminders().contains(where: { $0.id == latest.id && $0.completedAt == completedAt })
            else { return "Your session or reminder changed." }
            do {
                if let schedule { try await schedule(request) } else { try await center.add(request) }
            } catch { return "Max couldn’t restore the alert. The reminder is still completed." }
        }
        guard storage.accountScope == scope, !Task.isCancelled,
              storage.loadReminders().contains(where: { $0.id == latest.id && $0.completedAt == completedAt })
        else {
            if request != nil { removeNotifications(id: latest.id) }
            return "Your session or reminder changed."
        }
        latest.completedAt = nil
        guard storage.updateReminder(latest, accountScope: scope) else {
            if request != nil { removeNotifications(id: latest.id) }
            return "Max couldn’t restore this reminder."
        }
        return nil
    }

    static func canSchedule(_ center: UNUserNotificationCenter, requestPermission: Bool) async -> Bool {
        let status = await center.notificationSettings().authorizationStatus
        if status == .authorized || status == .provisional || status == .ephemeral { return true }
        guard requestPermission, status == .notDetermined else { return false }
        return (try? await center.requestAuthorization(options: [.alert, .sound, .badge])) == true
    }

    static func reschedule(_ reminder: Reminder, to date: Date, scope: String, requestPermission: Bool = true, title: String? = nil,
                           schedule: ((UNNotificationRequest) async throws -> Void)? = nil) async -> String? {
        let storage = StorageService.shared
        let delay = date.timeIntervalSinceNow
        guard storage.accountScope == scope, !Task.isCancelled,
              let latest = storage.loadReminders().first(where: { $0.id == reminder.id }), latest.completedAt == nil,
              delay > 0, delay <= 365 * 86400 else { return "Choose a future time within a year, or reopen this reminder." }
        guard updating.insert(latest.id).inserted else { return "This reminder is already being updated." }
        defer { updating.remove(latest.id) }
        let center = UNUserNotificationCenter.current()
        if schedule == nil {
            guard await canSchedule(center, requestPermission: requestPermission) else { return "Allow notifications in Settings to reschedule." }
        }
        guard storage.accountScope == scope, !Task.isCancelled, date > Date(),
              storage.loadReminders().contains(where: { $0.id == latest.id && $0.completedAt == nil }) else { return "Your session or reminder time changed." }
        var updated = latest
        updated.fireDate = date
        updated.triggerKind = "time"
        updated.contextName = nil
        updated.placeID = nil
        if let title { updated.title = title }
        let request = ReminderNotifications.request(for: updated, at: date, scope: scope)
        do {
            if let schedule { try await schedule(request) } else { try await center.add(request) }
        } catch { return "Couldn't reschedule. Your saved reminder is unchanged." }
        guard storage.accountScope == scope, !Task.isCancelled,
              storage.loadReminders().first(where: { $0.id == latest.id })?.completedAt == nil,
              storage.loadReminders().contains(where: { $0.id == latest.id }) else {
            center.removePendingNotificationRequests(withIdentifiers: [latest.id]); return "Your session or reminder changed."
        }
        guard storage.updateReminder(updated, accountScope: scope) else { center.removePendingNotificationRequests(withIdentifiers: [latest.id]); return "Your reminder changed. Please reopen it." }
        center.removeDeliveredNotifications(withIdentifiers: [latest.id])
        return nil
    }
}
