import Foundation

struct FactRevision: Codable, Equatable {
    let value: String
    let updatedAt: Date
    let source: String?
    let supersededAt: Date
}

struct FactLedger: Codable {
    var facts: [UserMemory]
    var transcriptCutoff: Date? = nil
    var generation: UUID? = nil
}

struct FactProposal: Identifiable {
    let id = UUID()
    let account: String
    let key: String
    let project: String?
    let value: String
    let previous: UserMemory?
    let generation: UUID?
}

enum FactResolution {
    case review(FactProposal)
    case clarify(String)
}

enum MemoryIdentity {
    static func normalize(_ value: String) -> String {
        value.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .split { !$0.isLetter && !$0.isNumber }.joined(separator: " ")
    }

    static func key(_ value: String) -> String {
        let normalized = normalize(value)
        switch normalized {
        case "database", "database engine", "database system", "database technology", "database stack": return "database"
        case "architecture", "project architecture", "technical architecture": return "architecture"
        case "job", "current job", "job title", "work role", "current role": return "job"
        case "working hours", "work hours", "working schedule", "work schedule": return "work schedule"
        default: return normalized
        }
    }

    static func mentions(_ name: String, in text: String) -> Bool {
        let name = normalize(name)
        return !name.isEmpty && (" " + normalize(text) + " ").contains(" " + name + " ")
    }

    static func requestsHistory(_ text: String) -> Bool {
        ["before", "previously", "previous version", "used to", "historical", "history", "old version"]
            .contains { mentions($0, in: text) }
    }
}

// MARK: - UserMemory

struct UserMemory: Codable, Identifiable {
    var key: String
    var value: String
    var updatedAt: Date
    var recordID: String? = nil
    var project: String? = nil
    var source: String? = nil
    var revisions: [FactRevision]? = nil

    var id: String { recordID ?? "legacy:" + key }
    var scopeLabel: String { project ?? "Personal" }
}
