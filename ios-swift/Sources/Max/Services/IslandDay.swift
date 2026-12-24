import Foundation

/// Project saved items into a small, account-local summary. A promise isn't
/// evidence of delivery. Only the user's recorded resolution counts.
struct IslandDay {
    enum Filter: Equatable { case open, completed, both }

    let outstanding: [String]
    let done: [String]
    let emailCount: Int

    init(priorities: [DailyPriority], reminders: [Reminder], promises: [Commitment],
         today: Bool = false, now: Date = .now, calendar: Calendar = .current) {
        var pending = [String]()
        var complete = [String]()
        var emails = 0
        let end = calendar.dateInterval(of: .day, for: now)?.end ?? now
        func isToday(_ value: Date?) -> Bool {
            guard let value else { return false }
            return calendar.isDate(value, inSameDayAs: now)
        }
        for item in promises.sorted(by: { ($0.dueDay ?? .distantFuture) < ($1.dueDay ?? .distantFuture) }) {
            let title = "\(item.person) · \(item.task)"
            switch item.resolution {
            case .open:
                let due = item.dueDay ?? item.reminderDate
                guard !today || due.map({ $0 < end }) == true else { continue }
                pending.append(title)
                if (due ?? .distantPast) < end && Self.isEmail(item.task) { emails += 1 }
            case .completed:
                if !today || isToday(item.completedAt) { complete.append(title) }
            case .cancelled: break
            }
        }
        for item in priorities {
            if item.completed { complete.append(item.title) }
            else { pending.append(item.title) }
        }
        let sorted = reminders.sorted { ($0.completedAt ?? $0.fireDate) > ($1.completedAt ?? $1.fireDate) }
        for item in sorted where item.completedAt != nil && (!today || isToday(item.completedAt)) {
            complete.append(item.title)
        }
        for item in sorted.reversed() where item.completedAt == nil && (!today || item.fireDate < end) {
            pending.append(item.title)
        }
        outstanding = pending
        done = complete
        emailCount = emails
    }

    static func isEmail(_ task: String) -> Bool {
        task.range(of: #"\b(?:e[- ]?mail(?:s|ing)?|send (?:a |an |the )?mail)\b"#,
                   options: [.regularExpression, .caseInsensitive]) != nil
    }

    static func filter(_ text: String) -> Filter? {
        let q = text.lowercased().replacingOccurrences(of: "’", with: "'")
            .replacingOccurrences(of: #"^(?:hey\s+)?(?:max[, ]+)?(?:please\s+)?"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: .punctuationCharacters.union(.whitespacesAndNewlines))
        let normalized = q.replacingOccurrences(of: #" (?:for )?today$"#, with: "", options: .regularExpression).replacingOccurrences(of: ",", with: "")
        switch normalized {
        case "what haven't i finished", "what have i not finished", "what's left", "what is left",
             "what do i still need to do", "what's unfinished", "what's pending", "what haven't i done",
             "what is still open", "what's still open", "what do i have left", "what did i miss": return .open
        case "what have i finished", "what did i finish", "what have i done", "what did i do",
             "what have i completed", "what did i complete", "what's done": return .completed
        case "recap", "my recap", "daily recap", "recap my day", "give me a recap", "how's my day going",
             "what have i finished and what haven't i finished",
             "what haven't i finished and what have i finished": return .both
        default: return nil
        }
    }

    @MainActor static func load(scope: String, today: Bool = false) throws -> Self {
        let store = StorageService.shared
        guard store.accountScope == scope, !Task.isCancelled else { throw CancellationError() }
        return try Self(priorities: store.loadPriorities(), reminders: store.loadReminders(scope: scope),
                        promises: CommitmentStore.shared.entries(scope: scope), today: today)
    }

    func summary(_ filter: Filter, titles: Bool) -> ToolCard {
        var card = ToolCard(kind: .recap, line1: "Your day", line2: "", iconName: "checklist")
        func preview(_ s: String?) -> String? { s.map { String($0.unicodeScalars.prefix(48)) } }
        card.recap = .init(open: outstanding.count, done: done.count,
                           openTitle: titles && filter != .completed ? preview(outstanding.first) : nil,
                           doneTitle: titles && filter != .open ? preview(done.first) : nil)
        if filter == .completed { card.line1 = "Completed" }
        if filter == .open { card.line1 = "Still open" }
        return card
    }

    func response(_ filter: Filter) -> String {
        // Never forward private titles to a remote speech service.
        switch filter {
        case .open: return outstanding.isEmpty ? "No open tasks in Max." : "You have \(outstanding.count) open in Max."
        case .completed: return "You’ve marked \(done.count) complete in Max."
        case .both: return "You have \(outstanding.count) open and \(done.count) completed in Max."
        }
    }
}
