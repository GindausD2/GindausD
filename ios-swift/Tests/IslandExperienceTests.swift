import Foundation
import XCTest
@testable import Max

final class IslandExperienceTests: XCTestCase {
    typealias State = MaxActivityAttributes.ContentState

    func testEarlierActivityDecodesAndEveryPhaseHasContent() throws {
        let data = Data(#"{"phase":"idle","snippet":""}"#.utf8)
        var state = try JSONDecoder().decode(State.self, from: data)
        XCTAssertTrue(state.isStandby)
        XCTAssertTrue(state.showsKeyboard)
        XCTAssertNil(state.pendingEmails)
        state.pendingEmails = 1
        XCTAssertTrue(state.showsNudge)
        for phase in [State.Phase.idle, .listening, .thinking, .speaking, .interrupted, .ended] {
            state.phase = phase
            XCTAssertFalse(state.islandLabel.isEmpty)
            XCTAssertFalse(state.islandSymbol.isEmpty)
            XCTAssertFalse(state.islandSymbol.contains("pause"))
            XCTAssertFalse(state.islandSymbol.contains("keyboard"))
            XCTAssertEqual(state.showsKeyboard, phase == .idle)
            XCTAssertEqual(state.activeVoice, [.listening, .thinking, .speaking].contains(phase))
            XCTAssertEqual(state.showsNudge, phase == .idle)
        }
    }

    func testMacRequiresRecentCheckIn() {
        let now = Date()
        XCTAssertFalse(State.recentMac(nil, at: now))
        XCTAssertFalse(State.recentMac(now.addingTimeInterval(1), at: now))
        XCTAssertTrue(State.recentMac(now.addingTimeInterval(-179), at: now))
        XCTAssertFalse(State.recentMac(now.addingTimeInterval(-180), at: now))
    }

    func testInboxContentNeverEntersDisplayPayload() throws {
        let state = State(phase: .idle, snippet: String(repeating: "💬", count: 4096),
                          emailAlert: .init(count: 2, latestFrom: "alex@example.com", latestSubject: "Sensitive subject"))
        let encoded = try JSONEncoder().encode(state.displayState())
        XCTAssertLessThan(encoded.count, 3800)
        let text = String(decoding: encoded, as: UTF8.self)
        XCTAssertFalse(text.contains("alex@example.com"))
        XCTAssertFalse(text.contains("Sensitive subject"))
        XCTAssertEqual(state.displayState().emailAlert?.count, 2)
    }

    func testEarlierEndpointRequiresMeasuredQuietAndStableWords() {
        var gate = IslandQuestionEndpoint()
        XCTAssertFalse(gate.finished(text: "How", elapsed: .seconds(1), inputLevel: 0.6))
        XCTAssertFalse(gate.finished(text: "How", elapsed: .seconds(2), inputLevel: 0))
        XCTAssertFalse(gate.finished(text: "How are you", elapsed: .milliseconds(2200), inputLevel: 0.4))
        XCTAssertFalse(gate.finished(text: "How are you", elapsed: .milliseconds(3400), inputLevel: 0.02))
        XCTAssertTrue(gate.finished(text: "How are you", elapsed: .milliseconds(3500), inputLevel: 0.02))
        var quiet = IslandQuestionEndpoint()
        XCTAssertFalse(quiet.finished(text: "Go", elapsed: .zero, inputLevel: 0))
        XCTAssertFalse(quiet.finished(text: "Go", elapsed: .milliseconds(1300), inputLevel: 0))
        XCTAssertTrue(quiet.finished(text: "Go", elapsed: .seconds(2), inputLevel: 0))
        var noisy = IslandQuestionEndpoint()
        XCTAssertFalse(noisy.finished(text: "Go", elapsed: .zero, inputLevel: 0.6))
        XCTAssertFalse(noisy.finished(text: "Go", elapsed: .milliseconds(1300), inputLevel: 0.6))
        XCTAssertFalse(noisy.finished(text: "Go", elapsed: .seconds(2), inputLevel: 0.6))
        XCTAssertTrue(noisy.finished(text: "Go", elapsed: .seconds(5), inputLevel: 0.6))
    }

    @MainActor func testLocalRequestRoutingAndSpeechLimit() {
        XCTAssertEqual(IslandVoiceTurn.relativeReminder("Remind me to buy groceries in 30 minutes."),
                       ["operation": "create", "title": "buy groceries", "minutesFromNow": "30"])
        XCTAssertEqual(IslandVoiceTurn.relativeReminder("Max, remind me to shop in 2 hours")?["minutesFromNow"], "120")
        XCTAssertNil(IslandVoiceTurn.relativeReminder("Can I buy groceries in 30 minutes?"))
        XCTAssertNil(IslandVoiceTurn.relativeReminder("Remind me to shop every day in 1 hour"))
        XCTAssertNil(IslandVoiceTurn.relativeReminder("Remind me to shop in 0 minutes"))
        let nearby = ToolsService.navigationDestination(in: "Find a grocery store near me.")
        XCTAssertEqual(ToolsService.nearbySearchTerm(nearby ?? ""), "grocery store")
        XCTAssertNil(ToolsService.nearbySearchTerm("London"))
        XCTAssertEqual(IslandVoiceTurn.spokenText("Hi"), "Hi")
        let long = String(repeating: "🌧️ Fine. ", count: 200)
        XCTAssertLessThanOrEqual(IslandVoiceTurn.spokenText(long).utf16.count, 1000)
    }

    func testRecapSeparatesOpenDoneAndCancelledItems() {
        let now = Date()
        let openEmail = Commitment(person: "Alex", task: "send the email")
        let future = Commitment(person: "Alex", task: "email again", dueDay: now.addingTimeInterval(172800))
        var cancelled = Commitment(person: "Ada", task: "email about lunch")
        cancelled.resolution = .cancelled
        var done = Reminder(title: "Groceries", body: "", fireDate: now)
        done.completedAt = now
        let day = IslandDay(priorities: [DailyPriority(title: "Review deck", day: "today", completed: true)],
                            reminders: [done], promises: [openEmail, cancelled, future], now: now)
        XCTAssertEqual(day.emailCount, 1)
        XCTAssertEqual(day.outstanding.count, 2)
        XCTAssertEqual(day.done, ["Review deck", "Groceries"])
        XCTAssertEqual(IslandDay.filter("What haven’t I finished?"), .open)
        XCTAssertEqual(IslandDay.filter("What have I finished today?"), .completed)
        XCTAssertEqual(IslandDay.filter("Recap my day"), .both)
        XCTAssertNil(IslandDay.filter("What have I finished reading about?"))
        XCTAssertNil(day.summary(.both, titles: false).recap?.openTitle)
        XCTAssertNil(day.summary(.both, titles: false).recap?.doneTitle)
        XCTAssertEqual(day.summary(.completed, titles: true).recap?.doneTitle, "Review deck")
        XCTAssertFalse(day.response(.both).contains("Groceries"))
    }

    @MainActor func testMailProgressIsValueFreeAndReviewIsSingleUse() throws {
        let session = IslandMailSession()
        let first = try XCTUnwrap(session.respond("Draft an email", scope: "a")?.0?.draft)
        XCTAssertFalse(first.complete)
        XCTAssertNil(session.review(first.id, scope: "a"))
        XCTAssertEqual(session.respond("sam at example dot com", scope: "a")?.0?.draft?.recipient, true)
        XCTAssertEqual(session.respond("Launch plan", scope: "a")?.0?.draft?.subject, true)
        let card = try XCTUnwrap(session.respond("Private body", scope: "a")?.0)
        XCTAssertTrue(card.draft?.complete == true)
        let json = String(decoding: try JSONEncoder().encode(card), as: UTF8.self)
        for text in ["sam@", "Launch plan", "Private body"] { XCTAssertFalse(json.contains(text)) }
        XCTAssertEqual(session.review(first.id, scope: "a")?.recipient, "sam@example.com")
        XCTAssertNil(session.review(first.id, scope: "a"))
    }

    @MainActor func testDraftCannotBeReplayedAcrossAccountsOrAfterExpiry() throws {
        let session = IslandMailSession()
        let now = Date()
        let request = "Draft an email to sam@example.com subject Lunch body Can we meet?"
        let first = try XCTUnwrap(session.respond(request, scope: "a", now: now)?.0?.draft)
        XCTAssertTrue(first.complete)
        XCTAssertNil(session.review(first.id, scope: "b", now: now))
        let second = try XCTUnwrap(session.respond(request, scope: "a", now: now)?.0?.draft)
        XCTAssertNil(session.review(second.id, scope: "a", now: now.addingTimeInterval(301)))
        XCTAssertNil(IslandMail.address("ali@example.com\nBcc: other@example.com"))
        session.reset()
    }

    @MainActor func testDirectRequestsRequireForegroundAccessAndAreConsumedOnce() throws {
        let name = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        for action in [MaxShortcutRequest.Action.islandTalk, .reply(UUID()), .email(UUID()), .day, .commitments] {
            MaxShortcutRequest.enqueue(action, defaults: defaults, notify: false)
            XCTAssertNil(MaxShortcutRequest.takePending(canEnterHome: false, isActive: true, defaults: defaults))
            XCTAssertNil(MaxShortcutRequest.takePending(canEnterHome: true, isActive: false, defaults: defaults))
            XCTAssertEqual(MaxShortcutRequest.takePending(canEnterHome: true, isActive: true, defaults: defaults), action)
            XCTAssertNil(MaxShortcutRequest.takePending(canEnterHome: true, isActive: true, defaults: defaults))
        }
    }
}
