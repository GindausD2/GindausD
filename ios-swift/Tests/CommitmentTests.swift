import Foundation
import XCTest
@testable import Max

final class CommitmentTests: XCTestCase {
    func testSpokenPromiseExtractsDateWithoutInventingATime() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "Africa/Lagos"))
        let now = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-12-08T10:00:00Z"))
        let draft = try XCTUnwrap(CommitmentCommand.draft("Max, I promised Justin I’d send him the pitch deck on Friday.",
                                                       now: now, calendar: calendar))
        XCTAssertEqual(draft.person, "Justin")
        XCTAssertEqual(draft.task, "send him the pitch deck")
        let deadline = try XCTUnwrap(draft.dueDay)
        XCTAssertEqual(calendar.component(.day, from: deadline), 11)
        XCTAssertEqual(deadline, calendar.startOfDay(for: deadline))
        XCTAssertNil(draft.reminderDate)
        XCTAssertNil(CommitmentCommand.draft("Did I promise Justin I’d send him the pitch deck?"))
        XCTAssertNil(CommitmentCommand.draft("Max, I promised Justin I’d send it next Friday.")?.dueDay)
    }

    @MainActor
    func testSaveRequiresCurrentAccountAndRejectsDuplicatesAndStaleEdits() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        var active = "a"
        let first = Commitment(person: "Justin", task: "Send the deck")
        let store = CommitmentStore(directory: directory, currentScope: { active }, cancel: { _ in })
        try store.save(first, scope: "a")
        XCTAssertThrowsError(try store.save(Commitment(person: "Justin", task: "Send the deck"), scope: "a"))
        var update = first
        update.task = "Send the updated deck"
        try store.save(update, scope: "a", replacing: first)
        XCTAssertThrowsError(try store.resolve(first, as: .completed, scope: "a"))
        active = "b"
        XCTAssertThrowsError(try store.entries(scope: "a"))
        XCTAssertTrue(try store.entries(scope: "b").isEmpty)
        active = "a"
        XCTAssertEqual(try store.entries(scope: "a"), [update])
    }

    @MainActor
    func testFailedReminderCanRetryAndCompletionCancelsIt() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        var shouldFail = true
        var removed: [String] = []
        let store = CommitmentStore(directory: directory, currentScope: { "a" }, schedule: { _, _ in
            if shouldFail { throw CommitmentStore.Failure.permission }
        }, cancel: { removed += $0 })
        let entry = Commitment(person: "Justin", task: "Send the deck")
        try store.save(entry, scope: "a")
        let date = Date().addingTimeInterval(3600)
        do {
            try await store.confirmReminder(entry, date: date, scope: "a")
            XCTFail("A denied notification cannot be reported as scheduled.")
        } catch CommitmentStore.Failure.permission {}
        let failed = try XCTUnwrap(store.entries(scope: "a").first)
        XCTAssertTrue(failed.schedulingFailed)
        XCTAssertNil(failed.reminderDate)
        shouldFail = false
        try await store.confirmReminder(failed, date: date, scope: "a")
        let scheduled = try XCTUnwrap(store.entries(scope: "a").first)
        XCTAssertEqual(scheduled.status(pending: [entry.notificationID]), "Scheduled")
        XCTAssertEqual(scheduled.status(pending: []), "Reminder no longer scheduled")
        try store.resolve(scheduled, as: .completed, scope: "a")
        XCTAssertEqual(try store.entries(scope: "a").first?.resolution, .completed)
        XCTAssertEqual(removed, [entry.notificationID, entry.notificationID])
    }

    @MainActor
    func testAccountSwitchDuringSchedulingCancelsOSRequest() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        var active = "a"
        var removed: [String] = []
        let store = CommitmentStore(directory: directory, currentScope: { active }, schedule: { _, _ in
            active = "b"
        }, cancel: { removed += $0 })
        let entry = Commitment(person: "Justin", task: "Send the deck")
        try store.save(entry, scope: "a")
        do {
            try await store.confirmReminder(entry, date: Date().addingTimeInterval(60), scope: "a")
            XCTFail("Scheduling must remain tied to the original account.")
        } catch CommitmentStore.Failure.account {}
        XCTAssertEqual(removed, [entry.notificationID])
        XCTAssertTrue(try store.entries(scope: "b").isEmpty)
        active = "a"
        XCTAssertNil(try store.entries(scope: "a").first?.reminderDate)
    }
}
