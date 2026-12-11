import AppIntents
import Foundation

/// Included in both targets; iOS executes this system intent in the host app.
struct ActivateMaxIntent: AudioRecordingIntent, LiveActivityIntent {
    static let title: LocalizedStringResource = "Activate Max"
    static let description = IntentDescription("Ask Max a voice question and get its reply without opening the app.")
    static let openAppWhenRun = false
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

    @MainActor func perform() async throws -> some IntentResult {
        #if MAX_ACTIVITY_EXTENSION
        // AudioRecordingIntent / LiveActivityIntent must be dispatched to Max.
        throw NSError(domain: "Max.Island", code: 1, userInfo: [NSLocalizedDescriptionKey: "Open Max once, then try again."])
        #else
        try await IslandVoiceTurn.shared.activate()
        #endif
        return .result()
    }
}

struct EndMaxVoiceIntent: AudioRecordingIntent, LiveActivityIntent {
    static var isDiscoverable: Bool { false }
    static let title: LocalizedStringResource = "End Max Conversation"
    static let openAppWhenRun = false
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

    @MainActor func perform() async throws -> some IntentResult {
        #if MAX_ACTIVITY_EXTENSION
        throw NSError(domain: "Max.Island", code: 1, userInfo: [NSLocalizedDescriptionKey: "Open Max to end this conversation."])
        #else
        IslandVoiceTurn.shared.cancel()
        #endif
        return .result()
    }
}
