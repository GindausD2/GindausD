import Foundation
import NaturalLanguage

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
        for card in store.loadMemoryCards() {
            records.append(.init(id: "card:" + card.id, kind: .preference, title: card.category.label,
                                 text: card.content, date: card.createdAt, modifiedAt: card.updatedAt))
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
