import Foundation
import UIKit
import AVFoundation
import Combine
import Speech

@MainActor
protocol VoiceCapturing: AnyObject {
    var transcriptUpdates: AnyPublisher<String, Never> { get }
    var recordingUpdates: AnyPublisher<Bool, Never> { get }
    var currentTranscript: String { get }
    var transcriptionNotice: String? { get }
    var onUtteranceEnd: (() -> Void)? { get set }
    var onRecordingLimit: (() -> Void)? { get set }
    func startRecording() async throws
    func stopAndTranscribe() async -> String?
    func stopRecording()
}

extension VoiceCapturing {
    var transcriptionNotice: String? { nil }
    var onRecordingLimit: (() -> Void)? { get { nil } set {} }
}

struct RecentCloudSpeech {
    let scope: String
    let voice: String
    let text: String
    let data: Data

    func audio(scope: String, voice: String, text: String) -> Data? {
        guard self.scope == scope, self.voice == voice, self.text == text else { return nil }
        return data
    }
}

enum CloudSpeechFallback: Error, Equatable {
    case permission, limit, length, unavailable

    var notice: String {
        switch self {
        case .permission: "iPhone voice · Review AI privacy"
        case .limit: "iPhone voice · Max voice limit reached"
        case .length: "iPhone voice · Reply is too long for Max voice"
        case .unavailable: "iPhone voice · Max voice unavailable"
        }
    }

    static func from(status: Int, code: String?) -> Self {
        if status == 403 && (code == "openai_consent_required" || code == "ai_consent_required") {
            return .permission
        }
        if status == 429 && code == "voice_limit" { return .limit }
        return .unavailable
    }
}

@MainActor
protocol ReplyPlaying: AnyObject {
    var isSpeaking: Bool { get }
    var playbackNotice: String? { get }
    func speak(_ text: String, preferredVoice: String, island: Bool,
               onSpokenInterruption: (@MainActor () -> Void)?)
    func stopSpeaking()
}

@MainActor
final class VoiceService: NSObject, ObservableObject, VoiceCapturing, ReplyPlaying {
    static let shared = VoiceService()

    @Published private(set) var inputLevel: CGFloat = 0
    @Published private(set) var outputLevel: CGFloat = 0
    // Device synthesis provides word callbacks, not an amplitude measurement.
    var measuredOutputLevel: CGFloat? {
        guard isSpeaking, !isPreparingSpeech, currentUtterance == nil,
              audioPlayer != nil || signaturePlayer != nil else { return nil }
        return outputLevel
    }
    private var meterTask: Task<Void, Never>?

    nonisolated static func normalizedLevel(decibels: Float) -> CGFloat {
        guard decibels.isFinite else { return 0 }
        return CGFloat(min(1, max(0, (decibels + 55) / 55)))
    }

    @Published var isRecording: Bool = false
    @Published var isSpeaking: Bool = false
    @Published private(set) var isPreparingSpeech = false
    @Published private(set) var playbackNotice: String?

    @Published private(set) var transcript: String = ""
    @Published private(set) var transcriptionNotice: String?
    var transcriptUpdates: AnyPublisher<String, Never> { $transcript.eraseToAnyPublisher() }
    var recordingUpdates: AnyPublisher<Bool, Never> { $isRecording.eraseToAnyPublisher() }
    var currentTranscript: String { transcript }
    private let audioEngine = AVAudioEngine()
    private var recognitionRequest: SFSpeechAudioBufferRecognitionRequest?
    private var recognitionTask: SFSpeechRecognitionTask?
    private var inputTapInstalled = false
    // Only an explicit Island turn can retain this session between input and
    // output. The microphone tap and engine still stop at each utterance.
    private var hasIslandAudioSession = false
    private var silenceTask: Task<Void, Never>?
    private var lastSound: ContinuousClock.Instant?
    private var recognitionID = UUID()
    private var finalizingThought: UUID?
    private var recognitionFinish = SpeechRecognitionFinish()
    private var audioCapture: VerbatimAudioCapture?
    private var transcriptionTask: Task<String?, Never>?
    var onUtteranceEnd: (() -> Void)?
    var onRecordingLimit: (() -> Void)?
    var onThoughtInterruption: (() -> Void)?
    var ownsThoughtRecording: Bool { onThoughtInterruption != nil || finalizingThought != nil }
    private let speechSynthesizer = AVSpeechSynthesizer()
    private var currentUtterance: AVSpeechUtterance?
    private let speakingFeedback = UIImpactFeedbackGenerator(style: .soft)
    private var lastHapticAt: TimeInterval = 0
    private var cloudSpeechTask: Task<Void, Never>?
    private var playbackID = UUID()
    private var audioPlayer: AVAudioPlayer?
    private var signaturePlayer: SignatureAudioPlayer?
    private var recentCloudSpeech: RecentCloudSpeech?
    private var cloudHapticsTask: Task<Void, Never>?
    private var interruptionSubscriptions: Set<AnyCancellable> = []

    private override init() {
        super.init()
        speechSynthesizer.delegate = self
        // Don't move a private reply to the loudspeaker or reopen a different
        // microphone after the user removes a headset.
        NotificationCenter.default.publisher(for: AVAudioSession.routeChangeNotification)
            .receive(on: DispatchQueue.main).sink { [weak self] note in
                guard self?.hasIslandAudioSession == true,
                      let raw = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt,
                      raw == AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue else { return }
                IslandVoiceTurn.shared.interrupt()
            }.store(in: &interruptionSubscriptions)
        NotificationCenter.default.publisher(for: AVAudioSession.interruptionNotification)
            .merge(with: NotificationCenter.default.publisher(for: UIApplication.willResignActiveNotification))
            .receive(on: DispatchQueue.main).sink { [weak self] note in
                guard let self else { return }
                if note.name == AVAudioSession.interruptionNotification {
                    guard note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt == AVAudioSession.InterruptionType.began.rawValue else { return }
                    if IslandVoiceTurn.shared.isRunning {
                        IslandVoiceTurn.shared.interrupt()
                        return
                    }
                } else if IslandVoiceTurn.shared.isRunning {
                    return
                }
                // Permission prompts can make the app inactive before a recording exists.
                if let onThoughtInterruption = self.onThoughtInterruption, self.isRecording {
                    onThoughtInterruption()
                } else if self.finalizingThought == nil, self.recognitionRequest != nil || self.isRecording {
                    self.stopRecording()
                }
                if self.isSpeaking {
                    let signature = StorageService.shared.loadSettings().voiceProvider == SignatureSpeech.provider
                    self.stopSpeaking()
                    if signature { self.playbackNotice = "Playback was interrupted. Tap Max to speak again." }
                }
            }.store(in: &interruptionSubscriptions)
    }

    // MARK: - Native speech recognition

    func startRecording() async throws {
        try await startRecording(localOnly: false)
    }

    func startRecording(localOnly: Bool, island: Bool = false) async throws {
        if !island && hasIslandAudioSession { IslandVoiceTurn.shared.cancel() }
        stopSpeaking()
        stopRecording()
        transcriptionNotice = nil
        let permissionID = recognitionID
        let micAllowed: Bool
        if island { micAllowed = AVAudioApplication.shared.recordPermission == .granted }
        else { micAllowed = await AVAudioApplication.requestRecordPermission() }
        guard recognitionID == permissionID, !Task.isCancelled else { throw CancellationError() }
        guard micAllowed else { throw VoiceError.microphoneDenied }
        let speechStatus: SFSpeechRecognizerAuthorizationStatus
        if island { speechStatus = SFSpeechRecognizer.authorizationStatus() }
        else {
            speechStatus = await withCheckedContinuation { continuation in
                SFSpeechRecognizer.requestAuthorization { continuation.resume(returning: $0) }
            }
        }
        guard recognitionID == permissionID, !Task.isCancelled else { throw CancellationError() }
        let recognizer = speechStatus == .authorized ? SFSpeechRecognizer(locale: Locale.current) : nil
        if !localOnly {
            guard speechStatus == .authorized else { throw VoiceError.speechDenied }
            guard recognizer?.isAvailable == true else { throw VoiceError.unavailable }
        }
        guard island || UIApplication.shared.applicationState != .background else { throw VoiceError.unavailable }
        transcript = ""
        lastSound = nil
        recognitionFinish = SpeechRecognitionFinish()
        let session = AVAudioSession.sharedInstance()
        if !hasIslandAudioSession {
            if island {
                try session.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker, .allowBluetoothHFP])
            } else {
                try session.setCategory(.playAndRecord, mode: .measurement, options: [.defaultToSpeaker])
            }
            try session.setActive(true)
            hasIslandAudioSession = island
        }
        let thisRecognition = UUID(); recognitionID = thisRecognition
        let request: SFSpeechAudioBufferRecognitionRequest?
        if let recognizer, recognizer.isAvailable, !localOnly || recognizer.supportsOnDeviceRecognition {
            let speechRequest = SFSpeechAudioBufferRecognitionRequest()
            request = speechRequest
            speechRequest.shouldReportPartialResults = true
            speechRequest.taskHint = .dictation
            speechRequest.contextualStrings = StorageService.shared.loadVocabulary()
            speechRequest.requiresOnDeviceRecognition = recognizer.supportsOnDeviceRecognition
            recognitionRequest = speechRequest
            recognitionTask = recognizer.recognitionTask(with: speechRequest) { [weak self] result, error in
                Task { @MainActor in
                    guard self?.recognitionID == thisRecognition else { return }
                    if let result, let self {
                        let recognized = result.bestTranscription.formattedString
                        if !recognized.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            self.transcript = recognized
                        }
                        if result.isFinal {
                            self.recognitionFinish.complete(finalTranscript: error == nil ? recognized : nil)
                        }
                        self.silenceTask?.cancel()
                        if !island, self.isRecording, self.onUtteranceEnd != nil, !self.transcript.isEmpty {
                            self.silenceTask = Task { @MainActor [weak self] in
                                let start = ContinuousClock().now
                                do { try await Task.sleep(for: SpeechQuietWindow.early) } catch { return }
                                guard let self, self.recognitionID == thisRecognition, self.isRecording else { return }
                                while self.recognitionID == thisRecognition && self.isRecording {
                                    let now = ContinuousClock().now
                                    if SpeechQuietWindow.ready(stable: start.duration(to: now),
                                        sinceSound: self.lastSound?.duration(to: now), level: self.inputLevel) { break }
                                    do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
                                }
                                guard self.recognitionID == thisRecognition, self.isRecording, !Task.isCancelled else { return }
                                self.onUtteranceEnd?()
                            }
                        }
                    }
                    // A preview failure must not throw away captured audio. The final
                    // server transcription can still finish after the user selects Done.
                    if error != nil { self?.recognitionFinish.complete() }
                }
            }
        } else {
            request = nil
            transcriptionNotice = "Live text is unavailable for this recording. You can still save the audio."
        }
        let input = audioEngine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else { stopRecording(); throw VoiceError.unavailable }
        let capturedAudio = island && !localOnly ? nil : VerbatimAudioCapture(inputFormat: format)
        audioCapture = capturedAudio
        input.installTap(onBus: 0, bufferSize: 1024, format: format) { [weak self] buffer, _ in
            request?.append(buffer)
            if let samples = buffer.floatChannelData?[0], buffer.frameLength > 0 {
                let count = Int(buffer.frameLength)
                var energy: Float = 0
                for i in 0..<count { energy += samples[i] * samples[i] }
                let level = Self.normalizedLevel(decibels: 20 * log10(max(0.000001, sqrt(energy / Float(count)))))
                Task { @MainActor [weak self] in
                    guard let self, self.recognitionID == thisRecognition, self.isRecording else { return }
                    self.inputLevel = self.inputLevel * 0.55 + level * 0.45
                    if self.inputLevel >= SpeechQuietWindow.speech { self.lastSound = ContinuousClock().now }
                }
            }
            if capturedAudio?.append(buffer) == true {
                Task { @MainActor [weak self] in
                    guard let self, self.recognitionID == thisRecognition, self.isRecording else { return }
                    self.transcriptionNotice = "Two-minute recording limit reached. Review this draft and continue in another recording."
                    self.onRecordingLimit?()
                }
            }
        }
        inputTapInstalled = true
        do { audioEngine.prepare(); try audioEngine.start(); isRecording = true }
        catch { stopRecording(); throw error }
    }

    func finishIslandQuestion(requireFinal: Bool) async -> String? {
        guard isRecording, let request = recognitionRequest else { return nil }
        let id = recognitionID
        audioEngine.stop()
        if inputTapInstalled { audioEngine.inputNode.removeTap(onBus: 0); inputTapInstalled = false }
        request.endAudio()
        isRecording = false
        inputLevel = 0
        await recognitionFinish.wait(timeout: requireFinal ? .seconds(2) : .seconds(1))
        guard recognitionID == id, !Task.isCancelled else { return nil }
        let text = recognitionFinish.islandText(preview: transcript, requireFinal: requireFinal)
        stopRecording()
        return text
    }

    func stopAndTranscribe() async -> String? {
        guard recognitionRequest != nil else { return nil }
        let finishingID = recognitionID
        let scope = StorageService.shared.accountScope
        let vocabulary = StorageService.shared.loadVocabulary()
        silenceTask?.cancel(); silenceTask = nil
        audioEngine.stop()
        if inputTapInstalled { audioEngine.inputNode.removeTap(onBus: 0); inputTapInstalled = false }
        let audio = audioCapture?.finish()
        if !hasIslandAudioSession { try? AVAudioSession.sharedInstance().setActive(false) }
        recognitionRequest?.endAudio()
        isRecording = false
        inputLevel = 0
        await recognitionFinish.wait()
        guard recognitionID == finishingID, !Task.isCancelled, StorageService.shared.accountScope == scope else { return nil }
        let preview = transcript
        let limitNotice = transcriptionNotice
        var result = preview
        if let audio, !kMaxAPIBaseURL.isEmpty, AuthService.shared.currentUser != nil,
           StorageService.shared.allowsCloudAI(scope: scope) {
            let pending = Task { @MainActor [weak self] () -> String? in
                guard let self else { return nil }
                do {
                    let session = try await AuthService.shared.managedSession()
                    let transaction = await StoreKitService.shared.signedTransactionProof()
                    try Task.checkCancellation()
                    guard self.recognitionID == finishingID,
                          let consent = StorageService.shared.cloudAIConsentVersion(for: scope) else { return nil }
                    return try await VerbatimTranscriber.transcribe(audio, baseURL: kMaxAPIBaseURL, token: session.token, transaction: transaction, vocabulary: vocabulary, consentVersion: consent)
                } catch {
                    guard !Task.isCancelled, self.recognitionID == finishingID, StorageService.shared.accountScope == scope else { return nil }
                    if case VerbatimTranscriptionError.demoExpired = error {
                        AuthService.shared.markDemoExpired()
                    }
                    if case VerbatimTranscriptionError.subscriptionRequired = error {
                        Task { await StoreKitService.shared.refreshEntitlements() }
                    }
                    return nil
                }
            }
            transcriptionTask = pending
            let final = await withTaskCancellationHandler { await pending.value } onCancel: { pending.cancel() }
            guard recognitionID == finishingID, !Task.isCancelled, StorageService.shared.accountScope == scope else { return nil }
            let selection = Self.selectTranscript(server: final, preview: preview)
            result = selection.text ?? ""
            if selection.usedPreview {
                transcriptionNotice = "Max couldn’t finish transcribing. Review this iPhone draft before sending."
            }
        } else {
            transcriptionNotice = "Using iPhone transcription. Review this draft before sending."
        }
        if let limitNotice { transcriptionNotice = [limitNotice, transcriptionNotice].compactMap { $0 }.joined(separator: " ") }
        transcript = result
        stopRecording()
        return result.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : result
    }

    nonisolated static func selectTranscript(server: String?, preview: String) -> (text: String?, usedPreview: Bool) {
        if let final = server?.trimmingCharacters(in: .whitespacesAndNewlines), !final.isEmpty {
            return (final, false)
        }
        let draft = preview.trimmingCharacters(in: .whitespacesAndNewlines)
        return draft.isEmpty ? (nil, false) : (draft, true)
    }

    func finishThoughtRecording() async -> (audio: Data?, transcript: String)? {
        let finishingID = recognitionID
        finalizingThought = finishingID
        defer { if finalizingThought == finishingID { finalizingThought = nil } }
        let scope = StorageService.shared.accountScope
        silenceTask?.cancel(); silenceTask = nil
        onThoughtInterruption = nil
        audioEngine.stop()
        if inputTapInstalled { audioEngine.inputNode.removeTap(onBus: 0); inputTapInstalled = false }
        let audio = audioCapture?.finish(allowPartial: true)
        let partial = audioCapture?.hadConversionFailure == true
        recognitionRequest?.endAudio()
        isRecording = false
        inputLevel = 0
        if recognitionRequest != nil { await recognitionFinish.wait(timeout: .seconds(1)) }
        guard recognitionID == finishingID, StorageService.shared.accountScope == scope else { return nil }
        let savedTranscript = transcript
        stopRecording()
        if partial { transcriptionNotice = "Some audio couldn’t be read. Review the part Max recovered." }
        return (audio, savedTranscript)
    }

    func stopRecording() {
        finalizingThought = nil
        onThoughtInterruption = nil
        recognitionID = UUID()
        transcriptionTask?.cancel(); transcriptionTask = nil
        recognitionFinish.complete()
        audioCapture?.cancel(); audioCapture = nil
        silenceTask?.cancel(); silenceTask = nil
        audioEngine.stop()
        if inputTapInstalled { audioEngine.inputNode.removeTap(onBus: 0); inputTapInstalled = false }
        recognitionRequest?.endAudio()
        recognitionTask?.cancel()
        recognitionTask = nil
        recognitionRequest = nil
        isRecording = false
        inputLevel = 0
        if !hasIslandAudioSession { try? AVAudioSession.sharedInstance().setActive(false) }
    }

    func noteIslandPlaybackTimeout() {
        playbackNotice = "Voice timed out. You can still read the reply."
    }

    func endIslandAudio() {
        guard hasIslandAudioSession else { return }
        stopRecording()
        stopSpeaking()
        hasIslandAudioSession = false
        try? AVAudioSession.sharedInstance().setActive(false, options: [.notifyOthersOnDeactivation])
    }

    // MARK: - Speech Synthesis

    func speak(_ text: String, preferredVoice: String = "female", island: Bool = false,
               onSpokenInterruption: (@MainActor () -> Void)? = nil) {
        if !island && hasIslandAudioSession { IslandVoiceTurn.shared.cancel() }
        stopSpeaking()

        let clean = ReplyText.speech(text)
        guard !clean.isEmpty else { return }

        let settings = StorageService.shared.loadSettings()
        let scope = StorageService.shared.accountScope
        let signature = settings.voiceProvider == SignatureSpeech.provider
        if signature && !SignatureSpeech.enabled {
            playbackNotice = "Signature voice is unavailable in this build. Your reply is still here."
            return
        }
        if settings.voiceProvider == "device" {
            speakOnDevice(clean, preferredVoice: preferredVoice)
            return
        }
        let fallback: CloudSpeechFallback?
        if clean.utf16.count > 1000 {
            fallback = .length
        } else if kMaxAPIBaseURL.isEmpty || AuthService.shared.currentUser?.id != scope || AuthService.shared.isDemoExpired {
            fallback = .unavailable
        } else if !StorageService.shared.allowsCloudAI(scope: scope) {
            fallback = .permission
        } else {
            fallback = nil
        }
        if let fallback {
            if !signature && !StoreKitService.shared.isSubscribed {
                playbackNotice = fallback.notice
                speakOnDevice(clean, preferredVoice: preferredVoice)
            } else {
                playbackNotice = "Max voice is unavailable for this reply. The text is still here."
            }
            return
        }

        let selected = signature ? SignatureSpeech.provider : (settings.openAIVoice == "cedar" ? "cedar" : "marin")
        if !signature, let audio = recentCloudSpeech?.audio(scope: scope, voice: selected, text: clean) {
            do {
                try playCloudAudio(audio, attempt: playbackID)
                return
            } catch {
                recentCloudSpeech = nil
            }
        }

        let attempt = playbackID
        isSpeaking = true; isPreparingSpeech = true; playbackNotice = nil
        cloudSpeechTask = Task { @MainActor [weak self] in
            guard let self else { return }
            let paidVoice = StoreKitService.shared.isSubscribed
            defer {
                if self.playbackID == attempt && self.isPreparingSpeech && self.currentUtterance == nil {
                    let notice = self.playbackNotice
                    self.stopSpeaking()
                    self.playbackNotice = notice
                }
            }
            do {
                let session = try await AuthService.shared.managedSession()
                guard StorageService.shared.accountScope == scope, session.userID == scope else { throw CancellationError() }
                guard let base = URL(string: kMaxAPIBaseURL), base.scheme == "https", base.host != nil else { throw URLError(.badURL) }
                var request = URLRequest(url: base.appendingPathComponent("v1/speech"))
                request.httpMethod = "POST"; request.timeoutInterval = 45
                request.setValue("Bearer \(session.token)", forHTTPHeaderField: "Authorization")
                request.setValue("application/json", forHTTPHeaderField: "Content-Type")
                if let proof = await StoreKitService.shared.signedTransactionProof() {
                    request.setValue(proof, forHTTPHeaderField: "X-Max-Transaction")
                }
                request.httpBody = try JSONEncoder().encode(["text": clean, "voice": selected])
                try Task.checkCancellation()
                guard let consent = StorageService.shared.cloudAIConsentVersion(for: scope) else {
                    throw CancellationError()
                }
                request.setValue(consent, forHTTPHeaderField: AIProcessingConsent.header)
                if signature {
                    let player = SignatureAudioPlayer(onLevel: { [weak self] level in
                        guard let self, self.playbackID == attempt else { return }
                        self.outputLevel = self.outputLevel * 0.35 + level * 0.65
                    }, onInterruption: onSpokenInterruption, reuseIslandSession: self.hasIslandAudioSession)
                    self.signaturePlayer = player
                    request.timeoutInterval = 120
                    try await SignatureSpeech.receive(request) { data in
                        guard self.playbackID == attempt, StorageService.shared.accountScope == scope,
                              StorageService.shared.allowsCloudAI(scope: scope),
                              UIApplication.shared.applicationState == .active || island else { throw CancellationError() }
                        try await player.enqueue(data)
                        self.isPreparingSpeech = false
                    }
                    try await player.drain()
                    if self.playbackID == attempt { self.stopSpeaking() }
                    return
                }
                let (data, response) = try await URLSession.shared.data(for: request)
                try Task.checkCancellation()
                guard self.playbackID == attempt, StorageService.shared.accountScope == scope,
                      StorageService.shared.allowsCloudAI(scope: scope),
                      (UIApplication.shared.applicationState == .active || island) else { return }
                guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
                let errorBody: [String: Any]? = http.statusCode == 200 || data.count > 8192
                    ? nil : (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
                let code = errorBody?["code"] as? String
                if http.statusCode == 402 {
                    if code == "demo_expired" {
                        AuthService.shared.markDemoExpired()
                        return
                    }
                    if code == "subscription_required" {
                        self.stopSpeaking()
                        self.playbackNotice = "Max voice couldn’t verify your subscription. Your reply is still here."
                        await StoreKitService.shared.refreshEntitlements()
                        return
                    }
                }
                guard http.statusCode == 200, http.mimeType == "audio/wav", (45...4_320_044).contains(data.count) else {
                    throw CloudSpeechFallback.from(status: http.statusCode, code: code)
                }
                try self.playCloudAudio(data, attempt: attempt)
                self.recentCloudSpeech = RecentCloudSpeech(scope: scope, voice: selected, text: clean, data: data)
            } catch {
                if signature {
                    guard self.playbackID == attempt else { return }
                    self.stopSpeaking()
                    guard !(error is CancellationError), StorageService.shared.accountScope == scope else { return }
                    self.playbackNotice = "Signature voice couldn’t play. You can still read your reply."
                    if case SignatureSpeechError.response(402, let code) = error {
                        if code == "demo_expired" { AuthService.shared.markDemoExpired() }
                        if code == "subscription_required" { await StoreKitService.shared.refreshEntitlements() }
                    }
                    return
                }
                guard !Task.isCancelled, self.playbackID == attempt,
                      StorageService.shared.accountScope == scope,
                      (UIApplication.shared.applicationState == .active || island) else { return }
                if paidVoice || StoreKitService.shared.isSubscribed {
                    self.playbackNotice = "Max voice couldn’t play this reply. You can still read it."
                } else {
                    self.playbackNotice = ((error as? CloudSpeechFallback) ?? .unavailable).notice
                    self.speakOnDevice(clean, preferredVoice: preferredVoice)
                }
            }
        }
    }

    private func playCloudAudio(_ data: Data, attempt: UUID) throws {
        if !hasIslandAudioSession {
            let audioSession = AVAudioSession.sharedInstance()
            try audioSession.setCategory(.playback, mode: .spokenAudio, options: [.duckOthers])
            try audioSession.setActive(true)
        }
        let player = try AVAudioPlayer(data: data)
        player.delegate = self
        player.isMeteringEnabled = true
        player.prepareToPlay()
        guard player.play() else { throw URLError(.cannotDecodeContentData) }
        audioPlayer = player
        isSpeaking = true
        isPreparingSpeech = false
        meterTask?.cancel()
        meterTask = Task { @MainActor [weak self, weak player] in
            while !Task.isCancelled, let self, let player, player.isPlaying, self.playbackID == attempt {
                player.updateMeters()
                let level = Self.normalizedLevel(decibels: player.averagePower(forChannel: 0))
                self.outputLevel = self.outputLevel * 0.45 + level * 0.55
                do { try await Task.sleep(for: .milliseconds(33)) } catch { return }
            }
        }
        cloudHapticsTask = Task { @MainActor [weak self, weak player] in
            while !Task.isCancelled, let self, player?.isPlaying == true, self.playbackID == attempt {
                if UIApplication.shared.applicationState == .active,
                   StorageService.shared.loadSettings().speakingHapticsEnabled ?? true {
                    self.speakingFeedback.impactOccurred(intensity: 0.35)
                }
                do { try await Task.sleep(for: .milliseconds(700)) } catch { return }
            }
        }
    }

    func clearRecentCloudSpeech() {
        recentCloudSpeech = nil
    }

    func readTextOnDevice(_ text: String, preferredVoice: String) {
        if hasIslandAudioSession { IslandVoiceTurn.shared.cancel() }
        stopSpeaking()
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        playbackNotice = "Using iPhone voice"
        speakOnDevice(text, preferredVoice: preferredVoice)
    }

    private func speakOnDevice(_ clean: String, preferredVoice: String) {
        if !hasIslandAudioSession {
            let session = AVAudioSession.sharedInstance()
            try? session.setCategory(.playback, mode: .spokenAudio, options: [.duckOthers])
            try? session.setActive(true)
        }

        let utterance = AVSpeechUtterance(string: clean)

        let gender: AVSpeechSynthesisVoiceGender = preferredVoice == "male" ? .male : .female
        let voice = AVSpeechSynthesisVoice.speechVoices()
            .filter { $0.language.hasPrefix("en") && $0.gender == gender }
            .sorted {
                let rank: (AVSpeechSynthesisVoice) -> Int = {
                    switch $0.quality {
                    case .premium:  return 2
                    case .enhanced: return 1
                    default:        return 0
                    }
                }
                return rank($0) > rank($1)
            }
            .first ?? AVSpeechSynthesisVoice(language: "en-US")

        utterance.voice = voice
        utterance.rate = AVSpeechUtteranceDefaultSpeechRate
        utterance.pitchMultiplier = 1.0
        utterance.volume = 1.0

        currentUtterance = utterance
        lastHapticAt = 0
        speakingFeedback.prepare()
        isPreparingSpeech = true
        isSpeaking = true
        speechSynthesizer.speak(utterance)
    }

    func stopSpeaking() {
        playbackID = UUID()
        meterTask?.cancel(); meterTask = nil
        outputLevel = 0
        cloudSpeechTask?.cancel(); cloudSpeechTask = nil
        cloudHapticsTask?.cancel(); cloudHapticsTask = nil
        signaturePlayer?.stop(); signaturePlayer = nil
        audioPlayer?.stop(); audioPlayer = nil
        isPreparingSpeech = false; playbackNotice = nil
        currentUtterance = nil
        if speechSynthesizer.isSpeaking {
            speechSynthesizer.stopSpeaking(at: .immediate)
        }
        isSpeaking = false
        if !isRecording && !hasIslandAudioSession {
            try? AVAudioSession.sharedInstance().setActive(false, options: [.notifyOthersOnDeactivation])
        }
    }
}

extension VoiceService: AVAudioPlayerDelegate {
    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        Task { @MainActor in
            guard self.audioPlayer === player else { return }
            self.stopSpeaking()
            if !flag { self.playbackNotice = "Playback stopped. You can still read the reply." }
        }
    }
    nonisolated func audioPlayerDecodeErrorDidOccur(_ player: AVAudioPlayer, error: Error?) {
        Task { @MainActor in
            guard self.audioPlayer === player else { return }
            self.clearRecentCloudSpeech()
            self.stopSpeaking()
            self.playbackNotice = "Voice couldn’t play. You can still read the reply."
        }
    }
}

// MARK: - AVSpeechSynthesizerDelegate

extension VoiceService: AVSpeechSynthesizerDelegate {
    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didStart utterance: AVSpeechUtterance) {
        Task { @MainActor in
            guard self.currentUtterance === utterance else { return }
            self.isPreparingSpeech = false
        }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, willSpeakRangeOfSpeechString characterRange: NSRange, utterance: AVSpeechUtterance) {
        Task { @MainActor in
            guard self.currentUtterance === utterance, self.isSpeaking else { return }
            guard UIApplication.shared.applicationState == .active,
                  StorageService.shared.loadSettings().speakingHapticsEnabled ?? true else { return }
            let now = ProcessInfo.processInfo.systemUptime
            guard now - self.lastHapticAt >= 0.65 else { return }
            self.lastHapticAt = now
            self.speakingFeedback.impactOccurred(intensity: 0.35)
            self.speakingFeedback.prepare()
        }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        Task { @MainActor in
            guard self.currentUtterance === utterance else { return }
            self.stopSpeaking()
        }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        Task { @MainActor in
            guard self.currentUtterance === utterance else { return }
            self.stopSpeaking()
        }
    }
}

private enum VoiceError: LocalizedError {
    case microphoneDenied, speechDenied, unavailable
    var errorDescription: String? {
        switch self {
        case .microphoneDenied: return "Allow microphone access in iPhone Settings to talk to Max."
        case .speechDenied: return "Allow speech recognition in iPhone Settings to talk to Max."
        case .unavailable: return "Speech recognition is unavailable right now. Please type your message."
        }
    }
}
