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

    func testShortcutContractsDoNotOpenTheApp() {
        func recording<T: AudioRecordingIntent & LiveActivityIntent>(_: T.Type) {}
        recording(ActivateMaxIntent.self)
        XCTAssertFalse(ActivateMaxIntent.openAppWhenRun)
        XCTAssertFalse(StartMaxIslandIntent.openAppWhenRun)
    }
}
