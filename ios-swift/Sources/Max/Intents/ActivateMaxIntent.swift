import Foundation
import AppIntents

import ActivityKit

/// Standby is silent. Only an explicit voice invocation may start the microphone.
struct StartMaxIslandIntent: LiveActivityIntent {
    static var title: LocalizedStringResource = "Start Max Island"
    static var description = IntentDescription("Show Max’s orb without opening the app.")
    static let openAppWhenRun = false
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

    @MainActor func perform() async throws -> some IntentResult {
        _ = try await IslandVoiceTurn.authorizedScope()
        try IslandVoiceTurn.requireActivity()
        return .result()
    }
}

struct SaveThoughtIntent: AppIntent {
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

// MARK: - MaxShortcuts
//
// Registers the intent with the Shortcuts app and Action Button picker.

struct MaxShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: StartMaxIslandIntent(),
            phrases: ["Show \(.applicationName) Island", "Start \(.applicationName) Island"],
            shortTitle: "Start Max Island",
            systemImageName: "capsule"
        )
        AppShortcut(
            intent: SaveThoughtIntent(),
            phrases: ["Record a memory with \(.applicationName)", "Capture an idea with \(.applicationName)"],
            shortTitle: "Record a Memory",
            systemImageName: "mic.badge.plus"
        )
        AppShortcut(
            intent: ActivateMaxIntent(),
            phrases: [
                "Activate \(.applicationName)",
                "Start \(.applicationName)",
                "Open \(.applicationName)"
            ],
            shortTitle: "Activate Max",
            systemImageName: "waveform.circle.fill"
        )
        AppShortcut(
            intent: SaveMaxThoughtIntent(),
            phrases: ["Save a thought in \(.applicationName)"],
            shortTitle: "Save a thought",
            systemImageName: "waveform"
        )
    }
}
