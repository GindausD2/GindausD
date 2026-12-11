import ActivityKit
import AVFoundation
import Foundation
import Speech
import UIKit

/// A short, user-initiated exchange. Never resume the microphone after a reply or interruption.
@MainActor
final class IslandVoiceTurn {
    static let shared = IslandVoiceTurn()
    private var turn: Task<Void, Error>?
    private var ownsAudio = false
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
        let task = Task { try await self.run(screen: screen) }
        turn = task
        defer { turn = nil }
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
            try await voice.startRecording(localOnly: false, island: true)
            try check()
            await activity.showIslandTurn(.listening)
            var endpoint = IslandQuestionEndpoint()
            let clock = ContinuousClock()
            let start = clock.now
            var lastPreview = ""
            var lastPreviewAt = start
            while true {
                try check()
                guard voice.isRecording else { throw Notice("Recording was interrupted. Try again.") }
                let preview = String(voice.transcript.suffix(160))
                if preview != lastPreview && lastPreviewAt.duration(to: clock.now) >= .milliseconds(900) {
                    lastPreview = preview
                    lastPreviewAt = clock.now
                    await activity.showIslandTurn(.listening, preview)
                }
                if endpoint.finished(text: voice.transcript, elapsed: start.duration(to: clock.now)) { break }
                try await Task.sleep(for: .milliseconds(150))
            }
            let spokenQuestion = await voice.finishIslandQuestion()
            guard let question = spokenQuestion ?? (screen != nil ? "Explain what is visible in this screenshot and what it means." : nil) else {
                throw Notice("I didn’t catch that. Press the Max logo to try again.")
            }
            try check()
            await activity.showIslandTurn(.thinking, question)
            var mood: MascotMood?
            let reply: String
            if screen == nil && Self.requestsScreen(question) {
                reply = "I can explain your screen if you share a screenshot. Run the Ask Max About Screen shortcut with a screenshot of this app."
                mood = .warm
            } else {
                reply = try await ClaudeService.shared.islandAnswer(question, scope: scope, imageData: screen) { mood = $0 }
            }
            try check()
            guard !reply.isEmpty else { throw ClaudeError.invalidResponse }
            let settings = StorageService.shared.loadSettings()
            if settings.voiceEnabled {
                voice.speak(reply, preferredVoice: settings.preferredVoice, island: true)
                var announcedSpeech = false
                while voice.isSpeaking {
                    if !voice.isPreparingSpeech && !announcedSpeech {
                        announcedSpeech = true
                        await activity.showIslandTurn(.speaking, reply, mood: mood?.rawValue)
                    }
                    try check()
                    try await Task.sleep(for: .milliseconds(180))
                }
            }
            try check()
            await activity.showIslandTurn(.idle, reply)
        } catch {
            if ownsAudio { voice.stopRecording(); voice.stopSpeaking() }
            if AuthService.shared.currentUser?.id == scope, activity.hasActiveIsland {
                let text = error is CancellationError ? "" : error.localizedDescription
                // Don't replace an unrelated recording or a newer foreground conversation.
                if !voice.isRecording && UIApplication.shared.applicationState != .active {
                    await activity.showIslandTurn(.idle, text)
                }
            }
            throw error
        }
    }
}

/// Bound a single question; do not start a microphone again when a timeout fires.
struct IslandQuestionEndpoint {
    private var lastText = ""
    private var lastChange = Duration.zero

    mutating func finished(text: String, elapsed: Duration) -> Bool {
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if clean != lastText { lastText = clean; lastChange = elapsed }
        if elapsed >= .seconds(25) { return true }
        if clean.isEmpty { return elapsed >= .seconds(9) }
        return elapsed - lastChange >= .seconds(2)
    }
}
