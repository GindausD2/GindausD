import ActivityKit
import AVFoundation
import Foundation
import Speech
import UIKit

/// A bounded, user-initiated conversation. Never resume after interruption or cancellation.
@MainActor
final class IslandVoiceTurn {
    static let shared = IslandVoiceTurn()
    private let session = IslandVoiceSession()
    private let replyBudget = IslandReplyBudget()
    private var ownsAudio = false
    private var beganInForeground = false
    func appDidBecomeActive() {
        // A cold-launch URL and the active scene change can arrive in either order.
        if !beganInForeground { cancel() }
    }
    private var wasInterrupted = false
    private var answeredByModel = false
    private var reminderProposal: IslandReminderAction?
    private var calendarProposal: IslandCalendarChange?
    private var promise: Commitment?
    private var factProposal: FactProposal?
    private var awaitingConfirmation: Bool { factProposal != nil || reminderProposal != nil || calendarProposal != nil || promise != nil }
    private var thoughtAction: String?
    private var thoughtState: MaxActivityAttributes.ContentState.ThoughtCaptureState?
    private var recentConversation: (scope: String, messages: [Message], expires: Date, generation: UUID?)?
    private var privateReply: (id: UUID, scope: String, answer: String, expiry: Date, generation: UUID?)?
    func readReply(_ id: UUID, scope: String, now: Date = .now) -> String? {
        guard let value = privateReply, value.id == id, value.scope == scope, value.expiry > now,
              StorageService.shared.accountScope == scope, StorageService.shared.memoryGeneration == value.generation else { return nil }
        return value.answer
    }
    private var pendingCall: (id: UUID, scope: String, target: String, expires: Date)?
    var isRunning: Bool { session.isRunning }

    func context(for scope: String, now: Date = .now) -> [Message] {
        guard let recentConversation else { return [] }
        guard recentConversation.scope == scope, recentConversation.expires > now,
              StorageService.shared.accountScope == scope, StorageService.shared.memoryGeneration == recentConversation.generation else {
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
        privateReply = nil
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
        case .disabled, .failed: throw ForegroundNeeded()
        }
    }

    func activate(screen: Data? = nil, direct: Bool = false, returnWhenListening: Bool = false) async throws {
        if isRunning {
            // A second deliberate activation cancels, never starts another recording.
            endSession()
            return
        }
        beganInForeground = direct && UIApplication.shared.applicationState == .active
        wasInterrupted = false
        privateReply = nil
        try await session.run(returnWhenListening: returnWhenListening) { [self] listening in
            defer {
                releaseAudio()
                beganInForeground = false
                promise = nil
                factProposal = nil
                IslandMailSession.shared.endTurn()
                reminderProposal = nil
                calendarProposal = nil
                thoughtAction = nil
                thoughtState = nil
            }
            try await run(screen: screen, direct: direct, listening: listening)
        }
    }

    func cancel() {
        session.cancel()
        releaseAudio()
    }

    private func releaseAudio() {
        replyBudget.finish()
        guard ownsAudio else { return }
        ownsAudio = false
        VoiceService.shared.endIslandAudio()
    }

    private func beginReply() throws {
        let app = UIApplication.shared
        let granted = replyBudget.start { expiry in
            let id = app.beginBackgroundTask(withName: "Max spoken reply", expirationHandler: expiry)
            guard id != .invalid else { return nil }
            return { app.endBackgroundTask(id) }
        } onExpiry: { [weak self] in self?.interrupt() }
        if !granted && app.applicationState == .background {
            throw Notice("Open Max to continue this conversation.")
        }
        try Task.checkCancellation()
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

    // A common, unambiguous request needs neither a model round trip nor a tool continuation.
    // Use exactly the same proposal, confirmation and permission checks as the full tool.
    static func relativeReminder(_ question: String) -> [String: String]? {
        let pattern = #"^(?:hey\s+)?(?:max[, ]+)?(?:please\s+)?remind me to (.{1,120}?) in ([1-9][0-9]{0,2}) (minutes?|hours?)[.!?]*$"#
        let text = question.trimmingCharacters(in: .whitespacesAndNewlines) as NSString
        guard let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive),
              let hit = regex.firstMatch(in: text as String, range: NSRange(location: 0, length: text.length)),
              let quantity = Int(text.substring(with: hit.range(at: 2))) else { return nil }
        let title = text.substring(with: hit.range(at: 1))
        guard title.range(of: #"\b(?:then|tomorrow|today|tonight|yesterday|every|in \d+)\b"#,
                          options: [.regularExpression, .caseInsensitive]) == nil else { return nil }
        let hours = text.substring(with: hit.range(at: 3)).lowercased().hasPrefix("hour")
        return ["operation": "create", "title": title, "minutesFromNow": String(quantity * (hours ? 60 : 1))]
    }

    private func askForConfirmation(_ kind: ToolCard.Kind, summary: String, icon: String) {
        var card = ToolCard(kind: kind, line1: summary, line2: "Say Confirm or Cancel", iconName: icon)
        card.awaitingConfirmation = true
        LiveActivityService.shared.showToolCard(card)
    }

    func prepareReminder(input: [String: Any], scope: String) -> String {
        guard isRunning else { return "This conversation ended." }
        do {
            let proposal = try IslandReminderAction.proposal(input: input, scope: scope)
            reminderProposal = proposal
            askForConfirmation(.reminder, summary: proposal.summary, icon: "bell")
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
            askForConfirmation(.calendar, summary: proposal.summary, icon: "calendar")
            return "\(proposal.summary)? Say Confirm or Cancel."
        } catch { return error.localizedDescription }
    }

    private func answer(_ question: String, scope: String, history: [Message], screen: Data?) async throws -> String {
        let storage = StorageService.shared
        if let proposed = factProposal {
            factProposal = nil
            guard IslandFactCommand.confirms(question) else { return "Nothing was saved." }
            try Task.checkCancellation()
            guard proposed.account == scope, storage.saveApprovedFact(proposed, value: proposed.value,
                source: "Confirmed by voice in Dynamic Island") != nil else {
                return "Memory changed or is paused. Nothing was saved."
            }
            recentConversation = nil
            LiveActivityService.shared.showToolCard(.init(kind: .memory, line1: "Saved in Memory",
                                                          line2: "Personal", iconName: "bookmark.fill"))
            return "Saved in your personal memory."
        }
        if awaitingConfirmation {
            let reminder = reminderProposal
            let calendar = calendarProposal
            let commitment = promise
            promise = nil
            reminderProposal = nil
            calendarProposal = nil
            switch Self.commandWords(question) {
            case "confirm", "yes", "yes confirm", "yes please":
                if let commitment {
                    try Task.checkCancellation()
                    try CommitmentStore.shared.save(commitment, scope: scope)
                    LiveActivityService.shared.showToolCard(.init(kind: .completion, line1: "Promise saved",
                        line2: "Review in Commitments", iconName: "checkmark.circle.fill"))
                    return "Promise saved. You can review it in Commitments."
                }
                if let reminder { return await reminder.apply() }
                if let calendar { return calendar.apply() }
            case "cancel", "no", "no cancel", "no thanks": return "Okay. Nothing changed."
            default: break
            }
        }
        if screen == nil, let command = IslandFactCommand.parse(question) {
            guard storage.usesSavedMemory else { return "Saved Memory is paused. Nothing was saved." }
            guard case let .propose(key, value) = command,
                  storage.loadSettings().voiceEnabled,
                  case let .review(proposal) = storage.resolveFact(key: key, value: value, project: nil),
                  proposal.project == nil else {
                return "Open Memory in Max to review this change. Nothing was saved."
            }
            let verb = proposal.previous == nil ? "Save" : "Update"
            let summary = "\(verb) personal memory, \(proposal.key) is \(value)?"
            guard summary.utf16.count <= 125 else { return "Open Memory in Max to review this change. Nothing was saved." }
            factProposal = proposal
            askForConfirmation(.memory, summary: summary, icon: "bookmark")
            return summary + " Say Confirm or Cancel."
        }
        if screen == nil, let filter = IslandDay.filter(question) {
            if filter != .completed { BrainHost.observe(.open, scope: scope) }
            if filter != .open { BrainHost.observe(.completed, scope: scope) }
            let day = try IslandDay.load(scope: scope, today: question.lowercased().contains("today"))
            LiveActivityService.shared.showToolCard(day.summary(filter, titles: LiveActivityService.showsVoiceText))
            return day.response(filter)
        }
        if screen == nil && ["is my mac connected", "is my macbook connected", "mac status", "check my mac",
                             "is max on my mac", "is my mac online"].contains(Self.commandWords(question)) {
            let activity = LiveActivityService.shared
            await activity.refreshMac()
            try Task.checkCancellation()
            guard scope == StorageService.shared.accountScope else { throw CancellationError() }
            var card = ToolCard(kind: .mac, line1: "MacBook", line2: "", iconName: "link")
            card.macStatusDisabled = !activity.macEnabled
            activity.showToolCard(card)
            return activity.macStatus
        }
        if screen == nil, let entry = CommitmentCommand.draft(question) {
            promise = entry
            let when = entry.dueDay.map { " by " + $0.formatted(date: .abbreviated, time: .omitted) } ?? ""
            let detail = "\(entry.person) · \(entry.task)\(when)"
            askForConfirmation(.recap, summary: "Save promise? " + detail, icon: "checklist")
            return "Save this promise to \(entry.person)\(when)? Say Confirm or Cancel."
        }
        if screen == nil, let input = Self.relativeReminder(question) {
            return prepareReminder(input: input, scope: scope)
        }
        if screen == nil, let alarm = IslandAlarmRequest.parse(question) {
            return await alarm.execute(scope: scope)
        }
        if screen == nil, ToolCard.requestsRideHandoff(question) {
            LiveActivityService.shared.showToolCard(.rideHandoff)
            return "Tap Open to choose your ride in Uber. Nothing has been booked."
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
        if screen == nil, let (answer, _) = storage.answerKnownFact(question) { return answer }
        let reply = try await ClaudeService.shared.islandAnswer(question, scope: scope, history: history, imageData: screen)
        answeredByModel = reply.canHandoff
        return ReplyText.display(reply.text)
    }

    static func requestsScreen(_ question: String) -> Bool {
        let text = question.lowercased()
        return ["my screen", "this screen", "on screen", "on my screen", "what i'm looking at", "what i’m looking at", "what am i looking at"].contains { text.contains($0) }
    }

    private func run(screen: Data?, direct: Bool, listening: @MainActor () -> Void) async throws {
        let scope = try await Self.authorizedScope()
        try Task.checkCancellation()
        if !direct && UIApplication.shared.applicationState == .active && screen == nil {
            MaxShortcutRequest.enqueue(.voice)
            return
        }
        try Self.requireActivity()
        let activity = LiveActivityService.shared
        let voice = VoiceService.shared
        guard let islandID = activity.activeIslandID else { throw ForegroundNeeded() }
        let dismissal = activity.stopVoiceOnDismissal()
        defer { dismissal?.cancel() }
        if activity.macEnabled { Task { await activity.refreshMac() } }
        func check() throws {
            try Task.checkCancellation()
            guard AuthService.shared.currentUser?.id == scope, !AuthService.shared.isDemoExpired,
                  activity.activeIslandID == islandID, StorageService.shared.accountScope == scope,
                  StorageService.shared.allowsCloudAI(scope: scope) else { throw CancellationError() }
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
                if index == 6 && !awaitingConfirmation && !IslandMailSession.shared.collecting { break }
                try check()
                let collectingMail = IslandMailSession.shared.collecting
                try await voice.startRecording(localOnly: false, island: true)
                replyBudget.finish()
                try check()
                if index == 0, UIApplication.shared.applicationState == .active {
                    UIImpactFeedbackGenerator(style: .soft).impactOccurred()
                }
                // Keep the reply visible through follow-up silence. Replace it only
                // when the next utterance has content and the user opted in.
                await activity.showIslandTurn(.listening, lastReply, clearCard: index == 0)
                try check()
                guard voice.isRecording else { throw Notice("Recording was interrupted. Tap Max to try again.") }
                if index == 0 { listening() }
                let spoken = try await listen(voice: voice, activity: activity, previousReply: lastReply,
                                              privateField: collectingMail || screen != nil, check: check)
                try check()
                let question = spoken ?? (screen != nil ? "Explain what is visible in this screenshot and what it means." : nil)
                guard let question else {
                    if index == 0 { throw Notice("I didn’t catch that. Tap the Max logo to try again.") }
                    break
                }
                if collectingMail && !IslandMailSession.shared.canReceiveField(scope: scope) {
                    throw Notice("This email draft expired. Please start a new draft.")
                }
                if Self.endsConversation(question) {
                    recentConversation = nil
                    pendingCall = nil
                    await activity.showIslandTurn(.ended, clearCard: true)
                    return
                }
                if screen == nil, !IslandMailSession.shared.collecting, !awaitingConfirmation {
                    if let text = Self.inlineThought(question) {
                        await activity.showIslandTurn(.thinking, clearCard: true)
                        try check()
                        try await reviewThought(id: UUID(), started: .now, text: text, audio: nil,
                                                scope: scope, activity: activity, check: check)
                        return
                    }
                    if Self.requestsThought(question) {
                        await activity.showIslandTurn(.thinking, clearCard: true)
                        try await captureThought(scope: scope, voice: voice, activity: activity, check: check)
                        return
                    }
                }

                let mail = screen == nil && !awaitingConfirmation
                    ? IslandMailSession.shared.respond(question, scope: scope) : nil
                let brain = screen == nil && mail == nil && !awaitingConfirmation
                    ? BrainHost.resolve(question, scope: scope) : nil
                if awaitingConfirmation && !activity.hasActiveConfirmation {
                    throw Notice("That request expired. Ask Max again.")
                }
                let showQuestion = mail == nil && brain == nil && screen == nil &&
                    !IslandMailSession.shared.hidesInput(question) && IslandFactCommand.parse(question) == nil
                await activity.showIslandTurn(.thinking, showQuestion ? question : "", clearCard: true)
                try check()
                answeredByModel = false
                let reply: String
                if let brain {
                    reply = try BrainHost.offer(brain, scope: scope)
                } else if let mail {
                    if let card = mail.0 { activity.showToolCard(card) }
                    reply = mail.1
                } else {
                    reply = try await answer(question, scope: scope, history: history, screen: screen)
                }
                try check()
                guard !reply.isEmpty else { throw ClaudeError.invalidResponse }
                lastReply = reply
                // The handoff contains only ordinary model turns. Local confirmations,
                // mail, calls, directions and saved-memory actions stay out of cloud history.
                if answeredByModel && screen == nil && !awaitingConfirmation && !IslandMailSession.shared.hidesInput(question) {
                    history.append(Message(role: "user", content: question))
                    history.append(Message(role: "assistant", content: reply))
                    history = Array(history.suffix(12))
                    recentConversation = (scope, history, Date().addingTimeInterval(300), StorageService.shared.memoryGeneration)
                }

                if recentConversation == nil { history.removeAll() }
                let settings = StorageService.shared.loadSettings()
                await activity.showIslandTurn(.thinking, reply)
                try check()
                if !settings.voiceEnabled {
                    if factProposal != nil { break }
                    if awaitingConfirmation && !LiveActivityService.showsVoiceText {
                        await activity.showIslandTurn(.ended, "Turn on spoken replies or voice text to review. Nothing changed.",
                                                      clearCard: true, isStatus: true)
                        return
                    }
                    if awaitingConfirmation || mail?.0?.draft?.complete == false { continue }
                    break
                }
                voice.speak(Self.spokenText(reply), preferredVoice: settings.preferredVoice, island: true)
                let clock = ContinuousClock()
                var lastUpdate: ContinuousClock.Instant?
                var peak: CGFloat = 0
                let playbackDeadline = clock.now + .seconds(150)
                var playbackTimedOut = false
                while voice.isSpeaking {
                    try check()
                    guard clock.now < playbackDeadline else {
                        voice.stopSpeaking()
                        playbackTimedOut = true
                        break
                    }
                    if !voice.isPreparingSpeech { replyBudget.finish() }
                    if let level = voice.measuredOutputLevel { peak = max(peak, level) }
                    if !voice.isPreparingSpeech,
                       lastUpdate.map({ $0.duration(to: clock.now) >= .milliseconds(1400) }) ?? true {
                        lastUpdate = clock.now
                        let level = voice.measuredOutputLevel == nil ? nil : Self.meter(peak)
                        await activity.showIslandTurn(.speaking, reply, level: level, waitForDelivery: false)
                        peak = 0
                    }
                    try await Task.sleep(for: .milliseconds(120))
                }
                try check()
                if playbackTimedOut {
                    voice.noteIslandPlaybackTimeout()
                    break
                }
                if lastUpdate == nil || voice.playbackNotice != nil {
                    if factProposal != nil { break }
                    if !awaitingConfirmation { break }
                    if !LiveActivityService.showsVoiceText { break }
                }
                if brain != nil || mail?.0?.draft?.complete == true { break }
                if settings.continuousConversation != true && !awaitingConfirmation && mail?.0?.draft?.complete != false { break }
            }
            try check()
            if awaitingConfirmation || IslandMailSession.shared.collecting {
                // Do not leave a prompt asking for a spoken confirmation after the mic closes.
                let status = awaitingConfirmation ? "Nothing changed. Ask Max again to review." : "Draft incomplete. Nothing sent."
                await activity.showIslandTurn(.ended, status, clearCard: true, isStatus: true)
                return
            }
            let muted = !StorageService.shared.loadSettings().voiceEnabled
            let failed = !muted && voice.playbackNotice != nil
            let readBack = !lastReply.isEmpty && (muted || failed || lastReply.unicodeScalars.count > 160)
            if readBack {
                let id = UUID()
                privateReply = (id, scope, lastReply, Date().addingTimeInterval(300), StorageService.shared.memoryGeneration)
                if (failed || muted) && !LiveActivityService.showsVoiceText {
                    let status = muted ? "Voice is off. Tap Read for the reply." : "Voice unavailable. Tap Read for the reply."
                    await activity.showIslandTurn(.ended, status, isStatus: true, replyID: id)
                } else {
                    await activity.showIslandTurn(.ended, lastReply, replyID: id)
                }
            } else {
                await activity.showIslandTurn(.ended, lastReply)
            }
        } catch {
            releaseAudio()
            if AuthService.shared.currentUser?.id == scope, activity.activeIslandID == islandID,
               !voice.isRecording, !voice.isSpeaking {
                let cancelled = error is CancellationError
                let phase: MaxActivityAttributes.ContentState.Phase = cancelled && !wasInterrupted ? .ended : .interrupted
                // Never forward a raw server error, URL, calendar title, or tool input
                // through the status exception to Lock Screen transcript privacy.
                let offline = (error as? URLError)?.code == .notConnectedToInternet
                let text: String
                if wasInterrupted { text = "Audio was interrupted. Tap Max to try again." }
                else if cancelled { text = "" }
                else if offline { text = "Offline. Check your connection." }
                else if error is ForegroundNeeded { text = "Open Max to use voice." }
                else if let notice = error as? Notice { text = notice.text }
                else { text = "Couldn’t finish. Open Max to try again." }
                if offline {
                    activity.showToolCard(.init(kind: .offline, line1: "No internet connection",
                                                line2: "Try again when connected", iconName: "wifi.slash"))
                }
                await activity.showIslandTurn(phase, text, clearCard: !offline, isStatus: true)
            }
            if !(error is CancellationError) { throw error }
        }
    }

    // The speech endpoint accepts at most 1,000 UTF-16 units. Avoid a
    // silent paid turn on a long answer. Keep the full text for continuation.
    static func spokenText(_ reply: String) -> String {
        guard reply.utf16.count > 1000 else { return reply }
        var prefix = ""
        for character in reply {
            let part = String(character)
            if prefix.utf16.count + part.utf16.count > 910 { break }
            prefix.append(character)
        }
        if let boundary = prefix.lastIndex(where: { ".!?".contains($0) }) {
            prefix = String(prefix[...boundary])
        } else if let space = prefix.lastIndex(of: " ") {
            prefix = String(prefix[..<space]) + "…"
        }
        return prefix + " Open Max for the rest of the reply."
    }

    static func inlineThought(_ input: String) -> String? {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let prefix = text.range(of: #"^(?:(?:hey\s+)?max[,\s]+)?(?:please\s+)?save (?:this|a) thought(?:\s*[:,]\s*|\s+that\s+)"#,
                                      options: [.regularExpression, .caseInsensitive]) else { return nil }
        let value = text[prefix.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty || value.count > 8_000 ? nil : value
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
        replyBudget.finish()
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
        var lastMeter = Date()
        while thoughtAction == nil {
            try check()
            guard voice.isRecording else { throw Notice("The thought recording was interrupted.") }
            try await Task.sleep(for: .milliseconds(100))
            try check()
            if thoughtAction == nil, Date().timeIntervalSince(lastMeter) >= 1.4 {
                lastMeter = Date()
                await activity.showIslandTurn(.listening, voice.transcript, level: Self.meter(voice.inputLevel),
                                              thought: recording, waitForDelivery: false)
            }
        }
        try check()
        try beginReply()
        await activity.showIslandTurn(.thinking, "Preparing thought for review", isStatus: true, waitForDelivery: false)
        guard let captured = await voice.finishThoughtRecording() else { throw Notice("Max couldn’t finish this recording.") }
        try check()
        let text = captured.transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        guard captured.audio != nil || !text.isEmpty else { throw Notice("Max didn’t capture audio or hear any words.") }

        try await reviewThought(id: id, started: started, text: text, audio: captured.audio,
                                scope: scope, activity: activity, check: check)
    }

    private func reviewThought(id: UUID, started: Date, text: String, audio: Data?, scope: String,
                               activity: LiveActivityService, check: () throws -> Void) async throws {
        // Reviewing a saved thought needs no audio session.
        VoiceService.shared.endIslandAudio()
        ownsAudio = false
        let storage = StorageService.shared
        guard storage.usesSavedMemory else { throw Notice("Turn on Saved Memory in Max to save a thought.") }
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
                                 createdAt: started, source: "Dynamic Island", audio: audio,
                                 transcript: text.isEmpty ? nil : text)
        try ThoughtStore.shared.save(thought, expectedScope: scope.lowercased())
        if UIApplication.shared.applicationState == .active { UINotificationFeedbackGenerator().notificationOccurred(.success) }
        activity.thoughtSaved(scope: scope)
        await activity.showIslandTurn(.ended)
    }

    private func listen(voice: VoiceService, activity: LiveActivityService, previousReply: String,
                        privateField: Bool, check: () throws -> Void) async throws -> String? {
        var endpoint = IslandQuestionEndpoint()
        let clock = ContinuousClock()
        let start = clock.now
        var lastUpdate = start
        var didPublishWords = false
        var peak: CGFloat = 0
        while true {
            try check()
            guard voice.isRecording else { throw Notice("Recording was interrupted. Tap Max to try again.") }
            let elapsed = start.duration(to: clock.now)
            let preview = voice.transcript
            peak = max(peak, voice.inputLevel)
            let firstWords = !didPublishWords && !preview.isEmpty && LiveActivityService.showsVoiceText
            if lastUpdate.duration(to: clock.now) >= .milliseconds(firstWords ? 300 : 1200) {
                lastUpdate = clock.now
                didPublishWords = didPublishWords || !preview.isEmpty
                let privateInput = privateField || IslandMailSession.shared.hidesInput(preview) || Self.inlineThought(preview) != nil ||
                    IslandFactCommand.parse(preview) != nil
                let visible = preview.isEmpty ? previousReply : (privateInput ? "" : preview)
                await activity.showIslandTurn(.listening, visible, level: Self.meter(peak), waitForDelivery: false)
                peak = 0
            }
            if endpoint.finished(text: preview, elapsed: elapsed, initialSilence: previousReply.isEmpty ? .seconds(9) : .seconds(6),
                                 inputLevel: voice.inputLevel) { break }
            try await Task.sleep(for: .milliseconds(120))
        }
        try beginReply()
        return await voice.finishIslandQuestion(requireFinal: awaitingConfirmation)
    }

    static func meter(_ level: CGFloat) -> UInt8 {
        guard level.isFinite else { return 0 }
        return UInt8((min(1, max(0, level)) * 10).rounded())
    }

}
