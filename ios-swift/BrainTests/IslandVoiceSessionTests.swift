import XCTest
@testable import MaxBrain

final class IslandVoiceSessionTests: XCTestCase {
    @MainActor
    func testIntentReturnsOnceListeningAndStopReleasesSession() async throws {
        let session = IslandVoiceSession()
        var listening = false
        var ended = false
        try await session.run(returnWhenListening: true) { started in
            defer { ended = true }
            listening = true
            started()
            try await Task.sleep(for: .seconds(2))
        }
        XCTAssertTrue(listening)
        XCTAssertTrue(session.isRunning)
        XCTAssertFalse(ended)
        do {
            try await session.run(returnWhenListening: true) { _ in XCTFail("Duplicate microphone") }
            XCTFail("Accepted concurrent turn")
        } catch is CancellationError {}
        session.cancel()
        for _ in 0..<100 where session.isRunning { try await Task.sleep(for: .milliseconds(2)) }
        XCTAssertTrue(ended)
        XCTAssertFalse(session.isRunning)
        try await session.run(returnWhenListening: false) { started in started() }
        XCTAssertFalse(session.isRunning)
    }

    @MainActor
    func testSetupFailureIsReturnedToTheShortcut() async throws {
        enum Setup: Error { case missingPermission }
        let session = IslandVoiceSession()
        do {
            try await session.run(returnWhenListening: true) { _ in throw Setup.missingPermission }
            XCTFail("Reported successful recording before permissions")
        } catch Setup.missingPermission {}
        XCTAssertFalse(session.isRunning)
    }

    @MainActor
    func testCancelBeforeFirstSampleStopsThePendingIntent() async throws {
        let session = IslandVoiceSession()
        let gate = AsyncStream<Void>.makeStream()
        let caller = Task {
            try await session.run(returnWhenListening: true) { _ in
                gate.continuation.finish()
                try await Task.sleep(for: .seconds(2))
            }
        }
        for await _ in gate.stream {}
        caller.cancel()
        do { try await caller.value; XCTFail("Cancelled setup succeeded") }
        catch is CancellationError {}
        for _ in 0..<100 where session.isRunning { try await Task.sleep(for: .milliseconds(2)) }
        XCTAssertFalse(session.isRunning)
    }

    @MainActor
    func testOnlyCurrentBackgroundDeadlineCanInterrupt() async throws {
        let budget = IslandReplyBudget()
        var expirations = [IslandReplyBudget.Expiration]()
        var releases = 0
        var interrupted = 0
        for _ in 0..<2 {
            XCTAssertTrue(budget.start(acquire: { expire in
                expirations.append(expire)
                return { releases += 1 }
            }, onExpiry: { interrupted += 1 }))
        }
        XCTAssertEqual(releases, 1)
        expirations[0]()
        XCTAssertEqual(interrupted, 0)
        expirations[1]()
        expirations[1]()
        budget.finish()
        XCTAssertEqual(interrupted, 1)
        XCTAssertEqual(releases, 2)
    }

    @MainActor
    func testBackgroundTimeDeniedAndSynchronousExpiry() async throws {
        let budget = IslandReplyBudget()
        var releases = 0
        var interrupted = 0
        XCTAssertFalse(budget.start(acquire: { _ in nil }, onExpiry: { interrupted += 1 }))
        XCTAssertEqual(interrupted, 0)
        XCTAssertFalse(budget.start(acquire: { expire in
            expire()
            return { releases += 1 }
        }, onExpiry: { interrupted += 1 }))
        budget.finish()
        XCTAssertEqual(interrupted, 1)
        XCTAssertEqual(releases, 1)
    }

    func testResumeRequiresTheSameAccountDuringInitialRestoration() {
        let id = UUID().uuidString
        XCTAssertTrue(IslandRestoration.canResume(restoring: true, hadUser: false, previousScope: id, userID: id))
        XCTAssertFalse(IslandRestoration.canResume(restoring: false, hadUser: false, previousScope: id, userID: id))
        XCTAssertFalse(IslandRestoration.canResume(restoring: true, hadUser: true, previousScope: id, userID: id))
        XCTAssertFalse(IslandRestoration.canResume(restoring: true, hadUser: false, previousScope: id, userID: nil))
        XCTAssertFalse(IslandRestoration.canResume(restoring: true, hadUser: false, previousScope: id, userID: UUID().uuidString))
        XCTAssertFalse(IslandRestoration.canResume(restoring: true, hadUser: false, previousScope: "demo", userID: "demo"))
    }
}
