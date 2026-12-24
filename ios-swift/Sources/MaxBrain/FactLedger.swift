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

    // A spoken greeting is not consent to select a project called "Max".
    static func withoutGreeting(_ text: String) -> String {
        text.replacingOccurrences(of: #"^\s*(?:hey\s+max\b[\s,!:]*|max\s*[,!:]\s*)"#, with: "",
                                  options: [.regularExpression, .caseInsensitive])
    }

    // Resolve overlapping names by occurrence, not by project creation order.
    // "Max AI" selects one project, but "Max and Max AI" still needs clarification.
    static func matchingProjects(_ projects: [String], in text: String, exact: Bool = false) -> [String] {
        let normalized = normalize(exact ? text : withoutGreeting(text))
        guard !normalized.isEmpty else { return [] }
        let words = normalized.split(separator: " ")
        var seen = Set<String>()
        var matches: [(name: String, span: Range<Int>)] = []
        for name in projects {
            let label = normalize(name)
            guard !label.isEmpty, seen.insert(label).inserted else { continue }
            if exact {
                if label == normalized { return [name] }
                continue
            }
            let parts = label.split(separator: " ")
            guard parts.count <= words.count else { continue }
            for i in 0...(words.count - parts.count) where words[i] == parts[0] {
                let span = i..<(i + parts.count)
                if words[span].elementsEqual(parts) { matches.append((name, span)) }
            }
        }
        matches.sort {
            if $0.span.lowerBound == $1.span.lowerBound {
                return $0.span.upperBound > $1.span.upperBound
            }
            return $0.span.lowerBound < $1.span.lowerBound
        }
        var names = Set<String>()
        var end = 0
        for match in matches where match.span.upperBound > end {
            names.insert(match.name)
            end = match.span.upperBound
        }
        return projects.filter { names.remove($0) != nil }
    }

    static func genericProject(_ text: String) -> Bool {
        ["my project", "this project", "the project", "this app"].contains { mentions($0, in: text) }
    }

    // Match an exact saved label or alias. Never act on a substring or a value.
    static func cue(_ text: String) -> String? {
        var name = normalize(withoutGreeting(text))
        for prefix in ["recall ", "my "] where name.hasPrefix(prefix) {
            name.removeFirst(prefix.count)
        }
        guard !name.isEmpty, name.count <= 120 else { return nil }
        return key(name)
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
