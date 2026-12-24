#if DEBUG && targetEnvironment(simulator)
import XCTest

/// Run only against the disposable simulator created by capture-island.sh.
/// These are raw screens for review. A requested gesture doesn't prove that
/// SpringBoard exposed the corresponding surface or rendered a specific pixel.
@MainActor
final class IslandSurfaceTests: XCTestCase {
    func testSpringBoardSurfaces() async throws {
        let model = ProcessInfo.processInfo.environment["SIMULATOR_DEVICE_NAME"] ?? ""
        guard model.hasPrefix("MaxIslandTest-") else { throw XCTSkip("Disposable simulator required") }
        let duo = model.contains("-duo-")
        let confirmed = ProcessInfo.processInfo.environment["MAX_ISLAND_CAPTURE_STATE"] == "active:listening"
        // capture-island.sh starts Max, reads back ActivityKit, then opens
        // Settings. Relaunching Max here terminates the process under test.
        // Keep a confirmed session intact, including on the Duo status rail.
        if !confirmed {
            let app = XCUIApplication()
            app.launchArguments = ["--duo-island-screenshot", "--island-ui-test"]
            app.launch()
            let marker = app.staticTexts["max-island-activity-state"]
            guard marker.waitForExistence(timeout: 15), marker.wait(
                for: \.label, toEqual: "ActivityKit fixture · active:listening", timeout: 15) else {
                try await photograph("00-Unconfirmed")
                throw XCTSkip("No confirmed listening fixture, skipping system gestures.")
            }
        }

        let settings = XCUIApplication(bundleIdentifier: "com.apple.Preferences")
        settings.activate()
        guard settings.wait(for: .runningForeground, timeout: 20) else {
            try await photograph("00-Foreground")
            throw XCTSkip("Settings did not enter foreground.")
        }
        let system = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        // A first launch on the Duo can take several seconds before the
        // status rail settles. Photograph every screen before the gesture.
        try await Task.sleep(for: .seconds(duo ? 9 : 4))
        try await photograph("01-Compact-Attempt")
        // Prefer the accessible listening region. Some simulator releases hide
        // the Island from UI automation. The fallback is a test gesture only.
        let region = system.descendants(matching: .any)
            .matching(NSPredicate(format: "label CONTAINS[c] %@", "Listening")).firstMatch
        if region.waitForExistence(timeout: 2), region.isHittable {
            region.press(forDuration: 1.0)
        } else {
            let position = duo ? CGVector(dx: 0.895, dy: 0.135) : CGVector(dx: 0.50, dy: 0.043)
            // Use the screen frame. Settings may not include the status rail.
            system.coordinate(withNormalizedOffset: position).press(forDuration: 1.0)
        }
        try await photograph("02-Expanded-Attempt")
        try await Task.sleep(for: .milliseconds(1050))
        try await photograph("02-Expanded-Settled")
        // XCUIDevice has no public lock button. Notification Center may expose
        // the same card. It is never labeled as a locked-device screenshot.
        XCUIDevice.shared.press(.home)
        try await Task.sleep(for: .seconds(1))
        let start = system.coordinate(withNormalizedOffset: CGVector(dx: 0.16, dy: 0.002))
        let end = system.coordinate(withNormalizedOffset: CGVector(dx: 0.16, dy: 0.84))
        start.press(forDuration: 0.05, thenDragTo: end)
        try await photograph("03-Notification-Center-Attempt")
        XCUIDevice.shared.press(.home)
    }

    private func photograph(_ label: String) async throws {
        try await Task.sleep(for: .milliseconds(900))
        for (index, screen) in XCUIScreen.screens.enumerated() {
            let capture = XCTAttachment(screenshot: screen.screenshot())
            capture.name = label + "-Display-" + String(index)
            capture.lifetime = .keepAlways
            add(capture)
        }
    }
}
#endif
