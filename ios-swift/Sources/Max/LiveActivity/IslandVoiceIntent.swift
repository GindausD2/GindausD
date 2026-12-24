import AppIntents
import Foundation

/// Included in both targets; iOS executes this system intent in the host app.
struct ActivateMaxIntent: AudioRecordingIntent, LiveActivityIntent {
    static let title: LocalizedStringResource = "Activate Max"
    static let description = IntentDescription("Ask Max a voice question and get its reply without opening the app.")
    static let openAppWhenRun = false
    @available(iOS 26.0, *)
    static let supportedModes: IntentModes = [.background, .foreground(.dynamic)]
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

    @MainActor func perform() async throws -> some IntentResult {
        #if MAX_ACTIVITY_EXTENSION
        // AudioRecordingIntent / LiveActivityIntent must be dispatched to Max.
        throw NSError(domain: "Max.Island", code: 1, userInfo: [NSLocalizedDescriptionKey: "Open Max once, then try again."])
        #else
        do {
            try await IslandVoiceTurn.shared.activate(direct: true, returnWhenListening: true)
        } catch let error as IslandVoiceTurn.ForegroundNeeded {
            guard #available(iOS 26.0, *) else { throw error }
            try await continueInForeground("Open Max to finish setting up voice?", alwaysConfirm: true)
            MaxShortcutRequest.enqueue(.voice)
        }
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
        IslandVoiceTurn.shared.endSession()
        #endif
        return .result()
    }
}

struct ReviewIslandThoughtIntent: LiveActivityIntent {
    static var isDiscoverable: Bool { false }
    static let title: LocalizedStringResource = "Review Max Thought"
    static let openAppWhenRun = false
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

    @Parameter(title: "Recording ID") var captureID: String
    @Parameter(title: "Action") var action: String
    init() {}

    init(id: UUID, action: String) {
        self.captureID = id.uuidString
        self.action = action
    }

    @MainActor func perform() async throws -> some IntentResult {
        #if MAX_ACTIVITY_EXTENSION
        throw NSError(domain: "Max.Thought", code: 1, userInfo: [NSLocalizedDescriptionKey: "Open Max to manage this recording."])
        #else
        guard let id = UUID(uuidString: captureID),
              IslandVoiceTurn.shared.handleThoughtAction(id: id, action: action) else {
            throw IslandVoiceTurn.Notice("This recording is no longer active.")
        }
        #endif
        return .result()
    }
}
