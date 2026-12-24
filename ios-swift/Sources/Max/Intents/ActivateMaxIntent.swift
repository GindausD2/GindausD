import Foundation
import AppIntents

import ActivityKit
import UIKit
import UniformTypeIdentifiers

/// Standby is silent. Only an explicit voice invocation may start the microphone.
struct StartMaxIslandIntent: LiveActivityIntent {
    static var isDiscoverable: Bool { false }
    static var title: LocalizedStringResource = "Start Max Island"
    static var description = IntentDescription("Show the Max logo without opening the app.")
    static let openAppWhenRun = false
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

    @MainActor func perform() async throws -> some IntentResult {
        _ = try await IslandVoiceTurn.authorizedScope()
        try IslandVoiceTurn.requireActivity()
        return .result()
    }
}

struct SaveThoughtIntent: AppIntent {
    static var isDiscoverable: Bool { false }
    static var title: LocalizedStringResource = "Record a Memory"
    static var description = IntentDescription(
        "Opens Max to record a thought for you to review and save to Memory.",
        categoryName: "Max AI"
    )
    static var openAppWhenRun = true

    func perform() async throws -> some IntentResult {
        await MainActor.run { MaxShortcutRequest.enqueue(.saveThought) }
        return .result()
    }
}

/// Shortcuts supplies an explicitly captured image; Max never captures another app itself.
struct AskMaxAboutScreenIntent: AudioRecordingIntent, LiveActivityIntent {
    static let title: LocalizedStringResource = "Ask Max About Screen"
    static let description = IntentDescription("Share a screenshot with Max and ask a spoken question without opening Max. The screenshot is sent to Max’s AI service after your existing AI privacy consent.")
    static let openAppWhenRun = false
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

    @Parameter(title: "Screenshot", supportedTypeIdentifiers: ["public.image"])
    var screenshot: IntentFile

    @MainActor func perform() async throws -> some IntentResult {
        let scope = try await IslandVoiceTurn.authorizedScope()
        guard StorageService.shared.allowsCloudAI(scope: scope) else {
            throw IslandVoiceTurn.Notice("Open Max and review AI privacy before sharing a screenshot.")
        }
        guard screenshot.data.count <= 25_000_000,
              let image = UIImage(data: screenshot.data), let jpeg = PhotoUpload.jpeg(image) else {
            throw IslandVoiceTurn.Notice("Choose a readable screenshot and try again.")
        }
        try await IslandVoiceTurn.shared.activate(screen: jpeg, returnWhenListening: true)
        return .result()
    }
}

// MARK: - MaxShortcuts
//
// Registers the intent with the Shortcuts app and Action Button picker.

struct MaxShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: ActivateMaxIntent(),
            phrases: ["Activate \(.applicationName)", "Talk to \(.applicationName)"],
            shortTitle: "Activate Max",
            systemImageName: "waveform.circle.fill"
        )
    }
}
