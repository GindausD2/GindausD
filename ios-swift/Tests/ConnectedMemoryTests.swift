import Foundation
import XCTest
#if MAX_BRAIN_CORE
@testable import MaxBrain
#else
@testable import Max
#endif

final class ConnectedMemoryTests: XCTestCase {
    private func source(_ id: String, _ title: String, _ excerpt: String, date: Date) -> ConnectedSource {
        ConnectedSource(id: id, kind: .thought, title: title, text: excerpt, date: date)
    }

    func testSixMonthOldIdeaWinsOnTopicAndExposesSource() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let old = source("old", "Student subscription", "Offer affordable student pricing for growth.", date: now.addingTimeInterval(-200 * 86_400))
        let new = source("new", "Calendar", "Sync appointment data.", date: now)
        let hits = ConnectedMemoryEngine.search("How can we attract more customers?", sources: [new, old],
                                               state: ConnectedMemoryState(), now: now) { _, candidate in
            candidate.contains("Student") ? 0.21 : 0.63
        }
        XCTAssertEqual(hits.map(\.id), ["old"])
        XCTAssertEqual(hits.first?.source.text, old.text)
        XCTAssertEqual(hits.first?.reason, "Similar meaning")
    }

    func testSearchFiltersProjectBeforeAttemptingSemanticComparison() {
        let a = ConnectedProject(name: "A")
        let b = ConnectedProject(name: "B")
        let sourceA = source("a", "Customer retention", "Pricing idea A", date: .now)
        let sourceB = source("b", "Customer retention", "Pricing idea B", date: .now)
        var state = ConnectedMemoryState()
        state.projects = [a, b]
        state.links = ["a": a.id, "b": b.id]
        var examined: [String] = []
        let hits = ConnectedMemoryEngine.search("customer retention", sources: [sourceA, sourceB], state: state, project: a.id) { _, text in
            examined.append(text)
            return 0.1
        }
        XCTAssertEqual(hits.map(\.id), ["a"])
        XCTAssertFalse(examined.contains { $0.contains("idea B") })
        state.removeProject(a.id)
        XCTAssertTrue(ConnectedMemoryEngine.search("retention", sources: [sourceA, sourceB], state: state, project: a.id).isEmpty)
        XCTAssertEqual(state.links, ["b": b.id])
    }

    func testRepeatSourcesDifferentDaysAndDeletionRemovesThemFromSearchAndThemes() {
        let start = Date(timeIntervalSince1970: 1_790_000_000)
        let a = source("a", "Improve customer retention", "Call long-term customers.", date: start)
        let b = source("b", "Review retention", "Review survey responses.", date: start.addingTimeInterval(7 * 86_400))
        XCTAssertEqual(Set(ConnectedMemoryEngine.recurringThemes([a, b]).first(where: { $0.term == "retention" })?.sourceIDs ?? []), ["a", "b"])
        XCTAssertTrue(ConnectedMemoryEngine.recurringThemes([a]).isEmpty)
        XCTAssertEqual(ConnectedMemoryEngine.search("retention", sources: [a], state: ConnectedMemoryState()).map(\.id), ["a"])
    }

    func testPassiveSuggestionsRequireLexicalEvidenceAndHonorDismissal() {
        let idea = source("a", "Customer retention", "Call longtime customers.", date: .now)
        var state = ConnectedMemoryState()
        XCTAssertTrue(ConnectedMemoryEngine.search("How can we grow?", sources: [idea], state: state, proactive: true) { _, _ in 0.1 }.isEmpty)
        XCTAssertEqual(ConnectedMemoryEngine.search("Customer retention?", sources: [idea], state: state, proactive: true).map(\.id), ["a"])
        state.dismissed.insert("a")
        XCTAssertTrue(ConnectedMemoryEngine.search("Customer retention?", sources: [idea], state: state, proactive: true).isEmpty)
        XCTAssertEqual(ConnectedMemoryEngine.search("Customer retention?", sources: [idea], state: state).map(\.id), ["a"])
    }

    #if !MAX_BRAIN_CORE
    @MainActor
    func testCurrentAccountAndDeletedOriginalSources() throws {
        let store = StorageService.shared
        let previous = store.accountScope
        let account = UUID().uuidString
        store.setAccountScope(account)
        defer { store.setAccountScope(account); store.clearAll(); store.setAccountScope(previous) }
        store.setMemoryEnabled(true, accountScope: account)
        let note = try XCTUnwrap(store.saveNote(title: "Retention plan", content: "Call longtime customers."))
        let key = "note:" + note.id
        let project = ConnectedProject(name: "Growth")
        XCTAssertTrue(store.updateConnectedMemory(scope: account) {
            $0.projects = [project]
            $0.links[key] = project.id
        })
        store.setAccountScope("signed-out")
        XCTAssertTrue(ConnectedMemoryIndex.records(scope: account).isEmpty)
        XCTAssertNil(store.connectedMemoryState(scope: account))
        store.setAccountScope(account)
        XCTAssertTrue(ConnectedMemoryIndex.records(scope: account).contains { $0.id == key })
        XCTAssertTrue(store.deleteNote(id: note.id, accountScope: account))
        XCTAssertFalse(ConnectedMemoryIndex.records(scope: account).contains { $0.id == key })
        XCTAssertNil(store.connectedMemoryState(scope: account)?.links[key])
    }
    #endif
}
