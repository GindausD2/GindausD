import MapKit
import XCTest
@testable import Max

final class NavigationPreviewTests: XCTestCase {
    @MainActor
    func testExplicitDirectionsAndNearbyPromptsStayLocal() {
        XCTAssertEqual(ToolsService.navigationDestination(in: "Hey Max, please navigate to Apple Park."), "Apple Park")
        XCTAssertEqual(ToolsService.navigationDestination(in: "Can you give me directions to Apple Park, please?"), "Apple Park")
        XCTAssertEqual(ToolsService.navigationDestination(in: "Get me driving directions to Lagos"), "Lagos")
        XCTAssertEqual(ToolsService.navigationDestination(in: "Set a navigation to Apple Park"), "Apple Park")
        XCTAssertEqual(ToolsService.navigationDestination(in: "Show me directions to the nearest cafe"), "the nearest cafe")
        let nearby = ToolsService.navigationDestination(in: "Find a grocery store near me.")
        XCTAssertEqual(ToolsService.nearbySearchTerm(nearby ?? ""), "grocery store")
        XCTAssertNil(ToolsService.navigationDestination(in: "Can you take me to dinner in this story?"))
        XCTAssertNil(ToolsService.navigationDestination(in: "Remind me to get directions to Apple Park"))
        XCTAssertNil(ToolsService.navigationDestination(in: "Tell me about Apple Park"))
    }

    @MainActor
    func testUniqueMatchDoesNotSilentlyPickAmongNamesakes() {
        let service = NavigationPreviewService.self
        XCTAssertEqual(service.uniqueIndex(for: "apple park", in: ["Apple Park Visitor Center", "Apple Park"]), 1)
        XCTAssertNil(service.uniqueIndex(for: "Apple Park", in: ["Apple Park", "Apple Park"]))
        XCTAssertNil(service.uniqueIndex(for: "Park", in: [nil, "Hyde Park"]))
        XCTAssertNil(service.uniqueIndex(for: "Park", in: []))
    }

    @MainActor
    func testDirectionsLinkHasOnlyDestinationAndMode() throws {
        let destination = CLLocationCoordinate2D(latitude: 37.334, longitude: -122.009)
        let url = try XCTUnwrap(NavigationPreviewService.directionsURL(to: destination))
        let parts = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false))
        XCTAssertEqual(parts.scheme, "https")
        XCTAssertEqual(parts.host, "maps.apple.com")
        XCTAssertEqual(parts.queryItems, [URLQueryItem(name: "daddr", value: "37.334,-122.009"),
                                         URLQueryItem(name: "dirflg", value: "d")])
        var card = ToolCard(kind: .directions, line1: "", line2: "", iconName: "map.fill")
        card.navigationURL = url
        XCTAssertEqual(card.safeMapsURL, url)
        let spoken = NavigationPreviewService.Preview(url: url).spoken
        XCTAssertFalse(spoken.contains("37.334"))
        XCTAssertNil(NavigationPreviewService.directionsURL(to: .init(latitude: .nan, longitude: 0)))
    }

    @MainActor
    func testRouteFieldsNeverInventDistanceOrInstructions() {
        let service = NavigationPreviewService.self
        XCTAssertNil(service.summary(seconds: .nan, meters: 1))
        XCTAssertNil(service.summary(seconds: 60, meters: 0))
        XCTAssertNotNil(service.summary(seconds: 720, meters: 6759))
        XCTAssertNil(service.upcomingStep([(0, "Arrived"), (40, " ")]))
        XCTAssertEqual(service.upcomingStep([(0, "Begin"), (60, "Turn left"), (90, "Turn right")]), "Turn left")
    }

    @MainActor
    func testRouteViewportProtectsBothMarkersFromFadeAndAttribution() {
        let destination = CLLocationCoordinate2D(latitude: 37.334, longitude: -122.009)
        let end = MKMapPoint(destination)
        let start = MKMapPoint(x: end.x - 13000, y: end.y + 4300)
        let route = MKMapRect(x: start.x, y: end.y, width: end.x - start.x, height: start.y - end.y)
        let viewport = NavigationSnapshot.viewport(destination: destination, route: route)
        for marker in [start, end] {
            let x = (marker.x - viewport.minX) / viewport.width * NavigationSnapshot.size.width
            let y = (marker.y - viewport.minY) / viewport.height * NavigationSnapshot.size.height
            XCTAssertTrue((30...105).contains(x))
            XCTAssertTrue((11...42).contains(y))
        }
    }

    @MainActor
    func testRequestDeadlineAndLateCallback() async {
        var callback: ((String?) -> Void)?
        var cancellations = 0
        let result: String? = await NavigationRequest.run(seconds: 0.02, start: { callback = $0 },
                                                          cancel: { cancellations += 1 })
        callback?("too late")
        XCTAssertNil(result)
        XCTAssertEqual(cancellations, 1)
        let success: String? = await NavigationRequest.run(seconds: 1, start: { $0("ok") }, cancel: {})
        XCTAssertEqual(success, "ok")
    }
}
