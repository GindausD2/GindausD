import Foundation
import NaturalLanguage

struct ConnectedSource: Identifiable, Equatable {
    enum Kind: String, CaseIterable {
        case thought = "Thought", note = "Note", fact = "Saved memory", meeting = "Meeting / life event", commitment = "Commitment"
    }

    let id: String
    let kind: Kind
    let title: String
    let text: String
    let date: Date
    var modifiedAt: Date? = nil
    var legacyProject: String? = nil
    var person: String? = nil
    var openCommitment = false

    var searchText: String { [title, String(text.prefix(1500)), person ?? ""].joined(separator: " ") }
}

struct ConnectedProject: Codable, Identifiable, Equatable {
    var id = UUID()
    var name: String
    var archived = false
}

struct ConnectedMemoryState: Codable {
    var projects: [ConnectedProject] = []
    var links: [String: UUID] = [:]
    var important: Set<String> = []
    var dismissed: Set<String> = []
    var suggestionsEnabled = false

    func sources(_ records: [ConnectedSource], project: UUID?) -> [ConnectedSource] {
        guard let project else { return records }
        guard projects.contains(where: { $0.id == project }) else { return [] }
        return records.filter { links[$0.id] == project }
    }

    mutating func removeProject(_ id: UUID) {
        projects.removeAll { $0.id == id }
        links = links.filter { $0.value != id }
    }

    mutating func removeReferences(to id: String) {
        links.removeValue(forKey: id)
        important.remove(id)
        dismissed.remove(id)
    }
}

enum ConnectedMemoryEngine {
    struct Match: Identifiable {
        let source: ConnectedSource
        let reason: String
        let score: Double
        var id: String { source.id }
    }

    struct Theme: Identifiable {
        let term: String
        let sourceIDs: [String]
        var id: String { term }
    }

    private static let ignored: Set<String> = [
        "about", "again", "from", "have", "that", "their", "them", "there", "these", "they", "this", "those", "what",
        "when", "where", "which", "with", "would", "could", "should", "into", "help", "think", "thinking", "max",
        "memory", "memories", "thought", "thoughts", "patterns", "pattern", "ideas", "idea", "connect", "saved",
        "more", "some", "been", "recently", "project", "over", "make", "like", "might", "very", "just", "also", "need"
    ]

    private static func tokens(_ text: String) -> Set<String> {
        let folded = text.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "en_US_POSIX"))
        return Set(folded.split(whereSeparator: { !$0.isLetter && !$0.isNumber })
            .filter { $0.count >= 3 && $0.contains(where: \.isLetter) }
            .map(String.init).filter { !ignored.contains($0) })
    }

    static func search(_ query: String, sources: [ConnectedSource], state: ConnectedMemoryState,
                       project: UUID? = nil, proactive: Bool = false, now: Date = .now,
                       semanticDistance: ((String, String) -> Double?)? = nil) -> [Match] {
        let query = String(query.prefix(400)).trimmingCharacters(in: .whitespacesAndNewlines)
        let words = tokens(query)
        guard !words.isEmpty else { return [] }
        let archived = Set(state.projects.filter(\.archived).map(\.id))
        let candidates = state.sources(sources, project: project).filter { entry in
            guard proactive else { return true }
            return !state.dismissed.contains(entry.id)
                && !(state.links[entry.id].map { archived.contains($0) } ?? false)
        }.sorted { $0.date == $1.date ? $0.id < $1.id : $0.date < $1.date }
        // Bound expensive comparisons while sampling across the whole date range.
        let strideBy = max(1, (candidates.count + 23) / 24)
        var matches: [Match] = []
        for (index, entry) in candidates.enumerated() {
            let titleWords = tokens(entry.title)
            let matching = words.intersection(tokens(entry.searchText))
            let strongLexical = matching.count >= 2 || (words.count <= 2 && !words.intersection(titleWords).isEmpty)
            let sampled = index % strideBy == 0 || (index == candidates.count - 1 && strideBy > 1)
            let distance = !proactive && sampled ? semanticDistance?(query, String(entry.searchText.prefix(480))) : nil
            let semantic = distance.map { $0.isFinite && $0 >= 0 && $0 <= 0.32 } ?? false
            guard proactive ? strongLexical : (!matching.isEmpty || semantic) else { continue }
            let reason = !matching.isEmpty ? "Matches “" + matching.sorted().prefix(3).joined(separator: "”, “") + "”" : "Similar meaning"
            let lexicalScore = Double(matching.count) * 2 + Double(words.intersection(titleWords).count)
            let age = max(0, now.timeIntervalSince(entry.date) / 86_400)
            let score = lexicalScore + (semantic ? 2.5 : 0) + (state.important.contains(entry.id) ? 0.5 : 0) + 0.15 / (1 + age / 30)
            matches.append(Match(source: entry, reason: reason, score: score))
        }
        return matches.sorted { $0.score == $1.score ? $0.id < $1.id : $0.score > $1.score }
    }

    static func recurringThemes(_ sources: [ConnectedSource], calendar: Calendar = .current) -> [Theme] {
        var hits: [String: [ConnectedSource]] = [:]
        for source in sources where source.kind == .thought || source.kind == .note || source.kind == .fact {
            for term in tokens(source.searchText) where term.count >= 5 {
                hits[term, default: []].append(source)
            }
        }
        return hits.compactMap { term, items in
            guard Set(items.map { calendar.startOfDay(for: $0.date) }).count >= 2 else { return nil }
            return Theme(term: term, sourceIDs: items.sorted { $0.date > $1.date }.prefix(5).map(\.id))
        }.sorted { $0.sourceIDs.count == $1.sourceIDs.count ? $0.term < $1.term : $0.sourceIDs.count > $1.sourceIDs.count }
    }

    static func isRequest(_ text: String) -> Bool {
        let value = text.lowercased()
        return ["search my memories", "connect my thoughts", "patterns do you notice", "ideas have i been thinking",
                "combine my previous thoughts", "forgotten to follow up", "show my connected memory"].contains { value.contains($0) }
    }

    static func subject(_ text: String) -> String {
        guard let marker = text.range(of: " about ", options: .caseInsensitive)
                ?? text.range(of: " for ", options: .caseInsensitive) else { return "" }
        return String(text[marker.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
    }
}

@MainActor
enum ConnectedMemoryIndex {
    static func records(scope: String) -> [ConnectedSource] {
        let store = StorageService.shared
        guard store.accountScope == scope, scope != "signed-out", store.usesSavedMemory else { return [] }
        var records: [ConnectedSource] = []
        for thought in ThoughtStore.shared.localThoughts(expectedScope: scope.lowercased()) {
            records.append(.init(id: "thought:" + thought.id.uuidString, kind: .thought,
                                 title: thought.title, text: thought.transcript ?? "", date: thought.createdAt))
        }
        for note in store.loadNotes() {
            records.append(.init(id: "note:" + note.id, kind: .note, title: note.title, text: note.content,
                                 date: note.createdAt, modifiedAt: note.updatedAt))
        }
        for fact in store.recallFacts() {
            records.append(.init(id: "fact:" + fact.id, kind: .fact, title: fact.key, text: fact.value,
                                 date: fact.updatedAt, legacyProject: fact.project))
        }
        for event in store.loadLifeEvents() {
            records.append(.init(id: "event:" + event.id, kind: .meeting, title: event.title, text: event.notes,
                                 date: event.occurredAt, modifiedAt: event.updatedAt, person: event.person))
        }
        if let entries = try? CommitmentStore.shared.entries(scope: scope) {
            for item in entries {
                // Older commitment records do not store a creation date.
                records.append(.init(id: "commitment:" + item.id.uuidString, kind: .commitment,
                                     title: item.task, text: "", date: item.dueDay ?? .distantPast,
                                     person: item.person, openCommitment: item.resolution == .open))
            }
        }
        return records
    }

    static func matches(_ query: String, records: [ConnectedSource], state: ConnectedMemoryState,
                        project: UUID?) -> [ConnectedMemoryEngine.Match] {
        let embedding = NLEmbedding.sentenceEmbedding(for: .english)
        return ConnectedMemoryEngine.search(query, sources: records, state: state, project: project) { lhs, rhs in
            embedding?.distance(between: lhs, and: rhs)
        }
    }
}
