import XCTest
@testable import MaxBrain

final class IslandFactCommandTests: XCTestCase {
    func testPersonalProposalPreservesSpokenValue() {
        XCTAssertEqual(IslandFactCommand.parse("Hey Max, please remember that my color is Glacier Blue."),
                       .propose(key: "color", value: "Glacier Blue"))
        XCTAssertEqual(IslandFactCommand.parse("Remember my job is iOS developer"),
                       .propose(key: "job", value: "iOS developer"))
        XCTAssertNil(IslandFactCommand.parse("Do you remember my color?"))
        XCTAssertNil(IslandFactCommand.parse("Max, remind me to call Justin."))
    }

    func testNoImplicitOrPartialApproval() {
        for phrase in ["Remember my password is a secret", "Remember my project is Blue",
                       "Remember my job is marketing. Send my email", "Remember my color is",
                       "Remember my key is " + String(repeating: "a", count: 70)] {
            XCTAssertEqual(IslandFactCommand.parse(phrase), .reviewInApp)
        }
        XCTAssertTrue(IslandFactCommand.confirms("Confirm."))
        for words in ["yes", "Cancel", "Do not confirm", "Confirm and send", "confirm 2"] {
            XCTAssertFalse(IslandFactCommand.confirms(words))
        }
    }
}
