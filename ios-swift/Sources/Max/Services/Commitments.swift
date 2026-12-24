import Foundation
import UserNotifications

struct Commitment: Codable, Identifiable, Equatable {
    enum Resolution: String, Codable { case open, completed, cancelled }
    let id: UUID
    var person: String
    var task: String
    var dueDay: Date?
    var resolution: Resolution = .open
    var completedAt: Date?
    var reminderDate: Date?
    var schedulingFailed = false

    init(id: UUID = UUID(), person: String = "", task: String = "", dueDay: Date? = nil) {
        self.id = id
        self.person = person
        self.task = task
        self.dueDay = dueDay
    }

    var notificationID: String { "max.commitment." + id.uuidString }

    func status(pending: Set<String>, now: Date = .now) -> String {
        switch resolution {
        case .completed: return "Completed"
        case .cancelled: return "Cancelled"
        case .open:
            if schedulingFailed { return "Reminder failed" }
            if let reminderDate {
                if reminderDate <= now { return "Reminder time passed" }
                if pending.contains(notificationID) { return "Scheduled" }
                return "Reminder no longer scheduled"
            }
            return "Pending"
        }
    }
}

enum CommitmentCommand {
    /// Accept only first-person declarations, and always present an editable draft.
    static func draft(_ input: String, now: Date = .now, calendar: Calendar = .current) -> Commitment? {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (1...600).contains(text.count), !text.hasSuffix("?") else { return nil }
        let pattern = #"^(?:hey\s+)?(?:max[,!:]?\s+)?(?:remember\s+(?:that\s+)?)?i\s+promised\s+(.+?)\s+(?:that\s+i\s+(?:would|will)|i['’](?:d|ll)|i\s+(?:would|will)|to)\s+(.+?)\s*[.!]*$"#
        guard let expression = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
              let result = expression.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let personRange = Range(result.range(at: 1), in: text),
              let taskRange = Range(result.range(at: 2), in: text) else { return nil }
        var task = String(text[taskRange])
        var due: Date?
        let weekdays = ["sunday", "monday", "tuesday", "wednesday", "thursday", "friday", "saturday"]
        let words = task.split(whereSeparator: \.isWhitespace)
        if let last = words.last {
            let day = last.lowercased()
            let start = calendar.startOfDay(for: now)
            let offset: Int?
            if day == "today" { offset = 0 }
            else if day == "tomorrow" { offset = 1 }
            else if let index = weekdays.firstIndex(of: day) {
                let delta = (index + 1 - calendar.component(.weekday, from: start) + 7) % 7
                offset = delta
            } else { offset = nil }
            let hasDayMarker = words.count > 2 && ["on", "by"].contains(words[words.count - 2].lowercased())
            // Leave qualified dates such as “next Friday” in the text to review manually.
            if let offset, hasDayMarker || (day == "today" || day == "tomorrow") {
                due = calendar.date(byAdding: .day, value: offset, to: start)
                task = words.dropLast(hasDayMarker ? 2 : 1).joined(separator: " ")
            }
        }
        return Commitment(person: String(text[personRange]), task: task, dueDay: due)
    }
}

@MainActor
final class CommitmentStore {
    static let shared = CommitmentStore()
    enum Failure: LocalizedError {
        case account, invalid, duplicate, changed, time, permission, schedule
        var errorDescription: String? {
            switch self {
            case .account: return "The account changed. Open Commitments again."
            case .invalid: return "Enter the person and what you promised."
            case .duplicate: return "This commitment is already open. Find it in Your day to make changes."
            case .changed: return "This commitment changed. Reload it before trying again."
            case .time: return "Choose a future reminder time within a year."
            case .permission: return "Allow notifications in Settings, then retry."
            case .schedule: return "iPhone couldn’t schedule the reminder. Try again."
            }
        }
    }

    private let directory: URL
    private let currentScope: @MainActor () -> String
    private let schedule: @MainActor (Commitment, Date) async throws -> Void
    private let cancel: @MainActor ([String]) -> Void
    private var inFlight: Set<UUID> = []
    private var accountRevision = UUID()

    init(directory: URL = URL.applicationSupportDirectory.appendingPathComponent("MaxCommitments", isDirectory: true),
         currentScope: @escaping @MainActor () -> String = { StorageService.shared.accountScope },
         schedule: @escaping @MainActor (Commitment, Date) async throws -> Void = { entry, date in
             try await CommitmentStore.scheduleNotification(entry, date: date)
         },
         cancel: @escaping @MainActor ([String]) -> Void = { ids in
             let center = UNUserNotificationCenter.current()
             center.removePendingNotificationRequests(withIdentifiers: ids)
             center.removeDeliveredNotifications(withIdentifiers: ids)
         }) {
        self.directory = directory
        self.currentScope = currentScope
        self.schedule = schedule
        self.cancel = cancel
    }

    func entries(scope: String) throws -> [Commitment] {
        try verify(scope)
        return try read(scope)
    }

    func save(_ draft: Commitment, scope: String, replacing original: Commitment? = nil) throws {
        try verify(scope)
        var values = try read(scope)
        var entry = draft
        entry.person = entry.person.trimmingCharacters(in: .whitespacesAndNewlines)
        entry.task = entry.task.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (1...120).contains(entry.person.count), (1...500).contains(entry.task.count) else { throw Failure.invalid }
        guard !inFlight.contains(entry.id) else { throw Failure.changed }
        if values.contains(where: {
            $0.id != entry.id && $0.resolution == .open && $0.dueDay == entry.dueDay &&
            $0.person.caseInsensitiveCompare(entry.person) == .orderedSame &&
            $0.task.caseInsensitiveCompare(entry.task) == .orderedSame
        }) { throw Failure.duplicate }
        if let original {
            guard let index = values.firstIndex(of: original), original.id == entry.id, original.resolution == .open else { throw Failure.changed }
            // A previously confirmed notification time must be reviewed again when the deadline changes.
            let dueChanged = entry.dueDay != original.dueDay
            entry.resolution = original.resolution
            entry.reminderDate = dueChanged ? nil : original.reminderDate
            entry.schedulingFailed = dueChanged ? false : original.schedulingFailed
            values[index] = entry
            try write(values, scope: scope)
            if dueChanged { cancel([entry.notificationID]) }
        } else {
            guard !values.contains(where: { $0.id == entry.id }), values.count < 500 else { throw Failure.changed }
            entry.resolution = .open
            entry.reminderDate = nil
            entry.schedulingFailed = false
            try write([entry] + values, scope: scope)
        }
    }

    func resolve(_ entry: Commitment, as resolution: Commitment.Resolution, scope: String) throws {
        try verify(scope)
        var values = try read(scope)
        guard resolution != .open, entry.resolution == .open, !inFlight.contains(entry.id),
              let index = values.firstIndex(of: entry) else { throw Failure.changed }
        values[index].resolution = resolution
        values[index].completedAt = resolution == .completed ? .now : nil
        values[index].reminderDate = nil
        values[index].schedulingFailed = false
        try write(values, scope: scope)
        cancel([entry.notificationID])
    }

    func delete(_ entry: Commitment, scope: String) throws {
        try verify(scope)
        var values = try read(scope)
        guard !inFlight.contains(entry.id), let index = values.firstIndex(of: entry) else { throw Failure.changed }
        values.remove(at: index)
        try write(values, scope: scope)
        cancel([entry.notificationID])
        _ = StorageService.shared.updateConnectedMemory(scope: scope) {
            $0.removeReferences(to: "commitment:" + entry.id.uuidString)
        }
    }

    func removeReminder(_ entry: Commitment, scope: String) throws {
        try verify(scope)
        var values = try read(scope)
        guard !inFlight.contains(entry.id), let index = values.firstIndex(of: entry), entry.resolution == .open else { throw Failure.changed }
        values[index].reminderDate = nil
        values[index].schedulingFailed = false
        try write(values, scope: scope)
        cancel([entry.notificationID])
    }

    func reconcileRequests(scope: String) {
        guard let values = try? entries(scope: scope) else { return }
        let unused = values.filter { $0.reminderDate == nil && !inFlight.contains($0.id) }
        cancel(unused.map(\.notificationID))
    }

    func confirmReminder(_ entry: Commitment, date: Date, scope: String) async throws {
        try verify(scope)
        guard (1...31_536_000).contains(date.timeIntervalSinceNow) else { throw Failure.time }
        guard entry.resolution == .open, entry.reminderDate.map({ $0 <= .now }) ?? true,
              try read(scope).contains(entry), inFlight.insert(entry.id).inserted else { throw Failure.changed }
        defer { inFlight.remove(entry.id) }
        let expectedRevision = accountRevision
        do {
            try await schedule(entry, date)
            try Task.checkCancellation()
            try verify(scope)
            guard expectedRevision == accountRevision else { throw Failure.account }
            var values = try read(scope)
            guard let index = values.firstIndex(of: entry) else { throw Failure.changed }
            values[index].reminderDate = date
            values[index].schedulingFailed = false
            try write(values, scope: scope)
        } catch {
            // An OS request may already exist even when the account or disk write changed.
            cancel([entry.notificationID])
            if currentScope() == scope, expectedRevision == accountRevision, var values = try? read(scope), let index = values.firstIndex(of: entry) {
                values[index].reminderDate = nil
                values[index].schedulingFailed = true
                try? write(values, scope: scope)
            }
            throw error
        }
    }

    func deactivate(scope: String) {
        accountRevision = UUID()
        // No personal content is ever in the OS notification.
        if let values = try? read(scope) { cancel(values.map(\.notificationID)) }
    }

    func erase(scope: String) throws {
        deactivate(scope: scope)
        do { try FileManager.default.removeItem(at: file(scope)) }
        catch let error as CocoaError where error.code == .fileNoSuchFile {}
    }

    private func verify(_ scope: String) throws {
        guard !scope.isEmpty, scope != "signed-out", currentScope() == scope else { throw Failure.account }
    }

    private func file(_ scope: String) -> URL {
        let name = Data(scope.utf8).base64EncodedString().replacingOccurrences(of: "/", with: "_")
        return directory.appendingPathComponent(name + ".json")
    }

    private func read(_ scope: String) throws -> [Commitment] {
        do { return try JSONDecoder().decode([Commitment].self, from: Data(contentsOf: file(scope))) }
        catch let error as CocoaError where error.code == .fileReadNoSuchFile { return [] }
    }

    private func write(_ values: [Commitment], scope: String) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try JSONEncoder().encode(values).write(to: file(scope), options: [.atomic, .completeFileProtection])
        if self === CommitmentStore.shared, currentScope() == StorageService.shared.accountScope {
            LiveActivityService.shared.refreshFollowUps()
        }
    }

    private static func scheduleNotification(_ entry: Commitment, date: Date) async throws {
        let center = UNUserNotificationCenter.current()
        guard try await center.requestAuthorization(options: [.alert, .sound]) else { throw Failure.permission }
        try Task.checkCancellation()
        guard date.timeIntervalSinceNow >= 1 else { throw Failure.time }
        let content = UNMutableNotificationContent()
        content.title = "Max reminder"
        content.body = "Open Max to review your commitment."
        content.sound = .default
        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: date.timeIntervalSinceNow, repeats: false)
        do {
            try await center.add(UNNotificationRequest(identifier: entry.notificationID, content: content, trigger: trigger))
            let requests = await center.pendingNotificationRequests()
            guard requests.contains(where: { $0.identifier == entry.notificationID }) else { throw Failure.schedule }
        } catch { throw Failure.schedule }
    }
}
