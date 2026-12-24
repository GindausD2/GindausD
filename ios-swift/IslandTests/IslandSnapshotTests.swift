#if DEBUG && targetEnvironment(simulator) && MAX_ISLAND_SNAPSHOT_TESTS
import XCTest
import SwiftUI
import UIKit
@testable import Max

/// These are component tests. They exercise the widget's SwiftUI views, not the
/// system camera housing, margins, Live Activity authorization or gestures.
@MainActor
final class IslandSnapshotTests: XCTestCase {
    private typealias State = MaxActivityAttributes.ContentState
    private typealias Card = State.ToolCard

    func testVoiceAndActions() throws {
        XCTAssertNotNil(UIImage(named: "MaxLogo"), "Shared logo missing from the test host")
        let ready = State(phase: .idle, snippet: "")
        try capture("Ready", ready)
        var mac = ready
        mac.macLastActive = .now
        try capture("MacBook", mac)
        try capture("Stale-MacBook", mac, stale: true)

        var voice = State(phase: .listening, snippet: "")
        voice.audioLevel = 7
        voice.isVoiceSession = true
        try capture("Listening-Private", voice)
        voice.snippet = "Remind me to call Justin tomorrow at 9 AM"
        try capture("Listening", voice)
        try capture("Listening-Large-Text", voice, type: .accessibility1)
        try capture("Listening-Stale", voice, stale: true)
        voice.phase = .thinking
        voice.audioLevel = nil
        voice.snippet = ""
        try capture("Thinking", voice)
        voice.phase = .speaking
        voice.snippet = "I’ll remind you tomorrow at 9 AM."
        try capture("Speaking", voice)
        try capture("Interrupted", State(phase: .interrupted, snippet: ""))
        try capture("Ended", State(phase: .ended, snippet: ""))

        let reminder = Card(kind: .reminder, line1: "Call Justin", line2: "Tomorrow · 9:00 AM",
                            iconName: "checkmark", reminderStage: .set)
        try capture("Reminder", State(phase: .idle, snippet: "", toolCard: reminder))
        var draft = Card(kind: .email, line1: "Email draft", line2: "", iconName: "envelope")
        draft.draft = .init(id: UUID(), recipient: true, subject: true, body: false)
        try capture("Draft-Progress", State(phase: .idle, snippet: "", toolCard: draft))
        draft.draft = .init(id: UUID(), recipient: true, subject: true, body: true)
        try capture("Draft-Ready", State(phase: .idle, snippet: "", toolCard: draft))
        var recap = Card(kind: .recap, line1: "Your day", line2: "", iconName: "checklist")
        recap.recap = .init(open: 2, done: 3, openTitle: "Buy groceries", doneTitle: "Review deck")
        try capture("Recap", State(phase: .idle, snippet: "", toolCard: recap))
        var nudge = ready
        nudge.pendingEmails = 1
        try capture("Follow-Up", nudge)
    }

    func testToolsAndConfirmationStates() throws {
        // Never invoke an intent, fetch a live route or read an account in a snapshot.
        let examples: [(Card.Kind, String, String, String)] = [
            (.calendar, "Design review", "Tomorrow · 11:00 AM", "calendar"),
            (.call, "Call Justin", "Review before dialing", "phone.fill"),
            (.alarm, "Wake up", "7:15 AM", "alarm.fill"),
            (.uber, "Ride to the airport", "Review pickup", "car.fill"),
            (.flight, "Lagos to London", "Review flight options", "airplane"),
            (.weather, "Sunny", "25°C", "sun.max.fill"),
            (.news, "Morning headlines", "3 stories", "newspaper.fill"),
            (.briefing, "Your morning", "2 meetings · 3 tasks", "sunrise.fill"),
            (.meeting, "Weekly review", "In 10 minutes", "person.2.fill"),
            (.agent, "Preparing a report", "Reviewing open tasks", "doc.text"),
            (.device, "Link a device", "Confirm in Max", "link"),
            (.webSearch, "Results ready", "Review sources", "magnifyingglass"),
            (.completion, "Shopping list", "3 tasks completed", "checkmark.circle.fill"),
            (.failure, "Couldn’t finish", "Open Max to try again", "exclamationmark.circle"),
            (.offline, "Connection lost", "Try again when online", "wifi.slash"),
            (.memory, "Preference saved", "Review in Max Brain", "bookmark.fill"),
            (.thought, "Thought saved", "Review in Max", "bookmark.fill"),
            (.brain, "Weekly report", "Review the steps", "brain"),
            (.mac, "MacBook", "", "link")
        ]
        for (kind, title, detail, symbol) in examples {
            var card = Card(kind: kind, line1: title, line2: detail, iconName: symbol)
            if kind == .call { card.callRequestID = UUID() }
            if kind == .brain { card.brainID = UUID() }
            if kind == .weather { card.attributionURL = URL(string: "https://weatherkit.apple.com/legal-attribution.html") }
            try capture("Tool-" + kind.rawValue, State(phase: .idle, snippet: "", toolCard: card))
        }
        var prompt = Card(kind: .reminder, line1: "Buy groceries", line2: "In 30 minutes", iconName: "bell")
        prompt.awaitingConfirmation = true
        var question = State(phase: .listening, snippet: "", toolCard: prompt)
        question.isVoiceSession = true
        try capture("Groceries-Confirm", question)
        prompt.awaitingConfirmation = nil
        prompt.reminderStage = .setting
        try capture("Groceries-Setting", State(phase: .idle, snippet: "", toolCard: prompt))
        var timer = Card(kind: .alarm, line1: "Tea", line2: "", iconName: "timer")
        timer.countdownUntil = Date().addingTimeInterval(300)
        try capture("Timer", State(phase: .idle, snippet: "", toolCard: timer))
        var thought = State(phase: .idle, snippet: "")
        let thoughtID = UUID()
        thought.thought = .init(id: thoughtID, startedAt: .now)
        try capture("Thought-Recording", thought)
        thought.thought = .init(id: thoughtID, startedAt: nil)
        try capture("Thought-Review", thought)
        var reply = State(phase: .ended, snippet: "")
        reply.replyID = UUID()
        try capture("Reply-Private", reply)
        let inbox = State(phase: .idle, snippet: "", emailAlert: .init(count: 2, latestFrom: "", latestSubject: ""))
        try capture("Inbox", inbox)
        try capture("Camera", State(phase: .idle, snippet: "", camera: .init(stage: .captured)))
    }

    func testDirectionsWithAndWithoutMap() throws {
        var card = Card(kind: .directions, line1: "Apple Park", line2: "Cupertino",
                        iconName: "arrow.triangle.turn.up.right.diamond")
        card.navigationID = UUID()
        card.navigationURL = URL(string: "https://maps.apple.com/?daddr=Apple+Park")
        try capture("Directions-No-Map", State(phase: .idle, snippet: "", toolCard: card))
        let id = UUID()
        card.navigationPreview = id
        card.routeAsOf = .now
        card.routeArrival = Date().addingTimeInterval(720)
        card.routeSummary = "12 min · 4.2 mi"
        card.routeInstruction = "Turn right"
        // Unique test-only file. Unsigned simulator apps may lack an app group.
        let url = URL.cachesDirectory.appendingPathComponent("MaxIslandTest-\(id.uuidString).jpg")
        let sample = try XCTUnwrap(routeFixture().jpegData(compressionQuality: 0.96))
        try sample.write(to: url, options: .withoutOverwriting)
        defer { try? FileManager.default.removeItem(at: url) }
        let state = State(phase: .idle, snippet: "", toolCard: card)
        try capture("Directions-Test-Map", state)
        var fallback = state
        fallback.toolCard?.navigationPreview = nil
        let withMap = try render(IslandPresentation(state: state.displayState(), stale: false, lockScreen: false)
            .frame(width: 351))
        let withoutMap = try render(IslandPresentation(state: fallback.displayState(), stale: false, lockScreen: false)
            .frame(width: 351))
        XCTAssertNotEqual(withMap.pngData(), withoutMap.pngData(), "The test map had no visual effect")
    }

    // Deliberately schematic. No network, location services, user data or MapKit cache.
    private func routeFixture() -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: CGSize(width: 520, height: 260), format: format).image { image in
            let c = image.cgContext
            c.setFillColor(UIColor(white: 0.04, alpha: 1).cgColor)
            c.fill(CGRect(x: 0, y: 0, width: 520, height: 260))
            c.setStrokeColor(UIColor(white: 0.20, alpha: 1).cgColor)
            c.setLineWidth(5)
            for i in stride(from: 0, through: 600, by: 70) {
                c.move(to: CGPoint(x: i, y: 0))
                c.addLine(to: CGPoint(x: i - 100, y: 260))
            }
            for y in stride(from: -20, through: 260, by: 65) {
                c.move(to: CGPoint(x: 0, y: y))
                c.addLine(to: CGPoint(x: 520, y: y + 76))
            }
            c.strokePath()
            c.setStrokeColor(UIColor(red: 0.56, green: 0.88, blue: 1, alpha: 1).cgColor)
            c.setLineWidth(11)
            c.setLineCap(.round)
            c.setLineJoin(.round)
            c.move(to: CGPoint(x: 118, y: 196))
            c.addLine(to: CGPoint(x: 184, y: 131))
            c.addLine(to: CGPoint(x: 348, y: 143))
            c.addLine(to: CGPoint(x: 376, y: 62))
            c.addLine(to: CGPoint(x: 416, y: 62))
            c.strokePath()
            c.setFillColor(UIColor.white.cgColor)
            c.fillEllipse(in: CGRect(x: 402, y: 48, width: 28, height: 28))
            c.move(to: CGPoint(x: 137, y: 176))
            c.addLine(to: CGPoint(x: 121, y: 220))
            c.addLine(to: CGPoint(x: 109, y: 204))
            c.addLine(to: CGPoint(x: 92, y: 197))
            c.fillPath()
        }
    }

    private func capture(_ name: String, _ raw: State, stale: Bool = false, type: DynamicTypeSize = .large) throws {
        try autoreleasepool {
            let state = raw.displayState()
            XCTAssertLessThan(try JSONEncoder().encode(state).count, 3800)
            let regular = try regions(name, state, stale: stale, type: type, limited: false)
            let limited = try regions(name, state, stale: stale, type: type, limited: true)
            let sheet = VStack(alignment: .leading, spacing: 18) {
                Text("Max   /   " + name.replacingOccurrences(of: "-", with: " "))
                    .font(.title2.bold())
                HStack(alignment: .top, spacing: 24) { regular; limited }
                Text("SWIFTUI COMPONENT TEST   ·   Synthetic data   ·   System geometry excluded")
                    .font(.caption.monospaced()).foregroundStyle(.secondary)
            }
            .foregroundStyle(.white)
            .padding(24)
            .background(Color(red: 0.08, green: 0.10, blue: 0.13))
            let image = try render(sheet)
            let data = try save(image, as: "Test-" + name)
            let attachment = XCTAttachment(data: data, uniformTypeIdentifier: "public.png")
            attachment.name = "Test-" + name + ".png"
            attachment.lifetime = .keepAlways
            add(attachment)
        }
    }

    private func regions(_ name: String, _ state: State, stale: Bool, type: DynamicTypeSize,
                         limited: Bool) throws -> some View {
        // Widths are test proposals, not a claim about the system's precise bounds.
        let width: CGFloat = limited ? 320 : 351
        let label = limited ? "Limited" : "Standard"
        let prefix = "Test-" + label + "-" + name + "-"
        let leading = try render(IslandCompact(state: state, leading: true, limited: limited, stale: stale), type)
        let trailing = try render(IslandCompact(state: state, leading: false, limited: limited, stale: stale), type)
        let minimal = try render(IslandMinimal(limited: limited), type)
        let expanded = try render(IslandPresentation(state: state, stale: stale, lockScreen: false)
            .frame(width: width), type)
        let lock = try render(IslandPresentation(state: state, stale: stale, lockScreen: true)
            .frame(width: width), type)
        for (part, image) in [("Leading", leading), ("Trailing", trailing), ("Minimal", minimal),
                              ("Expanded", expanded), ("Lock", lock)] {
            if limited && part != "Expanded" && part != "Lock" {
                // Bounding rectangle must fit inside the HIG's 28-point circle.
                XCTAssertLessThanOrEqual(hypot(image.size.width, image.size.height), 28.5, prefix + part)
            }
            XCTAssertTrue(try hasVisiblePixels(image), "Blank widget region: " + prefix + part)
            _ = try save(image, as: prefix + part)
        }
        return VStack(alignment: .leading, spacing: 10) {
            Text(label + "  ·  \(Int(width)) pt proposal").font(.headline)
            HStack(spacing: 18) {
                VStack(alignment: .leading) {
                    Text("Compact regions")
                    HStack(spacing: 24) { Image(uiImage: leading); Image(uiImage: trailing) }
                        .padding(.horizontal, 12).frame(height: 38).background(.black, in: Capsule())
                }
                VStack(alignment: .leading) {
                    Text("Minimal")
                    Image(uiImage: minimal).frame(width: 38, height: 38).background(.black, in: Circle())
                }
            }
            Text("Expanded")
            Image(uiImage: expanded).padding(10).background(.black, in: RoundedRectangle(cornerRadius: 26))
            Text("Lock Screen")
            Image(uiImage: lock).padding(10).background(.black, in: RoundedRectangle(cornerRadius: 24))
        }.font(.footnote.weight(.medium))
    }

    private func render<V: View>(_ view: V, _ size: DynamicTypeSize = .large) throws -> UIImage {
        let renderer = ImageRenderer(content: view
            .environment(\.colorScheme, .dark)
            .environment(\.locale, Locale(identifier: "en_US"))
            .environment(\.dynamicTypeSize, size)
            .background(Color.black))
        renderer.scale = 3
        let image = try XCTUnwrap(renderer.uiImage)
        XCTAssertGreaterThan(image.size.width, 0)
        XCTAssertGreaterThan(image.size.height, 0)
        return image
    }

    private func hasVisiblePixels(_ image: UIImage) throws -> Bool {
        let source = try XCTUnwrap(image.cgImage)
        var sample = [UInt8](repeating: 0, count: 64 * 64)
        try sample.withUnsafeMutableBytes { bytes in
            let context = try XCTUnwrap(CGContext(data: bytes.baseAddress, width: 64, height: 64,
                bitsPerComponent: 8, bytesPerRow: 64, space: CGColorSpaceCreateDeviceGray(),
                bitmapInfo: CGImageAlphaInfo.none.rawValue))
            context.draw(source, in: CGRect(x: 0, y: 0, width: 64, height: 64))
        }
        return sample.contains { $0 > 16 }
    }

    private func save(_ image: UIImage, as name: String) throws -> Data {
        let directory = URL.cachesDirectory.appendingPathComponent("MaxIslandTestRenders", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let bytes = try XCTUnwrap(image.pngData())
        try bytes.write(to: directory.appendingPathComponent(name + ".png"), options: .atomic)
        return bytes
    }
}
#endif
