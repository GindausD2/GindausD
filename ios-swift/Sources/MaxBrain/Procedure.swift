import Foundation

enum BrainError: String, LocalizedError, Equatable {
    case access = "Unlock Max with the matching account and enable saved memory."
    case conflict = "This version has changed. Refresh and review it again."
    case invalid = "Choose a short name and up to nine unique read-only steps."
    case missing = "I can't find that saved skill. Open Max Brain to check it."
    case clarify = "I need the exact steps. Choose them in Max Brain before saving."
    case blocked = "This needs permission or a current data source. No action was taken."
    case expired = "That skill expired. Teach it again if you still need it."
    case corrupt = "Max couldn't read the saved data. No changes were made."
    case revoked = "Sharing is unavailable. Check the device, account and pairing code."
    var errorDescription: String? { rawValue }
}

/// These are semantic operations. No scripts, selectors, raw tool arguments or write actions.
enum BrainStep: String, Codable, CaseIterable, Identifiable {
    case open, completed, priorities, decisions, meetings, notes, ideas, preferences, comparison
    var id: String { rawValue }
    var label: String {
        switch self {
        case .open: return "Open tasks"
        case .completed: return "Completed tasks"
        case .priorities: return "Priorities"
        case .decisions: return "Saved facts"
        case .preferences: return "Saved cards"
        case .meetings: return "Meetings"
        case .notes: return "Notes"
        case .ideas: return "Ideas"
        case .comparison: return "Compare prices"
        }
    }
    var required: String {
        switch self {
        case .open, .completed: return "Current tasks and commitments"
        case .priorities: return "Today’s priorities"
        case .comparison: return "Two current prices on the same billing basis"
        default: return "Connected Memory · " + label
        }
    }

    static func parse(_ text: String) -> Self? {
        switch MemoryIdentity.normalize(text) {
        case "open tasks", "unfinished tasks", "open", "outstanding tasks", "commitments", "what s left": return .open
        case "completed tasks", "finished tasks", "done", "what i finished", "completed": return .completed
        case "priorities", "today s priorities": return .priorities
        case "decisions", "project decisions", "saved facts", "facts": return .decisions
        case "saved cards", "preferences": return .preferences
        case "meetings", "meeting notes", "events": return .meetings
        case "notes", "my notes", "documents": return .notes
        case "ideas", "thoughts", "my ideas": return .ideas
        case "compare prices", "prices", "compare subscriptions": return .comparison
        default: return nil
        }
    }
}

struct SkillPlan: Codable, Equatable {
    enum Origin: String, Codable { case instructed, corrected, demonstrated, suggested }
    enum Format: String, Codable, CaseIterable { case report, checklist, emailDraft }
    var name: String
    var steps: [BrainStep]
    var format: Format = .report
    var project: UUID? = nil
    var origin: Origin = .instructed
    var purpose: String { "Prepare \(name) as a \(format.rawValue) using current inputs." }
    var requiredInputs: [String] { steps.map(\.required) }
    var application: String { "Max" }
    var outcome: String { "One section per selected step, in order. Nothing is sent." }
    var condition: String { "Only with current permission and unambiguous data." }
    var verification: String { "Each section must have a current source or an explicit empty result." }
    var key: String { MemoryIdentity.normalize(name) }

    func validate() throws {
        let forbidden = ["password", "passcode", "secret", "token", "credit card", "api key", "delete", "send", "transfer", "purchase", "pay"]
        guard (2...60).contains(name.count), !key.isEmpty, !key.contains(" then "),
              name.unicodeScalars.allSatisfy({ CharacterSet.alphanumerics.union(CharacterSet(charactersIn: " -'’")).contains($0) }),
              !forbidden.contains(where: { MemoryIdentity.mentions($0, in: key) }),
              !name.contains(where: { $0.isNumber }), !steps.isEmpty, steps.count <= BrainStep.allCases.count,
              Set(steps).count == steps.count,
              project == nil || steps.allSatisfy({ [.decisions,.notes,.ideas,.meetings].contains($0) })
        else { throw BrainError.invalid }
    }
}

struct BrainSkill: Codable, Identifiable, Equatable {
    struct Version: Codable, Equatable {
        var number: Int
        var plan: SkillPlan
        var approvedAt: Date
    }
    struct Receipt: Codable, Equatable {
        var version: Int
        var at: Date
        var count: Int
        var occurrence: Date?
        var successful: Bool
    }
    struct Schedule: Codable, Equatable {
        let version: Int
        var next: Date
        let authorizedAt: Date
        let timeZone: String
    }
    let id: UUID
    var current: Version
    var history: [Version] = []
    var receipts: [Receipt] = []
    var schedule: Schedule?
    var expires: Date?
    var plan: SkillPlan { current.plan }
    var version: Int { current.number }
    // Confidence is an evidence label, not an invented probability.
    var confidence: String {
        guard let last = receipts.last, last.version == version else { return "Reviewed" }
        return last.successful ? "Verified on current version" : "Needs review"
    }
    func isActive(_ now: Date) -> Bool { expires.map { now < $0 } ?? true }
}

enum BrainCommand: Equatable {
    case teach(SkillPlan, replacing: Bool)
    case perform(String)
    case clarify
    case list

    static func parse(_ raw: String) -> BrainCommand? {
        guard raw.count < 1600 else { return nil }
        let options: String.CompareOptions = [.regularExpression, .caseInsensitive]
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
            .replacingOccurrences(of: #"^(?:(?:hey )?max[, ]+)?(?:please )?"#, with: "", options: options)
        if text.lowercased().hasPrefix("max1-") { return .clarify }
        let q = MemoryIdentity.normalize(text)
        if ["watch how i do this and remember it", "start teaching", "teach a skill", "teach max a skill"].contains(q) { return .list }
        if ["show my skills", "list my skills", "what skills do you know", "show max brain"].contains(q) { return .list }
        if let prefix = text.range(of: #"^(?:teach (?:max |you )?(?:how to )?(?:prepare |make |create )?|learn (?:a skill called )?|correct |update (?:the )?skill |change (?:the )?skill |when i say (?:prepare |run )?)(?:my |a |the )?"#, options: options) {
            let correction = ["correct ", "update ", "change "].contains { text.lowercased().hasPrefix($0) }
            let content = String(text[prefix.upperBound...])
            guard let divider = content.range(of: #"(?:\s*[:,]\s*| (?:to )?(?:include|use|show|with|means|start with) )"#, options: options) else {
                return q.hasPrefix("teach ") || q.hasPrefix("learn a skill") || q.contains(" skill ") ? .clarify : nil
            }
            let name = String(content[..<divider.lowerBound]).trimmingCharacters(in: .whitespaces)
            let instructions = content[divider.upperBound...].replacingOccurrences(of: #"^(?:include|show|list|use|start with) "#, with: "", options: options)
                .replacingOccurrences(of: #"(?:,\s*(?:and |then )?| (?:and then|and|then) )"#, with: "|", options: options)
            let fields = instructions.components(separatedBy: "|")
            let steps = fields.compactMap(BrainStep.parse)
            guard steps.count == fields.count else { return .clarify }
            let plan = SkillPlan(name: name, steps: steps, origin: correction ? .corrected : .instructed)
            guard (try? plan.validate()) != nil else { return .clarify }
            return .teach(plan, replacing: correction)
        }
        if let prefix = text.range(of: #"^(?:prepare|run|make|generate) (?:the |my )?(?:skill )?"#, options: options) {
            let name = MemoryIdentity.normalize(String(text[prefix.upperBound...]))
            if !name.isEmpty { return .perform(name) }
        }
        return nil
    }
}

/// Collect only explicitly selected, supported semantics. There is no keyboard,
/// coordinate, clipboard or pixel capture. Pausing also drops pending observations.
struct BrainDemonstration {
    enum Phase { case off, teaching, paused }
    private(set) var phase = Phase.off
    private(set) var steps: [BrainStep] = []
    mutating func start() { steps = []; phase = .teaching }
    mutating func pause() { if phase == .teaching { phase = .paused } }
    mutating func resume() { if phase == .paused { phase = .teaching } }
    mutating func cancel() { phase = .off; steps = [] }
    mutating func observe(_ step: BrainStep, authorized: Bool, sensitive: Bool) {
        guard phase == .teaching, authorized, !sensitive, !steps.contains(step) else { return }
        steps.append(step)
    }
    mutating func finish(name: String) throws -> SkillPlan {
        guard phase != .off else { throw BrainError.blocked }
        let plan = SkillPlan(name: name, steps: steps, origin: .demonstrated)
        try plan.validate()
        cancel()
        return plan
    }
}

/// A portable outline, never an identity, credential, permission or runnable skill.
/// Project filters and platform-specific steps cannot silently broaden on import.
enum SkillTemplate {
    private static let steps: [Character: BrainStep] = [
        "O": .open, "C": .completed, "P": .priorities, "N": .notes,
        "F": .decisions, "I": .ideas, "Q": .comparison
    ]
    private static let formats: [Character: SkillPlan.Format] = [
        "R": .report, "C": .checklist, "E": .emailDraft
    ]

    static func encode(_ plan: SkillPlan) throws -> String {
        guard plan.project == nil, (1...7).contains(plan.steps.count),
              Set(plan.steps).count == plan.steps.count,
              let format = formats.first(where: { $0.value == plan.format })?.key
        else { throw BrainError.blocked }
        let ordered = try plan.steps.map { step -> Character in
            guard let key = steps.first(where: { $0.value == step })?.key else { throw BrainError.blocked }
            return key
        }
        return "MAX1-\(format)-" + String(ordered)
    }

    static func decode(_ value: String) throws -> SkillPlan {
        let raw = value.trimmingCharacters(in: CharacterSet(charactersIn: " \r\n\t"))
        guard (8...14).contains(raw.utf8.count), raw.utf8.allSatisfy({ $0 < 128 }),
              raw.hasPrefix("MAX1-") else { throw BrainError.invalid }
        let chars = Array(raw)
        guard chars.count >= 8, chars[6] == "-", let format = formats[chars[5]] else { throw BrainError.invalid }
        let ordered = try chars.dropFirst(7).map { c -> BrainStep in
            guard let step = steps[c] else { throw BrainError.invalid }
            return step
        }
        guard Set(ordered).count == ordered.count else { throw BrainError.invalid }
        return SkillPlan(name: "", steps: ordered, format: format)
    }
}
