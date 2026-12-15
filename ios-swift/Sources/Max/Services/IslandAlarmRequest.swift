import Foundation

enum IslandAlarmRequest: Equatable {
    case timer(Date)
    case alarm(Date)
    case cancelTimer
    case cancelAlarm
    case missingTime

    static func parse(_ transcription: String, now: Date = .now, calendar: Calendar = .current) -> Self? {
        let clean = transcription.lowercased().trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
        let text = clean.replacingOccurrences(of: #"^(?:hey max[, ]+|max[, ]+)"#, with: "", options: .regularExpression)
        if ["cancel timer", "cancel my timer", "cancel the timer"].contains(text) { return .cancelTimer }
        if ["cancel alarm", "cancel my alarm", "cancel the alarm"].contains(text) { return .cancelAlarm }

        let timers = ["set a timer for ", "set timer for ", "start a timer for ", "start timer for "]
        if let prefix = timers.first(where: text.hasPrefix) {
            let parts = text.dropFirst(prefix.count).split(separator: " ")
            guard parts.count == 2 else { return .missingTime }
            let words = ["one": 1.0, "two": 2, "three": 3, "four": 4, "five": 5, "six": 6,
                         "seven": 7, "eight": 8, "nine": 9, "ten": 10, "fifteen": 15, "thirty": 30]
            guard let amount = Double(parts[0]) ?? words[String(parts[0])],
                  amount.isFinite, amount > 0 else { return .missingTime }
            let multiplier: Double
            switch parts[1] {
            case "second", "seconds": multiplier = 1
            case "minute", "minutes": multiplier = 60
            case "hour", "hours": multiplier = 3600
            default: return .missingTime
            }
            let seconds = amount * multiplier
            guard seconds >= 1, seconds <= 86400 else { return .missingTime }
            return .timer(now.addingTimeInterval(seconds))
        }

        let alarms = ["set an alarm for ", "set alarm for "]
        guard let prefix = alarms.first(where: text.hasPrefix) else { return nil }
        let timeText = String(text.dropFirst(prefix.count))
        let tomorrow = timeText.hasPrefix("tomorrow ")
        let trimmed = timeText.replacingOccurrences(of: #"^(?:(?:tomorrow|today) )?(?:at )?"#, with: "", options: .regularExpression)
        let time = trimmed.replacingOccurrences(of: ".", with: "").replacingOccurrences(of: " ", with: "")
        let formats = time.hasSuffix("am") || time.hasSuffix("pm") ? ["ha", "h:mma"] : ["HH:mm"]
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = calendar.timeZone
        formatter.isLenient = false
        guard let clock = formats.lazy.compactMap({ format -> Date? in
            formatter.dateFormat = format
            return formatter.date(from: time)
        }).first, let day = calendar.date(byAdding: .day, value: tomorrow ? 1 : 0, to: now),
              let due = calendar.date(bySettingHour: calendar.component(.hour, from: clock),
                                      minute: calendar.component(.minute, from: clock), second: 0, of: day),
              due > now else { return .missingTime }
        return .alarm(due)
    }

    @MainActor
    func execute(scope: String) async -> String {
        guard StorageService.shared.accountScope == scope, !Task.isCancelled else { return "Your session changed." }
        let store = ThoughtStore.shared
        if self == .missingTime { return "Give me a future time with AM or PM, or a timer length in seconds, minutes, or hours." }
        if self == .cancelTimer || self == .cancelAlarm {
            let timer = self == .cancelTimer
            let matches = store.standaloneAlarms.filter { ($0.label == "Max timer") == timer }
            guard matches.count == 1, let alert = matches.first else {
                return matches.isEmpty ? "There’s no active \(timer ? "timer" : "alarm") in Max." : "Open Alarms in Max to choose one to cancel."
            }
            do { try store.cancelAlert(alert) }
            catch { return "Max couldn’t cancel that alert." }
            let status = timer ? "Timer cancelled" : "Alarm cancelled"
            LiveActivityService.shared.showToolCard(.init(kind: .alarm, line1: status, line2: "", iconName: "checkmark.circle"))
            return status
        }
        let timer: Bool
        let date: Date
        switch self {
        case .timer(let when): timer = true; date = when
        case .alarm(let when): timer = false; date = when
        default: return "Tell me the time for the alert."
        }
        let label = timer ? "Max timer" : "Max alarm"
        let savedScope = scope.lowercased()
        do {
            try ThoughtAlertScheduler.requirePreauthorizedAlarm()
            let id = UUID()
            try await store.scheduleAlert(for: id, kind: .alarm, date: date, scope: savedScope, label: label)
            guard !Task.isCancelled, StorageService.shared.accountScope == scope else { return "Your session changed." }
            guard let scheduled = store.alert(for: id, kind: .alarm),
                  try ThoughtAlertScheduler.hasAlarm(id: scheduled.id) else { return "Max couldn’t verify the alarm with iOS." }
            let time = date.formatted(date: .abbreviated, time: .shortened)
            var card = ToolCard(kind: .alarm, line1: timer ? "Timer started" : "Alarm set", line2: time, iconName: timer ? "timer" : "alarm")
            if timer { card.countdownUntil = date }
            LiveActivityService.shared.showToolCard(card)
            return timer ? "Timer started. It’s due at \(date.formatted(date: .omitted, time: .shortened))." : "Alarm set for \(time)."
        } catch {
            return error.localizedDescription
        }
    }
}
