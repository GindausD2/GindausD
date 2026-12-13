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
    private var calendarProposal: IslandCalendarChange?
    private var awaitingConfirmation: Bool { reminderProposal != nil || calendarProposal != nil }
    private var thoughtAction: String?
    private var thoughtState: MaxActivityAttributes.ContentState.ThoughtCaptureState?
    private var recentConversation: (scope: String, messages: [Message], expires: Date)?
    private var pendingCall: (id: UUID, scope: String, target: String, expires: Date)?
    var isRunning: Bool { turn != nil }

    func context(for scope: String, now: Date = .now) -> [Message] {
        guard let recentConversation else { return [] }
        guard recentConversation.scope == scope, recentConversation.expires > now else {
            self.recentConversation = nil
            return []
        }
        return recentConversation.messages
    }

    func takeCall(id: UUID, scope: String, now: Date = .now) -> String? {
        guard let pendingCall, pendingCall.id == id, pendingCall.scope == scope,
              pendingCall.expires > now else { return nil }
        self.pendingCall = nil
        return pendingCall.target
    }

    func endSession() {
        recentConversation = nil
        pendingCall = nil
        cancel()
    }

    struct Notice: LocalizedError {
        let text: String
        init(_ text: String) { self.text = text }
        var errorDescription: String? { text }
    }

    struct ForegroundNeeded: LocalizedError {
        var errorDescription: String? { "Open Max to use voice or grant the required permissions." }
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
        case .disabled: throw ForegroundNeeded()
        case .failed: throw Notice("Max couldn’t start the island. Open Max once, then try again.")
        }
    }

    func activate(screen: Data? = nil) async throws {
        if turn != nil {
            // A second deliberate activation cancels, never starts another recording.
            endSession()
            return
        }
        wasInterrupted = false
        let task = Task { try await self.run(screen: screen) }
        turn = task
        defer {
            turn = nil
            reminderProposal = nil
            calendarProposal = nil
            thoughtAction = nil
            thoughtState = nil
        }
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

    static func callTarget(in text: String) -> String? {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let prefix = text.range(of: #"^(?:(?:hey\s+)?max[,\s]+)?(?:(?:can|could|would)\s+you\s+|please\s+)?call\s+"#,
                                      options: [.caseInsensitive, .regularExpression]) else { return nil }
        let target = text[prefix.upperBound...].replacingOccurrences(of: #"[,\s]+please[.!?]*$|[.!?]+$"#, with: "",
                                                                       options: [.caseInsensitive, .regularExpression])
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !target.isEmpty, target.count <= 120 else { return nil }
        return target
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

    func prepareCalendar(input: [String: Any], scope: String) -> String {
        guard isRunning else { return "This conversation ended." }
        do {
            let proposal = try IslandCalendarChange.proposal(input: input, scope: scope)
            calendarProposal = proposal
            LiveActivityService.shared.showToolCard(.init(kind: .calendar, line1: proposal.summary,
                                                           line2: "Say Confirm or Cancel", iconName: "calendar"))
            return "\(proposal.summary)? Say Confirm or Cancel."
        } catch { return error.localizedDescription }
    }

    private func answer(_ question: String, scope: String, history: [Message], screen: Data?) async throws -> String {
        if awaitingConfirmation {
            let reminder = reminderProposal
            let calendar = calendarProposal
            reminderProposal = nil
            calendarProposal = nil
            switch Self.commandWords(question) {
            case "confirm", "yes", "yes confirm", "yes please":
                if let reminder { return await reminder.apply() }
                if let calendar { return calendar.apply() }
            case "cancel", "no", "no cancel", "no thanks": return "Okay. Nothing changed."
            default: break
            }
        }
        if screen == nil, let alarm = IslandAlarmRequest.parse(question) {
            return await alarm.execute(scope: scope)
        }
        if screen == nil, let target = Self.callTarget(in: question) {
            let id = UUID()
            pendingCall = (id, scope, target, Date().addingTimeInterval(120))
            var card = ToolCard(kind: .call, line1: "Call \(target)", line2: "Review in Max", iconName: "phone.fill")
            card.callRequestID = id
            LiveActivityService.shared.showToolCard(card)
            return "I can help call \(target). Tap Call to review."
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
                throw ForegroundNeeded()
            }
            guard StorageService.shared.allowsCloudAI(scope: scope) else {
                throw ForegroundNeeded()
            }
            ownsAudio = true
            var history = screen == nil ? context(for: scope) : []
            var lastReply = ""
            for index in 0..<(screen == nil ? 7 : 1) {
                if index == 6 && !awaitingConfirmation { break }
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
                if Self.endsConversation(question) {
                    recentConversation = nil
                    pendingCall = nil
                    break
                }
                if screen == nil && Self.requestsThought(question) {
                    await activity.showIslandTurn(.thinking, clearCard: true)
                    try await captureThought(scope: scope, voice: voice, activity: activity, check: check)
                    return
                }

                await activity.showIslandTurn(.thinking, question, clearCard: true)
                let reply = try await answer(question, scope: scope, history: history, screen: screen)
                try check()
                guard !reply.isEmpty else { throw ClaudeError.invalidResponse }
                lastReply = reply
                history.append(Message(role: "user", content: question))
                history.append(Message(role: "assistant", content: reply))
                if screen == nil {
                    history = Array(history.suffix(12))
                    recentConversation = (scope, history, Date().addingTimeInterval(300))
                }

                let settings = StorageService.shared.loadSettings()
                guard settings.voiceEnabled || awaitingConfirmation else { break }
                if !settings.voiceEnabled { continue }
                voice.speak(reply, preferredVoice: settings.preferredVoice, island: true)
                let clock = ContinuousClock()
                var lastUpdate: ContinuousClock.Instant?
                var peak: CGFloat = 0
                while voice.isSpeaking {
                    try check()
                    peak = max(peak, voice.outputLevel)
                    if !voice.isPreparingSpeech,
                       lastUpdate.map({ $0.duration(to: clock.now) >= .milliseconds(1400) }) ?? true {
                        lastUpdate = clock.now
                        await activity.showIslandTurn(.speaking, reply, level: Self.meter(peak))
                        peak = 0
                    }
                    try await Task.sleep(for: .milliseconds(120))
                }
                if lastUpdate == nil && !awaitingConfirmation { break }
            }
            try check()
            if let notice = voice.playbackNotice, !lastReply.isEmpty, !LiveActivityService.showsVoiceText {
                await activity.showIslandTurn(.ended, notice, isStatus: true)
            } else {
                await activity.showIslandTurn(.ended, lastReply)
            }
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

    static func requestsThought(_ question: String) -> Bool {
        ["save this thought", "save a thought", "max save this thought", "max save a thought",
         "record a thought", "max record a thought"].contains(commandWords(question))
    }

    func handleThoughtAction(id: UUID, action: String) -> Bool {
        guard let thoughtState, thoughtState.id == id, thoughtAction == nil else { return false }
        let allowed = thoughtState.startedAt != nil ? ["review"] : ["save", "discard"]
        guard allowed.contains(action) else { return false }
        thoughtAction = action
        return true
    }

    private func captureThought(scope: String, voice: VoiceService, activity: LiveActivityService,
                                check: () throws -> Void) async throws {
        let storage = StorageService.shared
        guard storage.usesSavedMemory else { throw Notice("Turn on Saved Memory in Max to save a thought.") }
        let started = Date()
        let id = UUID()
        try await voice.startRecording(localOnly: true, island: true)
        try check()
        let recording = MaxActivityAttributes.ContentState.ThoughtCaptureState(id: id, startedAt: started)
        thoughtState = recording
        voice.onRecordingLimit = { [weak self] in _ = self?.handleThoughtAction(id: id, action: "review") }
        defer {
            voice.onRecordingLimit = nil
            thoughtState = nil
            thoughtAction = nil
        }
        await activity.showIslandTurn(.listening, clearCard: true, thought: recording)
        while thoughtAction == nil {
            try check()
            guard voice.isRecording else { throw Notice("The thought recording was interrupted.") }
            try await Task.sleep(for: .milliseconds(1400))
            try check()
            await activity.showIslandTurn(.listening, voice.transcript, level: Self.meter(voice.inputLevel), thought: recording)
        }
        await activity.showIslandTurn(.thinking, "Preparing thought for review", isStatus: true)
        guard let captured = await voice.finishThoughtRecording() else { throw Notice("Max couldn’t finish this recording.") }
        try check()
        let text = captured.transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        guard captured.audio != nil || !text.isEmpty else { throw Notice("Max didn’t capture audio or hear any words.") }

        let review = MaxActivityAttributes.ContentState.ThoughtCaptureState(id: id, startedAt: nil)
        thoughtState = review
        thoughtAction = nil
        await activity.showIslandTurn(.thinking, text, thought: review)
        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(30)
        while thoughtAction == nil && clock.now < deadline {
            try check()
            try await Task.sleep(for: .milliseconds(150))
        }
        try check()
        guard thoughtAction == "save" else {
            await activity.showIslandTurn(.ended, "Thought discarded", isStatus: true)
            return
        }
        guard storage.usesSavedMemory else { throw Notice("Saved Memory is paused. The thought was discarded.") }
        let thought = MaxThought(id: id, title: text.isEmpty ? "Voice thought" : String(text.prefix(100)),
                                 createdAt: started, source: "Dynamic Island", audio: captured.audio,
                                 transcript: text.isEmpty ? nil : text)
        try ThoughtStore.shared.save(thought, expectedScope: scope.lowercased())
        if UIApplication.shared.applicationState == .active { UINotificationFeedbackGenerator().notificationOccurred(.success) }
        activity.showToolCard(.init(kind: .thought, line1: "Thought saved", line2: "", iconName: "checkmark.circle.fill"))
        await activity.showIslandTurn(.ended)
    }

    private func listen(voice: VoiceService, activity: LiveActivityService, followUp: Bool,
                        check: () throws -> Void) async throws -> String? {
        var endpoint = IslandQuestionEndpoint()
        let clock = ContinuousClock()
        let start = clock.now
        var lastUpdate = start
        var peak: CGFloat = 0
        while true {
            try check()
            guard voice.isRecording else { throw Notice("Recording was interrupted. Tap Max to try again.") }
            let elapsed = start.duration(to: clock.now)
            let preview = voice.transcript
            peak = max(peak, voice.inputLevel)
            if lastUpdate.duration(to: clock.now) >= .milliseconds(1400) {
                lastUpdate = clock.now
                await activity.showIslandTurn(.listening, preview, level: Self.meter(peak))
                peak = 0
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
