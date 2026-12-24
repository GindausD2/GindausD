import Foundation
import XCTest
@testable import Max

final class IslandPresentationTests: XCTestCase {
    typealias State = MaxActivityAttributes.ContentState
    typealias Card = State.ToolCard

    func testTranscriptHighlightsWithoutInventingATime() {
        var state = State(phase: .listening, snippet: "Remind me to call Justin tomorrow at 9 AM")
        XCTAssertEqual(state.voiceLines.title, "Remind me to call Justin")
        XCTAssertEqual(state.voiceLines.detail, "tomorrow at 9 AM")
        state.snippet = "Meet me at 12:30"
        XCTAssertEqual(state.voiceLines.detail, "at 12:30")
        state.snippet = "Remind me to call Justin"
        XCTAssertNil(state.voiceLines.detail)
        state.phase = .speaking
        state.snippet = "I can meet you tomorrow at 9."
        XCTAssertEqual(state.voiceLines.title, state.snippet)
        XCTAssertNil(state.voiceLines.detail)
    }

    func testRideHandoffOpensOnlyTheRiderPageWithNoPrivateParameters() {
        for command in ["Open Uber", "Max, book me an Uber.", "Can you call an Uber?"] {
            XCTAssertTrue(Card.requestsRideHandoff(command))
        }
        for question in ["How do I book an Uber?", "Do not open Uber", "Send an email about Uber"] {
            XCTAssertFalse(Card.requestsRideHandoff(question))
        }
        let state = State(phase: .idle, snippet: "", toolCard: .rideHandoff)
        let target = state.islandURL(stale: false)
        XCTAssertEqual(target?.absoluteString, "https://m.uber.com/")
        XCTAssertNil(target?.query)
        XCTAssertEqual(state.islandURL(stale: true)?.scheme, "maxapp")
    }

    func testEachPhaseHasUsablePrivateFallback() {
        for phase in [State.Phase.idle, .listening, .thinking, .speaking, .interrupted, .ended] {
            let s = State(phase: phase, snippet: "")
            XCTAssertFalse(s.voiceLines.title.isEmpty)
            XCTAssertFalse(s.islandLabel.isEmpty)
            XCTAssertFalse(s.islandLabel.contains("…"))
            XCTAssertEqual(s.islandURL(stale: true)?.host, "island")
            XCTAssertEqual(s.islandURL(stale: false)?.host, "listen")
        }
    }

    func testStatusPrecedenceAndConfirmationBoundary() {
        var state = State(phase: .speaking, snippet: "Call Justin")
        var card = Card(kind: .reminder, line1: "Call Justin", line2: "", iconName: "bell")
        XCTAssertEqual(card.islandStatus, "Reminder")
        card.awaitingConfirmation = true
        XCTAssertEqual(card.islandStatus, "Confirm")
        card.awaitingConfirmation = nil
        card.reminderStage = .setting
        XCTAssertNotEqual(card.islandStatus, "Reminder set")
        card.reminderStage = .set
        state.toolCard = card
        XCTAssertEqual(state.islandLabel, "Reminder set")
        state.phase = .ended
        state.replyID = UUID()
        XCTAssertEqual(state.additionalReplyURL?.host, "island-reply")
        XCTAssertEqual(state.islandURL(stale: false)?.host, "reminders")
        state.phase = .interrupted
        XCTAssertNil(state.additionalReplyURL)
        XCTAssertEqual(state.islandLabel, "Interrupted")
        state.toolCard = Card(kind: .offline, line1: "Connection lost", line2: "", iconName: "wifi.slash")
        XCTAssertEqual(state.islandLabel, "Offline")
        XCTAssertEqual(state.islandSymbol, "wifi.slash")
        state.camera = .init(stage: .captured)
        XCTAssertEqual(state.islandURL(stale: false)?.host, "camera")
        XCTAssertEqual(state.islandLabel, "Photo ready")
    }

    func testReviewRequiresCompleteDraftAndNeverShowsValues() throws {
        var card = Card(kind: .email, line1: "Secret subject", line2: "someone@example.com", iconName: "envelope")
        let id = UUID()
        for ready in [false, true] {
            card.draft = .init(id: id, recipient: true, subject: true, body: ready)
            let value = State(phase: .ended, snippet: "Secret body", toolCard: card).displayState()
            XCTAssertEqual(value.islandLabel, ready ? "Draft ready" : "Drafting")
            let url = value.islandURL(stale: false)
            XCTAssertEqual(url?.host, ready ? "email-review" : "island")
            if ready { XCTAssertEqual(url?.lastPathComponent, id.uuidString) }
            XCTAssertEqual(value.islandURL(stale: true)?.host, "island")
            let bytes = try JSONEncoder().encode(value)
            let text = String(decoding: bytes, as: UTF8.self)
            for forbidden in ["Secret", "someone@", "mailto:"] { XCTAssertFalse(text.contains(forbidden)) }
        }
    }

    func testDirectionsOnlyHandOffToAnExplicitAppleMapsDestination() throws {
        var card = Card(kind: .directions, line1: "Route", line2: "", iconName: "map")
        for candidate in ["http://maps.apple.com/?daddr=1,2", "https://maps.apple.com.evil.test/?daddr=1,2",
                          "https://user@maps.apple.com/?daddr=1,2", "https://maps.apple.com/", "maxapp://listen"] {
            card.navigationURL = URL(string: candidate)
            XCTAssertNil(card.safeMapsURL)
            XCTAssertNil(State(phase: .idle, snippet: "", toolCard: card).displayState().toolCard?.navigationURL)
        }
        let url = try XCTUnwrap(URL(string: "https://maps.apple.com/?daddr=37.33,-122.01&dirflg=d"))
        card.navigationURL = url
        card.routeInstruction = String(repeating: "🚗", count: 10000)
        card.navigationPreview = UUID()
        var value = State(phase: .idle, snippet: "", toolCard: card).displayState()
        XCTAssertEqual(value.islandURL(stale: false), url)
        XCTAssertEqual(value.islandURL(stale: true)?.host, "island")
        XCTAssertLessThan(try JSONEncoder().encode(value).count, 3800)
        value.toolCard?.kind = .news
        XCTAssertNil(value.toolCard?.safeMapsURL)
    }

    func testAllKindsRoundTripAndStayBounded() throws {
        for kind in [Card.Kind.uber, .flight, .email, .call, .calendar, .directions, .news,
                     .reminder, .weather, .thought, .alarm, .recap, .mac, .brain, .briefing,
                     .webSearch, .meeting, .agent, .device, .completion, .failure, .offline, .memory] {
            let card = Card(kind: kind, line1: String(repeating: "🗺", count: 300),
                            line2: String(repeating: "界", count: 500), iconName: "star")
            let state = State(phase: .idle, snippet: String(repeating: "🇳🇬", count: 1600), toolCard: card).displayState()
            let data = try JSONEncoder().encode(state)
            XCTAssertLessThan(data.count, 3800)
            XCTAssertEqual(try JSONDecoder().decode(State.self, from: data), state)
            XCTAssertEqual(state.toolCard?.kind, kind)
            XCTAssertFalse(state.islandLabel.isEmpty)
            XCTAssertNotEqual(state.islandLabel, "Ready")
        }
    }

    func testOldContentAndTapRouting() throws {
        var s = try JSONDecoder().decode(State.self, from: Data(#"{"phase":"idle","snippet":""}"#.utf8))
        XCTAssertEqual(s.islandLabel, "Ready")
        s.pendingEmails = 3
        XCTAssertEqual(s.islandURL(stale: false)?.host, "commitments")
        s.emailAlert = .init(count: 2, latestFrom: "Sender", latestSubject: "Subject")
        XCTAssertEqual(s.displayState().emailAlert?.latestFrom, "")
        XCTAssertEqual(s.islandURL(stale: false)?.host, "inbox")
        s.emailAlert = nil
        s.replyID = UUID()
        s.phase = .ended
        XCTAssertEqual(s.islandURL(stale: false)?.host, "island-reply")
        s.toolCard = Card(kind: .recap, line1: "Your day", line2: "", iconName: "checklist")
        s.toolCard?.recap = .init(open: 2, done: 1)
        XCTAssertEqual(s.islandURL(stale: false)?.host, "day")
    }

    func testACompactTapCannotRestartAnActiveIslandMicrophone() {
        for phase in [State.Phase.listening, .thinking, .speaking] {
            var voice = State(phase: phase, snippet: "")
            XCTAssertFalse(voice.canStopIslandVoice)
            voice.isVoiceSession = true
            XCTAssertTrue(voice.canStopIslandVoice)
            XCTAssertEqual(voice.islandURL(stale: true)?.host, "island")
            XCTAssertEqual(voice.islandURL(stale: false)?.host, "island")
            voice.phase = .ended
            XCTAssertFalse(voice.canStopIslandVoice)
            XCTAssertEqual(voice.islandURL(stale: false)?.host, "listen")
        }
    }
}
