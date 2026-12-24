import XCTest
@testable import Max

final class IslandProducerTests: XCTestCase {
    typealias State = MaxActivityAttributes.ContentState

    @MainActor
    func testConfirmationNeverPublishesPrivateContentWithoutVoiceText() throws {
        var card = ToolCard(kind: .reminder, line1: "Private groceries", line2: "Private date", iconName: "bell")
        card.awaitingConfirmation = true
        let alert = State.EmailAlert(count: 1, latestFrom: "Private sender", latestSubject: "Private mail")
        let state = State(phase: .listening, snippet: "Private transcript", toolCard: card, emailAlert: alert)
        let hidden = LiveActivityService.publication(state, voiceText: false)
        let payload = String(decoding: try JSONEncoder().encode(hidden), as: UTF8.self)
        XCTAssertFalse(payload.contains("Private"))
        XCTAssertNil(hidden.emailAlert)
        XCTAssertEqual(hidden.toolCard?.awaitingConfirmation, true)
        XCTAssertNil(hidden.toolCard?.reminderStage)
        let visible = LiveActivityService.publication(state, voiceText: true)
        XCTAssertEqual(visible.snippet, state.snippet)
        XCTAssertEqual(visible.toolCard?.line1, card.line1)
        var idle = state
        idle.phase = .idle
        idle.toolCard = nil
        let standby = LiveActivityService.publication(idle, voiceText: false)
        XCTAssertEqual(standby.emailAlert?.count, 1)
        XCTAssertEqual(standby.emailAlert?.latestSubject, "")
        XCTAssertEqual(standby.emailAlert?.latestFrom, "")
    }

    @MainActor
    func testDeadlinesAreBoundToTheVisibleCard() {
        let now = Date(timeIntervalSince1970: 10000)
        var state = State(phase: .idle, snippet: "")
        state.macLastActive = now.addingTimeInterval(-179)
        func expiry(_ seconds: TimeInterval? = nil) -> Date {
            LiveActivityService.staleDate(for: state, cardExpiresAt: seconds.map { now.addingTimeInterval($0) },
                                          messageExpiresAt: nil, now: now)
        }
        XCTAssertEqual(expiry(), now.addingTimeInterval(1))
        state.toolCard = .init(kind: .directions, line1: "Directions", line2: "", iconName: "map")
        XCTAssertEqual(expiry(87), now.addingTimeInterval(87))
        state.phase = .speaking
        XCTAssertEqual(expiry(87), now.addingTimeInterval(87))
        XCTAssertEqual(expiry(300), now.addingTimeInterval(150))
        state.toolCard = nil
        state.thought = .init(id: UUID(), startedAt: nil)
        XCTAssertEqual(expiry(), now.addingTimeInterval(30))
    }

    @MainActor
    func testMailFieldExpiryAndToolReview() throws {
        let session = IslandMailSession()
        defer { session.reset() }
        let now = Date(timeIntervalSince1970: 10000)
        _ = session.respond("Draft an email", scope: "a", now: now)
        XCTAssertTrue(session.canReceiveField(scope: "a", now: now))
        XCTAssertFalse(session.canReceiveField(scope: "b", now: now))
        XCTAssertFalse(session.canReceiveField(scope: "a", now: now.addingTimeInterval(300)))
        XCTAssertNil(session.prepare(to: "sam@example.com\nBcc: abc@example.com", subject: "Message", body: "Text", scope: "a", now: now))
        XCTAssertNil(session.prepare(to: "sam@example.com", subject: "Bad\nsubject", body: "Text", scope: "a", now: now))
        let card = try XCTUnwrap(session.prepare(to: "sam@example.com", subject: "Private subject", body: "Private body", scope: "a", now: now))
        let id = try XCTUnwrap(card.draft?.id)
        XCTAssertEqual(session.expiration(id), now.addingTimeInterval(300))
        var state = State(phase: .speaking, snippet: "Private text", toolCard: card)
        state.toolCard?.line1 = "Private value"
        let payload = String(decoding: try JSONEncoder().encode(LiveActivityService.publication(state, voiceText: true)), as: UTF8.self)
        XCTAssertFalse(payload.contains("Private"))
        XCTAssertFalse(payload.contains("sam@example.com"))
        XCTAssertEqual(session.review(id, scope: "a", now: now)?.body, "Private body")
        XCTAssertNil(session.review(id, scope: "a", now: now))
    }

    @MainActor
    func testInlineThoughtNeedsExplicitCommandAndInboxRequiresActiveHome() throws {
        XCTAssertEqual(IslandVoiceTurn.inlineThought("Hey Max, please save this thought: Draft a plan"), "Draft a plan")
        XCTAssertEqual(IslandVoiceTurn.inlineThought("Save a thought that Test this"), "Test this")
        XCTAssertNil(IslandVoiceTurn.inlineThought("How do I save this thought: Draft a plan"))
        XCTAssertNil(IslandVoiceTurn.inlineThought("Save a thought: "))
        let name = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        MaxShortcutRequest.enqueue(.inbox, defaults: defaults, notify: false)
        XCTAssertNil(MaxShortcutRequest.takePending(canEnterHome: false, isActive: true, defaults: defaults))
        XCTAssertNil(MaxShortcutRequest.takePending(canEnterHome: true, isActive: false, defaults: defaults))
        XCTAssertEqual(MaxShortcutRequest.takePending(canEnterHome: true, isActive: true, defaults: defaults), .inbox)
        XCTAssertNil(MaxShortcutRequest.takePending(canEnterHome: true, isActive: true, defaults: defaults))
    }
}
