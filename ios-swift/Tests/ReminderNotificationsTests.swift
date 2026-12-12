import XCTest
import UserNotifications
@testable import Max

final class ReminderNotificationsTests: XCTestCase {
    func testNotificationUsesReminderIDAndCarriesTheNewDueTimeAfterSnooze() {
        let reminder = Reminder(title: "Grocery run", body: "Rice and fresh meat", fireDate: Date().addingTimeInterval(60))
        let snoozed = reminder.fireDate.addingTimeInterval(600)
        let request = ReminderNotifications.request(for: reminder, at: snoozed, scope: "account-a")
        XCTAssertEqual(request.identifier, reminder.id)
        XCTAssertEqual(request.content.title, reminder.title)
        XCTAssertEqual(request.content.body, reminder.body)
        XCTAssertEqual(request.content.categoryIdentifier, ReminderNotifications.actionCategory.identifier)
        XCTAssertEqual(request.content.userInfo[ReminderNotifications.scopeKey] as? String, "account-a")
        XCTAssertEqual(request.content.userInfo["max.reminder.time"] as? Double, snoozed.timeIntervalSince1970)
        XCTAssertNotNil(request.content.sound)
        XCTAssertEqual(ReminderNotifications.actionCategory.actions.map(\.identifier), [
            ReminderNotifications.done, ReminderNotifications.snooze
        ])
    }

    @MainActor
    func testUndoRestoresOriginalFutureNotificationAndIsScoped() async throws {
        let storage = StorageService.shared
        let previous = storage.accountScope
        let account = "reminder-test-" + UUID().uuidString
        storage.setAccountScope(account)
        defer {
            storage.clearAll()
            storage.setAccountScope(previous)
        }
        let due = Date().addingTimeInterval(1800)
        let reminder = Reminder(title: "Call Justin", body: "", fireDate: due)
        storage.saveReminder(reminder)
        XCTAssertTrue(ReminderActions.complete(reminder, scope: account))
        XCTAssertFalse(ReminderActions.complete(reminder, scope: account))
        let wrongAccount = await ReminderActions.undo(reminder, scope: "other") { _ in
            XCTFail("A different account cannot restore this reminder.")
        }
        XCTAssertNotNil(wrongAccount)
        XCTAssertNotNil(storage.loadReminders().first?.completedAt)

        let error = await ReminderActions.undo(reminder, scope: account) { request in
            XCTAssertEqual(request.identifier, reminder.id)
            XCTAssertEqual(request.content.title, "Call Justin")
            XCTAssertEqual(request.content.userInfo[ReminderNotifications.scopeKey] as? String, account)
        }
        XCTAssertNil(error)
        let restored = try XCTUnwrap(storage.loadReminders().first)
        XCTAssertNil(restored.completedAt)
        XCTAssertEqual(restored.fireDate.timeIntervalSince1970, due.timeIntervalSince1970, accuracy: 1)
    }

    @MainActor
    func testProposalRejectsAmbiguousReminderAndDoesNotMutateStorage() throws {
        let storage = StorageService.shared
        let previous = storage.accountScope
        let account = "reminder-test-" + UUID().uuidString
        storage.setAccountScope(account)
        defer {
            storage.clearAll()
            storage.setAccountScope(previous)
        }
        let time = Date().addingTimeInterval(600)
        storage.saveReminder(Reminder(title: "Call Justin", body: "", fireDate: time))
        storage.saveReminder(Reminder(title: "Call Justin", body: "", fireDate: time.addingTimeInterval(30)))
        XCTAssertThrowsError(try IslandReminderAction.proposal(input: ["operation": "complete", "title": "Call Justin"], scope: account))
        XCTAssertTrue(storage.loadReminders().allSatisfy { $0.completedAt == nil })
        let proposal = try IslandReminderAction.proposal(input: ["operation": "create", "title": "Call Max",
                                                                 "minutesFromNow": "30"], scope: account)
        XCTAssertTrue(proposal.summary.contains("Call Max"))
        XCTAssertEqual(storage.loadReminders().count, 2)
    }
}
