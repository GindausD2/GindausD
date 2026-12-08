import XCTest
@testable import Max

final class ReliabilityUpgradeTests: XCTestCase {
    func testBlankProviderTranscriptPreservesReviewableSpeech() {
        XCTAssertEqual(VoiceService.selectTranscript(server: "   ", preview: "Book the room.").text, "Book the room.")
        XCTAssertTrue(VoiceService.selectTranscript(server: nil, preview: "Book the room.").usedPreview)
        XCTAssertNil(VoiceService.selectTranscript(server: nil, preview: " ").text)
        XCTAssertFalse(VoiceService.selectTranscript(server: "Book the boardroom.", preview: "Book the room.").usedPreview)
    }

    func testLocalWeatherNeverRedirectsNamedForecastsToCurrentLocation() {
        XCTAssertTrue(LocalWeatherRequest.recognizes("What’s the weather here?"))
        XCTAssertTrue(LocalWeatherRequest.recognizes("Max, what's the weather?"))
        XCTAssertFalse(LocalWeatherRequest.recognizes("What's the weather in Lagos?"))
        XCTAssertFalse(LocalWeatherRequest.recognizes("What's the weather tomorrow?"))
    }

    func testProjectRecallUsesLongerNameWithoutHidingExplicitlyMentionedProjects() {
        let projects = ["Atlas", "Atlas Mobile"]
        XCTAssertEqual(ProjectResume.matchingProjectNames(projects, in: "Where did I leave off with Atlas Mobile?", exact: false), ["Atlas Mobile"])
        XCTAssertEqual(ProjectResume.matchingProjectNames(projects, in: "Where did I leave off with Atlas and Atlas Mobile?", exact: false), projects)
    }
}
