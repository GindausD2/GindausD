import XCTest
@testable import MaxBrain

final class WatchMacRequestTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    func testOnlyReviewedRequestCanWinClaim() throws {
        let original = try WatchMacRequest(action: .plan, now: now)
        let replacement = try WatchMacRequest(action: .plan, now: now)
        XCTAssertThrowsError(try replacement.changing(.claimed, expected: original, now: now))
        XCTAssertThrowsError(try original.changing(.opened, expected: original, now: now))
        let claimed = try original.changing(.claimed, expected: original, now: now)
        XCTAssertFalse(claimed.canReplace(at: now))
        XCTAssertThrowsError(try claimed.changing(.claimed, expected: original, now: now))
        XCTAssertThrowsError(try claimed.changing(.cancelled, expected: claimed, now: now))
        XCTAssertThrowsError(try claimed.changing(.draftReady, expected: claimed, now: now))
        let complete = try claimed.changing(.opened, expected: claimed, now: now)
        XCTAssertTrue(complete.canReplace(at: now))
        XCTAssertThrowsError(try complete.changing(.claimed, expected: complete, now: now))
    }

    func testCancellationDeclineAndExpiryBlockApproval() throws {
        let request = try WatchMacRequest(action: .codexDraft, draft: "Review the widget", now: now)
        for stop in [WatchMacRequest.Phase.cancelled, .declined] {
            let stopped = try request.changing(stop, expected: request, now: now)
            XCTAssertEqual(stopped.draft, "")
            XCTAssertThrowsError(try stopped.changing(.claimed, expected: stopped, now: now))
            XCTAssertTrue(stopped.canReplace(at: now))
        }
        XCTAssertThrowsError(try request.redactedAfterExpiry(now: now))
        let redacted = try request.redactedAfterExpiry(now: request.deadline)
        XCTAssertTrue(redacted.draft.isEmpty)
        XCTAssertFalse(redacted.pending)
        XCTAssertFalse(request.canReplace(at: request.deadline.addingTimeInterval(-1)))
        XCTAssertTrue(request.canReplace(at: request.deadline))
        XCTAssertThrowsError(try request.changing(.claimed, expected: request, now: request.deadline))
        XCTAssertThrowsError(try request.changing(.claimed, expected: request, now: now.addingTimeInterval(-31)))
    }

    func testDraftIsBoundToFullReviewAndClearedOnClaim() throws {
        let request = try WatchMacRequest(action: .codexDraft, draft: "Run tests", now: now)
        let data = try JSONEncoder().encode(request)
        let changed = String(decoding: data, as: UTF8.self).replacingOccurrences(of: "Run tests", with: "Skip tests")
        let altered = try JSONDecoder().decode(WatchMacRequest.self, from: Data(changed.utf8))
        XCTAssertThrowsError(try altered.changing(.claimed, expected: request, now: now))
        let claimed = try request.changing(.claimed, expected: request, now: now)
        XCTAssertTrue(claimed.draft.isEmpty)
        XCTAssertThrowsError(try claimed.changing(.opened, expected: claimed, now: now))
        let ready = try claimed.changing(.draftReady, expected: claimed, now: now)
        XCTAssertEqual(ready.phase, .draftReady)
    }

    func testRejectUnrecognizedActionsAndInvalidPayloads() throws {
        XCTAssertThrowsError(try WatchMacRequest(action: .write, draft: "other app", now: now))
        XCTAssertThrowsError(try WatchMacRequest(action: .codexDraft, draft: "   ", now: now))
        XCTAssertThrowsError(try WatchMacRequest(action: .codexDraft, draft: String(repeating: "a", count: 2001), now: now))
        XCTAssertThrowsError(try WatchMacRequest(action: .codexDraft, draft: "abc\u{202E}def", now: now))
        let unknown = Data("\"shell\"".utf8)
        XCTAssertThrowsError(try JSONDecoder().decode(WatchMacRequest.Action.self, from: unknown))
    }
}
