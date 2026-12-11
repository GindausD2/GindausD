import ActivityKit
import AVFoundation
import Foundation
import Speech
import UIKit

/// A bounded, user-initiated conversation. Never resume after interruption or cancellation.
@MainActor
final class IslandVoiceTurn {
    static let shared = IslandVoiceTurn()
    private var turn: Task<Void, Error>?
    private var ownsAudio = false
    private var wasInterrupted = false
    private var reminderProposal: IslandReminderAction?
    var isRunning: Bool { turn != nil }

    struct Notice: LocalizedError {
        let text: String
        init(_ text: String) { self.text = text }
        var errorDescription: String? { text }
    }

    static func authorizedScope() async throws -> String {
        let auth = AuthService.shared
        for _ in 0..<30 where auth.isRestoringSession { try await Task.sleep(for: .milliseconds(100)) }
        guard !auth.isRestoringSession, !auth.isUpgradingDemo, !auth.isDemoExpired,
              let user = auth.currentUser, let id = user.id else {
            throw Notice("Open Max to sign in or start your demo, then try again.")
        }
        let store = StoreKitService.shared
        if user.isDemo != true && !store.isSubscribed { await store.refreshEntitlements() }
        guard auth.currentUser?.id == id, !auth.isDemoExpired,
              user.allowsAccess(hasSubscription: store.isSubscribed, at: Date()) else {
            throw Notice("Open Max to check your access, then try again.")
        }
        return id
    }

    static func requireActivity() throws {
        switch LiveActivityService.shared.startPersistentSession() {
        case .started, .resumed: break
        case .disabled: throw Notice("Allow Live Activities for Max in Settings, then try again.")
        case .failed: throw Notice("Max couldn’t start the island. Open Max once, then try again.")
        }
    }

    func activate(screen: Data? = nil) async throws {
        if turn != nil {
            // A second deliberate activation cancels, never starts another recording.
            cancel()
            return
        }
        wasInterrupted = false
        let task = Task { try await self.run(screen: screen) }
        turn = task
        defer { turn = nil; reminderProposal = nil }
        try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
    }

    func cancel() {
        turn?.cancel()
        if ownsAudio {
            VoiceService.shared.stopRecording()
            VoiceService.shared.stopSpeaking()
            ownsAudio = false
        }
    }

    func interrupt() {
        wasInterrupted = true
        cancel()
    }

    static func endsConversation(_ text: String) -> Bool {
        ["end conversation", "end the conversation", "stop listening", "goodbye max"].contains(commandWords(text))
    }

    private static func commandWords(_ text: String) -> String {
        text.lowercased().split(whereSeparator: { !$0.isLetter }).joined(separator: " ")
    }

    func prepareReminder(input: [String: Any], scope: String) -> String {
        guard isRunning else { return "This conversation ended." }
        do {
            let proposal = try IslandReminderAction.proposal(input: input, scope: scope)
            reminderProposal = proposal
            LiveActivityService.shared.showToolCard(.init(kind: .reminder, line1: proposal.summary, line2: "Say Confirm or Cancel", iconName: "bell"))
            return "\(proposal.summary)? Say Confirm or Cancel."
        } catch {
            return error.localizedDescription
        }
    }

    private func answer(_ question: String, scope: String, history: [Message], screen: Data?) async throws -> String {
        if let proposal = reminderProposal {
            reminderProposal = nil
            switch Self.commandWords(question) {
            case "confirm", "yes", "yes confirm", "yes please": return await proposal.apply()
            case "cancel", "no", "no cancel", "no thanks": return "Okay. Your reminder is unchanged."
            default: break
            }
        }
        if screen == nil, let destination = ToolsService.navigationDestination(in: question) {
            return await ToolsService.shared.navigationReply(to: destination)
        }
        if screen == nil && Self.requestsScreen(question) {
            return "I can explain your screen if you share a screenshot with Max."
        }
        return try await ClaudeService.shared.islandAnswer(question, scope: scope, history: history, imageData: screen)
    }

    static func requestsScreen(_ question: String) -> Bool {
        let text = question.lowercased()
        return ["my screen", "this screen", "on screen", "on my screen", "what i'm looking at", "what i’m looking at", "what am i looking at"].contains { text.contains($0) }
    }

    private func run(screen: Data?) async throws {
        let scope = try await Self.authorizedScope()
        try Task.checkCancellation()
        if UIApplication.shared.applicationState == .active && screen == nil {
            MaxShortcutRequest.enqueue(.voice)
            return
        }
        try Self.requireActivity()
        let activity = LiveActivityService.shared
        let voice = VoiceService.shared
        defer { ownsAudio = false }
        func check() throws {
            try Task.checkCancellation()
            guard AuthService.shared.currentUser?.id == scope, !AuthService.shared.isDemoExpired,
                  activity.hasActiveIsland else { throw CancellationError() }
        }
        do {
            guard !voice.isRecording, !voice.isSpeaking, !voice.ownsThoughtRecording else {
                throw Notice("Finish the current recording or voice session, then try again.")
            }
            guard AVAudioApplication.shared.recordPermission == .granted,
                  SFSpeechRecognizer.authorizationStatus() == .authorized else {
                throw Notice("Talk to Max once in the app and allow Microphone and Speech Recognition.")
            }
            guard StorageService.shared.allowsCloudAI(scope: scope) else {
                throw Notice("Open Max and review AI privacy before asking a question.")
            }
            ownsAudio = true
            var history: [Message] = []
            var lastReply = ""
            for index in 0..<(screen == nil ? 4 : 1) {
                try check()
                try await voice.startRecording(localOnly: false, island: true)
                try check()
                if index == 0, UIApplication.shared.applicationState == .active {
                    UIImpactFeedbackGenerator(style: .soft).impactOccurred()
                }
                await activity.showIslandTurn(.listening, clearCard: index == 0)
                let spoken = try await listen(voice: voice, activity: activity, followUp: index > 0, check: check)
                try check()
                let question = spoken ?? (screen != nil ? "Explain what is visible in this screenshot and what it means." : nil)
                guard let question else {
                    if index == 0 { throw Notice("I didn’t catch that. Tap the Max logo to try again.") }
                    break
                }
                if Self.endsConversation(question) { break }

                await activity.showIslandTurn(.thinking, question, clearCard: true)
                let reply = try await answer(question, scope: scope, history: history, screen: screen)
                try check()
                guard !reply.isEmpty else { throw ClaudeError.invalidResponse }
                lastReply = reply
                history.append(Message(role: "user", content: question))
                history.append(Message(role: "assistant", content: reply))

                let settings = StorageService.shared.loadSettings()
                guard settings.voiceEnabled || reminderProposal != nil else { break }
                if !settings.voiceEnabled { continue }
                voice.speak(reply, preferredVoice: settings.preferredVoice, island: true)
                let clock = ContinuousClock()
                var lastUpdate: ContinuousClock.Instant?
                while voice.isSpeaking {
                    try check()
                    if !voice.isPreparingSpeech,
                       lastUpdate.map({ $0.duration(to: clock.now) >= .milliseconds(1400) }) ?? true {
                        lastUpdate = clock.now
                        await activity.showIslandTurn(.speaking, reply, level: Self.meter(voice.outputLevel))
                    }
                    try await Task.sleep(for: .milliseconds(120))
                }
                if lastUpdate == nil && reminderProposal == nil { break }
            }
            try check()
            await activity.showIslandTurn(.ended, lastReply)
        } catch {
            if ownsAudio { voice.stopRecording(); voice.stopSpeaking() }
            if AuthService.shared.currentUser?.id == scope, activity.hasActiveIsland, !voice.isRecording {
                let cancelled = error is CancellationError
                let phase: MaxActivityAttributes.ContentState.Phase = cancelled && !wasInterrupted ? .ended : .interrupted
                let text = wasInterrupted ? "Audio was interrupted. Tap Max to try again." : cancelled ? "" : error.localizedDescription
                await activity.showIslandTurn(phase, text, isStatus: true)
            }
            if !(error is CancellationError) { throw error }
        }
    }

    private func listen(voice: VoiceService, activity: LiveActivityService, followUp: Bool,
                        check: () throws -> Void) async throws -> String? {
        var endpoint = IslandQuestionEndpoint()
        let clock = ContinuousClock()
        let start = clock.now
        var lastUpdate = start
        while true {
            try check()
            guard voice.isRecording else { throw Notice("Recording was interrupted. Tap Max to try again.") }
            let elapsed = start.duration(to: clock.now)
            let preview = voice.transcript
            if lastUpdate.duration(to: clock.now) >= .milliseconds(1400) {
                lastUpdate = clock.now
                await activity.showIslandTurn(.listening, preview, level: Self.meter(voice.inputLevel))
            }
            if endpoint.finished(text: preview, elapsed: elapsed, initialSilence: followUp ? .seconds(6) : .seconds(9)) { break }
            try await Task.sleep(for: .milliseconds(120))
        }
        return await voice.finishIslandQuestion()
    }

    static func meter(_ level: CGFloat) -> UInt8 {
        guard level.isFinite else { return 0 }
        return UInt8((min(1, max(0, level)) * 10).rounded())
    }

}

/// Bound a single question; do not start a microphone again when a timeout fires.
struct IslandQuestionEndpoint {
    private var lastText = ""
    private var lastChange = Duration.zero

    mutating func finished(text: String, elapsed: Duration, initialSilence: Duration = .seconds(9)) -> Bool {
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if clean != lastText { lastText = clean; lastChange = elapsed }
        if elapsed >= .seconds(25) { return true }
        if clean.isEmpty { return elapsed >= initialSilence }
        return elapsed - lastChange >= .seconds(2)
    }
}
