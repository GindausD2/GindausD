import Foundation
import XCTest
@testable import Max

@MainActor
final class AdvancedMemoryTests: XCTestCase {
    private func isolated(_ body: (StorageService, String) async throws -> Void) async rethrows {
        let store = StorageService.shared
        let previous = store.accountScope
        let scope = "memory-v2-" + UUID().uuidString
        store.setAccountScope(scope)
        defer {
            FactApproval.shared.cancel()
            for key in UserDefaults.standard.dictionaryRepresentation().keys where key.hasPrefix("max.account.\(scope).") {
                UserDefaults.standard.removeObject(forKey: key)
            }
            store.setAccountScope(previous)
        }
        try await body(store, scope)
    }

    private func proposal(_ store: StorageService, key: String = "database", value: String,
                          project: String? = nil, text: String? = nil) throws -> FactProposal {
        guard case .review(let result) = store.resolveFact(key: key, value: value, project: project, userText: text) else {
            throw NSError(domain: "AdvancedMemoryTests", code: 1)
        }
        return result
    }

    func testCorrectionSurvivesStorageReloadAndHistoryIsExplicit() async throws {
        try await isolated { store, _ in
            let original = try proposal(store, value: "PostgreSQL", project: "Project A")
            let id = try XCTUnwrap(store.saveApprovedFact(original, value: original.value))
            let correction = try proposal(store, key: "database engine", value: "SQLite", project: "Project A",
                                          text: "Remember that Project A uses SQLite now.")
            XCTAssertEqual(store.saveApprovedFact(correction, value: correction.value), id)
            let latest = ToolsService.shared.scopedFacts(input: ["key": "database"], userText: "What database does Project A use?")
            XCTAssertTrue(latest.0.contains("SQLite"))
            XCTAssertFalse(latest.0.contains("PostgreSQL"))
            XCTAssertEqual(latest.1, [id])
            XCTAssertTrue(store.answerKnownFact("What does Project A use?")?.0.contains("SQLite") == true)
            XCTAssertFalse(store.answerKnownFact("What does Project A use?")?.0.contains("PostgreSQL") == true)
            let past = ToolsService.shared.scopedFacts(input: ["key": "database"], userText: "What did Project A use before?")
            XCTAssertTrue(past.0.contains("PostgreSQL"))
            XCTAssertTrue(past.0.contains("no longer current"))
        }
    }

    func testProjectAmbiguityAndIsolation() async throws {
        try await isolated { store, scope in
            let a = try proposal(store, value: "PostgreSQL", project: "Project A")
            let b = try proposal(store, value: "MySQL", project: "Project B")
            XCTAssertNotNil(store.saveApprovedFact(a, value: a.value))
            // Re-resolve after a write changed the ledger generation.
            let second = try proposal(store, value: b.value, project: b.project)
            let bid = try XCTUnwrap(store.saveApprovedFact(second, value: second.value))
            guard case .clarify = store.resolveFact(key: "database", value: "SQLite", project: "Project A",
                                                    userText: "My project uses SQLite now") else {
                return XCTFail("An unspoken project must not be guessed")
            }
            let named = try proposal(store, value: "SQLite", project: "Project A", text: "Project A")
            XCTAssertNotNil(store.saveApprovedFact(named, value: named.value))
            XCTAssertEqual(store.recallFacts().first { $0.id == bid }?.value, "MySQL")
            let aOnly = store.memoryLookup(project: "Project B", userText: "What about Project A?")
            XCTAssertEqual(aOnly.map(\.value), ["SQLite"])
            let unrelated = Message(role: "assistant", content: "Project B uses MySQL.")
            let next = Message(role: "user", content: "What should I try next on Project A?")
            XCTAssertEqual(store.chatContext([unrelated, next]).map(\.id), [next.id])
            store.setAccountScope(scope + "-other")
            XCTAssertTrue(store.recallFacts().isEmpty)
            XCTAssertFalse(store.updateFact(id: bid, value: "SQLite", accountScope: scope))
            XCTAssertNil(store.saveApprovedFact(named, value: named.value))
        }
    }

    func testPersonalCueNeverOverwritesAProjectAndRespectsCorrections() async throws {
        try await isolated { store, scope in
            let project = try proposal(store, key: "color", value: "blue", project: "Max")
            let projectID = try XCTUnwrap(store.saveApprovedFact(project, value: project.value))
            XCTAssertNil(store.answerKnownFact("Color?"))
            let personal = try proposal(store, key: "color", value: "green", text: "Hey Max, remember my color is green.")
            XCTAssertNil(personal.previous)
            XCTAssertNil(personal.project)
            let id = try XCTUnwrap(store.saveApprovedFact(personal, value: personal.value))
            XCTAssertEqual(store.answerKnownFact("Color?")?.1, [id])
            XCTAssertEqual(store.answerKnownFact("What color does Max use?")?.1, [projectID])
            XCTAssertTrue(store.updateFact(id: id, value: "orange", accountScope: scope))
            let answer = try XCTUnwrap(store.answerKnownFact("Max, recall my color."))
            XCTAssertEqual(answer.1, [id])
            XCTAssertTrue(answer.0.contains("orange"))
            XCTAssertFalse(answer.0.contains("green"))
            XCTAssertNil(store.answerKnownFact("Change my color tomorrow"))
            store.setMemoryEnabled(false, accountScope: scope)
            XCTAssertNil(store.answerKnownFact("Color?"))
            store.setMemoryEnabled(true, accountScope: scope)
            XCTAssertTrue(store.forgetFact(id: id, accountScope: scope))
            XCTAssertNil(store.answerKnownFact("Color?"))
            XCTAssertEqual(store.recallFacts().map(\.value), ["blue"])
        }
    }

    func testNestedProjectReadWriteAndToolRecallAgree() async throws {
        try await isolated { store, _ in
            let short = try proposal(store, value: "SQLite", project: "Max")
            let shortID = try XCTUnwrap(store.saveApprovedFact(short, value: short.value))
            let long = try proposal(store, value: "Postgres", project: "Max AI", text: "Max AI uses Postgres")
            let longID = try XCTUnwrap(store.saveApprovedFact(long, value: long.value))
            XCTAssertNotEqual(shortID, longID)
            let question = "Hey Max, what database does Max AI use?"
            XCTAssertEqual(store.answerKnownFact(question)?.1, [longID])
            XCTAssertEqual(ToolsService.shared.scopedFacts(input: ["key": "database"], userText: question).1, [longID])
            let correction = try proposal(store, value: "MySQL", text: "Remember Max AI uses MySQL now.")
            XCTAssertEqual(store.saveApprovedFact(correction, value: correction.value), longID)
            XCTAssertEqual(store.answerKnownFact("What database does Max use?")?.1, [shortID])
            XCTAssertTrue(store.memoryLookup(project: nil, userText: "Compare Max and Max AI").isEmpty)
            guard case .clarify = store.resolveFact(key: "database", value: "MariaDB", project: "Max",
                                                    userText: "Remember Max and Max AI use MariaDB") else {
                return XCTFail("Multiple project names must require a choice")
            }
        }
    }

    func testLongHistoryRetainsCurrentFactAndSignalsOmissions() async throws {
        try await isolated { store, scope in
            let original = try proposal(store, key: "description", value: String(repeating: "月", count: 2000))
            let id = try XCTUnwrap(store.saveApprovedFact(original, value: original.value))
            XCTAssertTrue(store.updateFact(id: id, value: String(repeating: "海", count: 2000), accountScope: scope))
            XCTAssertTrue(store.updateFact(id: id, value: "Current description", accountScope: scope))
            let response = ToolsService.shared.scopedFacts(input: ["key": "description"], userText: "Show my previous version")
            XCTAssertEqual(response.1, [id])
            XCTAssertTrue(response.0.contains("Current description"))
            XCTAssertTrue(response.0.contains("truncated"))
            XCTAssertLessThanOrEqual(response.0.utf8.count, 12000)
        }
    }

    func testDeleteDropsRetrievalAndInvalidatesOldReviewAndChatContext() async throws {
        try await isolated { store, scope in
            let fact = try proposal(store, key: "work schedule", value: "9 to 5")
            let id = try XCTUnwrap(store.saveApprovedFact(fact, value: fact.value))
            let old = Message(role: "user", content: "Remember that I work 9 to 5")
            let stale = try proposal(store, key: "working hours", value: "10 to 6")
            XCTAssertTrue(store.forgetFact(id: id, accountScope: scope))
            XCTAssertNil(store.saveApprovedFact(stale, value: stale.value))
            XCTAssertFalse(ToolsService.shared.scopedFacts(input: [:], userText: "What are my working hours?").0.contains("9 to 5"))
            let latest = Message(role: "user", content: "What are my working hours?")
            XCTAssertEqual(store.chatContext([old, latest]).map(\.id), [latest.id])
            XCTAssertEqual(old.content, "Remember that I work 9 to 5")
            let unreviewed = await ToolsService.shared.execute(name: "remember_fact", input: ["key": "work schedule", "value": "9 to 5"], accountScope: scope)
            XCTAssertFalse(unreviewed.contains("success"))
            XCTAssertTrue(store.recallFacts().isEmpty)
        }
    }

    func testDeclineAndFailedReviewDoNotConfirmSave() async throws {
        try await isolated { store, scope in
            let pending = Task { await ToolsService.shared.reviewFact(input: ["key": "job", "value": "Designer"],
                                                                      userText: "Remember my job is Designer", accountScope: scope) }
            for _ in 0..<100 {
                if FactApproval.shared.pending != nil { break }
                await Task.yield()
            }
            guard let id = FactApproval.shared.pending?.id else {
                pending.cancel()
                return XCTFail("Expected an editable proposal")
            }
            FactApproval.shared.finish(id: id, value: nil)
            let result = await pending.value
            XCTAssertEqual(result, "That fact wasn’t saved.")
            XCTAssertTrue(store.recallFacts().isEmpty)
            let failed = await ToolsService.shared.reviewFact(input: ["key": "job", "value": "Designer"],
                                                              userText: "Remember my job is Designer", accountScope: "wrong")
            XCTAssertTrue(failed.contains("Nothing was saved"))
        }
    }

    func testLegacyFactsSurviveMigrationAndEdits() async throws {
        try await isolated { store, scope in
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            let legacy = UserMemory(key: "Job", value: "Designer", updatedAt: .distantPast)
            UserDefaults.standard.set(try encoder.encode([legacy]), forKey: "max.account.\(scope).max:memories")
            let fact = try XCTUnwrap(store.recallFacts().first)
            XCTAssertTrue(store.updateFact(id: fact.id, value: "Engineer", accountScope: scope))
            XCTAssertEqual(store.recallFacts().first?.value, "Engineer")
            XCTAssertEqual(store.recallFacts().first?.revisions?.first?.value, "Designer")
        }
    }

    func testLegacyMemoryToolPairsStayOutOfPromptsAndDeviceSnapshots() async throws {
        try await isolated { store, scope in
            let ordinary = [Message(role: "user", content: "What is a rainbow?"),
                            Message(role: "assistant", content: "An optical phenomenon.")]
            var lookup = Message(role: "assistant", content: "Your work schedule is private.")
            lookup.memoryReferences = ["fact"]
            let save = Message(role: "assistant", content: "Saved in Memory (Personal): job — Architect")
            let next = Message(role: "user", content: "How about a sunset?")
            let history = ordinary + [
                Message(role: "user", content: "Check my schedule"), lookup,
                Message(role: "user", content: "Remember my job is Architect"), save, next
            ]
            store.saveMessages(history)
            let expected = (ordinary + [next]).map(\.id)
            XCTAssertEqual(BrainDeviceSync.Payload.current(owner: UUID()).messages.map(\.id), expected)
            store.setMemoryEnabled(false, accountScope: scope)
            XCTAssertEqual(Message.nonprivateHistory(store.loadMessages()).map(\.id), expected)
            XCTAssertEqual(store.loadMessages().map(\.id), history.map(\.id))
        }
    }

    func testReviewPrivacySurvivesReplacementAndReload() async throws {
        var exchange = [Message(role: "user", content: "Remember my color"),
                        Message(role: "assistant", content: "", isStreaming: true)]
        Message.protectMemoryTurn(&exchange, replyAt: 1)
        XCTAssertTrue(Message.nonprivateHistory(Array(exchange.prefix(1))).isEmpty)
        exchange[1].memoryReferences = nil
        exchange[1].content = "Nothing was saved."
        exchange[1].isStreaming = false
        let decoded = try JSONDecoder().decode([Message].self, from: JSONEncoder().encode(exchange))
        XCTAssertTrue(decoded.allSatisfy { $0.isPrivateRecall == true })
        XCTAssertTrue(Message.nonprivateHistory(decoded).isEmpty)
    }

    func testIslandDoesNotCarryMemoryRepliesAcrossTurns() async {
        for ids: [String] in [[], ["source"]] {
            var reply = IslandModelReply()
            reply.receive(.text("Checking"))
            reply.receive(.memoryReferences(ids))
            reply.receive(.resetReply)
            reply.receive(.text("A private answer"))
            reply.receive(.done)
            XCTAssertEqual(reply.text, "A private answer")
            XCTAssertFalse(reply.canHandoff)
        }
        var normal = IslandModelReply()
        normal.receive(.text("Checking"))
        normal.receive(.resetReply)
        normal.receive(.text("Sunny"))
        normal.receive(.text(" today"))
        XCTAssertEqual(normal.text, "Sunny today")
        XCTAssertTrue(normal.canHandoff)
        normal.receive(.replaceText("Say Confirm or Cancel."))
        XCTAssertFalse(normal.canHandoff)
    }
}
