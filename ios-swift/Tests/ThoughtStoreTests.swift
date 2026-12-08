import XCTest
@testable import Max

final class ThoughtStoreTests: XCTestCase {
    @MainActor
    func testThoughtSurvivesRelaunchAndStaysWithinAccount() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ThoughtStore(directory: directory)
        let thought = MaxThought(title: "Morning run", source: "iPhone", audio: Data([1, 2]), transcript: "An idea after my run.")
        store.open(scope: "account-a")
        try store.save(thought, expectedScope: "account-a")

        let reopened = ThoughtStore(directory: directory)
        reopened.open(scope: "account-b")
        XCTAssertTrue(reopened.thoughts.isEmpty)
        reopened.open(scope: "account-a")
        XCTAssertEqual(reopened.thoughts.first?.id, thought.id)
        XCTAssertEqual(reopened.thoughts.first?.audio, thought.audio)
        XCTAssertEqual(reopened.thoughts.first?.transcript, thought.transcript)
        XCTAssertFalse(reopened.syncEnabled)

        try reopened.removeLocal(scope: "account-a")
        reopened.open(scope: "account-a")
        XCTAssertTrue(reopened.thoughts.isEmpty)
    }

    @MainActor
    func testPreviousAccountDraftCannotBeSavedToCurrentAccount() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ThoughtStore(directory: directory)
        store.open(scope: "a")
        let draft = MaxThought(title: "Private", source: "iPhone", audio: Data([1, 2]), transcript: "From A")
        store.open(scope: "b")
        XCTAssertThrowsError(try store.save(draft, expectedScope: "a"))
        XCTAssertTrue(store.thoughts.isEmpty)
        store.open(scope: "a")
        XCTAssertTrue(store.thoughts.isEmpty)
    }

    func testAnExistingThoughtDecodesWithoutATranscript() throws {
        let data = Data(#"{"id":"92D8E4C8-B68A-41E2-B1BB-85F3F10A0F01","title":"Morning run","createdAt":0,"source":"iPhone"}"#.utf8)
        let thought = try JSONDecoder().decode(MaxThought.self, from: data)
        XCTAssertEqual(thought.title, "Morning run")
        XCTAssertNil(thought.transcript)
    }

    @MainActor
    func testAlertPersistsAndCancelsAcrossRelaunch() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        var cancelled: [UUID] = []
        let store = ThoughtStore(directory: directory, scheduleAlert: { _ in })
        let thoughtID = UUID()
        store.open(scope: "a")
        try await store.scheduleAlert(for: thoughtID, kind: .alarm, date: .now.addingTimeInterval(60), scope: "a")
        let alert = try XCTUnwrap(store.alert(for: thoughtID, kind: .alarm))

        let reopened = ThoughtStore(directory: directory, cancelAlert: { cancelled.append($0.id) })
        reopened.open(scope: "b")
        XCTAssertNil(reopened.alert(for: thoughtID, kind: .alarm))
        reopened.open(scope: "a")
        XCTAssertEqual(reopened.alert(for: thoughtID, kind: .alarm), alert)
        try reopened.cancelAlert(alert)
        XCTAssertEqual(cancelled, [alert.id])
        XCTAssertNil(reopened.alert(for: thoughtID, kind: .alarm))
    }

    @MainActor
    func testStandaloneAlarmPersistsWithoutCreatingAThought() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ThoughtStore(directory: directory, scheduleAlert: { _ in })
        store.open(scope: "a")
        let id = UUID()
        try await store.scheduleAlert(for: id, kind: .alarm, date: .now.addingTimeInterval(60),
                                      scope: "a", label: "Leave for work")
        XCTAssertTrue(store.thoughts.isEmpty)
        let reopened = ThoughtStore(directory: directory, cancelAlert: { _ in })
        reopened.open(scope: "b")
        XCTAssertTrue(reopened.standaloneAlarms.isEmpty)
        reopened.open(scope: "a")
        let alarm = try XCTUnwrap(reopened.standaloneAlarms.first)
        XCTAssertEqual(alarm.thoughtID, id)
        XCTAssertEqual(alarm.label, "Leave for work")
        try reopened.cancelAlert(alarm)
        XCTAssertTrue(reopened.standaloneAlarms.isEmpty)
    }

    @MainActor
    func testFailedScheduleDoesNotShowAnActiveAlert() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ThoughtStore(directory: directory, scheduleAlert: { _ in
            throw ThoughtAlertError.notificationPermission
        }, cancelAlert: { _ in })
        let thoughtID = UUID()
        store.open(scope: "a")
        do {
            try await store.scheduleAlert(for: thoughtID, kind: .reminder, date: .now.addingTimeInterval(60), scope: "a")
            XCTFail("A denied system alert cannot be confirmed")
        } catch ThoughtAlertError.notificationPermission {}
        XCTAssertNil(store.alert(for: thoughtID, kind: .reminder))
    }
}
