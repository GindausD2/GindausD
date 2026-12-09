import Foundation
import XCTest
@testable import Max

final class ThoughtRecoveryTests: XCTestCase {
    @MainActor
    func testAudioAndWordsRecoverOnReopenAndCommitIsIdempotent() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }

        let initial = ThoughtStore(directory: folder)
        let draft = MaxThought(title: "Pricing idea", source: "iPhone", audio: Data([1, 2, 3]), transcript: "Before pause, after pause.")
        initial.open(scope: "account-a")
        try initial.checkpoint(draft, expectedScope: "account-a")
        XCTAssertTrue(initial.thoughts.isEmpty)

        let reopened = ThoughtStore(directory: folder)
        reopened.open(scope: "account-b")
        XCTAssertThrowsError(try reopened.recoveryDraft(expectedScope: "account-a"))
        XCTAssertNil(try reopened.recoveryDraft(expectedScope: "account-b"))
        reopened.open(scope: "account-a")
        let recovery = try XCTUnwrap(reopened.recoveryDraft(expectedScope: "account-a"))
        XCTAssertEqual(recovery.id, draft.id)
        XCTAssertEqual(recovery.audio, draft.audio)
        XCTAssertEqual(recovery.transcript, draft.transcript)

        try reopened.save(recovery, expectedScope: "account-a")
        try reopened.save(recovery, expectedScope: "account-a")
        XCTAssertEqual(reopened.thoughts.map(\.id), [draft.id])
        XCTAssertNil(try reopened.recoveryDraft(expectedScope: "account-a"))
    }

    @MainActor
    func testDiscardRemovesOnlyTheDraftForThatAccount() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = ThoughtStore(directory: folder)
        let draft = MaxThought(title: "Typed offline", source: "iPhone", transcript: "Keep draft separate.")
        store.open(scope: "account-a")
        try store.checkpoint(draft, expectedScope: "account-a")
        store.open(scope: "account-b")
        XCTAssertThrowsError(try store.clearRecoveryDraft(expectedScope: "account-a"))
        store.open(scope: "account-a")
        XCTAssertEqual(try store.recoveryDraft(expectedScope: "account-a")?.id, draft.id)
        try store.clearRecoveryDraft(expectedScope: "account-a")
        XCTAssertNil(try store.recoveryDraft(expectedScope: "account-a"))
    }
}
