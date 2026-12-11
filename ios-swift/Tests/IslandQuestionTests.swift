import XCTest
import AppIntents
@testable import Max

final class IslandQuestionTests: XCTestCase {
    func testSpeechChangeRestartsEndOfQuestionWindow() {
        var gate = IslandQuestionEndpoint()
        XCTAssertFalse(gate.finished(text: "How", elapsed: .seconds(1)))
        XCTAssertFalse(gate.finished(text: "How are you?", elapsed: .milliseconds(2900)))
        XCTAssertFalse(gate.finished(text: "How are you?", elapsed: .seconds(4)))
        XCTAssertTrue(gate.finished(text: "How are you?", elapsed: .seconds(5)))
    }

    func testSilentAndContinuouslyChangingInputBothEnd() {
        var gate = IslandQuestionEndpoint()
        XCTAssertFalse(gate.finished(text: "  ", elapsed: .seconds(8)))
        XCTAssertTrue(gate.finished(text: "", elapsed: .seconds(9)))
        XCTAssertTrue(gate.finished(text: "new words", elapsed: .seconds(25)))
    }

    @MainActor
    func testVoiceStopCommandsAndAudioMeter() {
        XCTAssertTrue(IslandVoiceTurn.endsConversation("End the conversation."))
        XCTAssertFalse(IslandVoiceTurn.endsConversation("How do I end a conversation?"))
        XCTAssertEqual(IslandVoiceTurn.meter(.nan), 0)
        XCTAssertEqual(IslandVoiceTurn.meter(-1), 0)
        XCTAssertEqual(IslandVoiceTurn.meter(0.58), 6)
        XCTAssertEqual(IslandVoiceTurn.meter(2), 10)
    }

    func testFollowUpSilenceEndsTheTurnEarlier() {
        var gate = IslandQuestionEndpoint()
        XCTAssertFalse(gate.finished(text: "", elapsed: .seconds(5), initialSilence: .seconds(6)))
        XCTAssertTrue(gate.finished(text: "", elapsed: .seconds(6), initialSilence: .seconds(6)))
    }

    func testShortcutContractsDoNotOpenTheApp() {
        func recording<T: AudioRecordingIntent & LiveActivityIntent>(_: T.Type) {}
        recording(ActivateMaxIntent.self)
        XCTAssertFalse(ActivateMaxIntent.openAppWhenRun)
        XCTAssertFalse(StartMaxIslandIntent.openAppWhenRun)
    }
}
