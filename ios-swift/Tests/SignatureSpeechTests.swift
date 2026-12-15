import AVFoundation
import XCTest
@testable import Max

// Only the test bundle installs this transport. It replays recorded Qwen PCM
// in odd-sized fragments so network boundaries can't be mistaken for samples.
private final class VoiceFixtureProtocol: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { request.url?.host == "voice-fixture.invalid" }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        do {
            let url = try XCTUnwrap(request.url)
            let file = try XCTUnwrap(Bundle(for: SignatureSpeechTests.self).url(forResource: url.lastPathComponent, withExtension: "wav"))
            let wav = try Data(contentsOf: file)
            let marker = try XCTUnwrap(wav.range(of: Data("data".utf8)))
            let pcm = wav.dropFirst(marker.upperBound + 4)
            let response = try XCTUnwrap(HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1",
                headerFields: ["Content-Type": "audio/pcm", "X-Max-Audio-Format": SignatureSpeech.format]))
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            var offset = pcm.startIndex
            while offset < pcm.endIndex {
                let end = min(offset + 2017, pcm.endIndex)
                client?.urlProtocol(self, didLoad: Data(pcm[offset..<end]))
                offset = end
            }
            client?.urlProtocolDidFinishLoading(self)
        } catch { client?.urlProtocol(self, didFailWithError: error) }
    }
}

@MainActor
private func playRecording(_ name: String, on player: SignatureAudioPlayer) async throws {
    let url = try XCTUnwrap(URL(string: "https://voice-fixture.invalid/" + name))
    let config = URLSessionConfiguration.ephemeral
    config.protocolClasses = [VoiceFixtureProtocol.self]
    try await SignatureSpeech.receive(URLRequest(url: url), configuration: config) { pcm in
        try await player.enqueue(pcm)
    }
    try await player.drain()
}

@MainActor
final class SignatureSpeechTests: XCTestCase {
    func testUnavailableSignatureVoiceKeepsTheTextWithoutSwitchingSpeakers() {
        let storage = StorageService.shared
        let previous = storage.accountScope
        let scope = UUID().uuidString
        storage.setAccountScope(scope)
        defer {
            for key in UserDefaults.standard.dictionaryRepresentation().keys where key.hasPrefix("max.account." + scope + ".") {
                UserDefaults.standard.removeObject(forKey: key)
            }
            storage.setAccountScope(previous)
        }
        var settings = storage.loadSettings()
        settings.voiceProvider = SignatureSpeech.provider
        storage.saveSettings(settings)
        let service = VoiceService.shared
        service.speak("This reply is available to read.")
        defer { service.stopSpeaking() }
        XCTAssertFalse(service.isSpeaking)
        XCTAssertFalse(service.isPreparingSpeech)
        XCTAssertNotNil(service.playbackNotice)
    }

    func testTwoSpokenTurnsUseTheAudioGraphAndReportLevels() async throws {
        for utterance in ["welcome", "concern"] {
            var peak: CGFloat = 0
            let player = SignatureAudioPlayer(onLevel: { peak = max(peak, $0) })
            defer { player.stop() }
            try await playRecording(utterance, on: player)
            XCTAssertGreaterThan(peak, 0.1)
        }
    }

    func testInterruptedReplyCannotResumeOverTheNextReply() async throws {
        var reachedAudio = false
        let interrupted = SignatureAudioPlayer(onLevel: { if $0 > 0.1 { reachedAudio = true } })
        let first = Task { try await playRecording("welcome", on: interrupted) }
        let deadline = ContinuousClock.now + .seconds(5)
        while !reachedAudio && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertTrue(reachedAudio)
        first.cancel()
        interrupted.stop()
        do { try await first.value; XCTFail("The interrupted request completed normally") } catch {}
        do { try await interrupted.enqueue(Data([0, 0])); XCTFail("Stopped player accepted old audio") } catch {}
        var peak: CGFloat = 0
        let next = SignatureAudioPlayer(onLevel: { peak = max(peak, $0) })
        defer { next.stop() }
        try await playRecording("concern", on: next)
        XCTAssertGreaterThan(peak, 0.1)
    }

    func testContinuousConversationReturnsToListeningAndAcceptsAnInterruption() async throws {
        let storage = StorageService.shared
        let previous = storage.accountScope
        let scope = UUID().uuidString
        storage.setAccountScope(scope)
        defer {
            for key in UserDefaults.standard.dictionaryRepresentation().keys where key.hasPrefix("max.account." + scope + ".") {
                UserDefaults.standard.removeObject(forKey: key)
            }
            storage.setAccountScope(previous)
        }
        var settings = storage.loadSettings()
        settings.continuousConversation = true
        settings.voiceEnabled = true
        settings.voiceProvider = SignatureSpeech.provider
        storage.saveSettings(settings)
        XCTAssertTrue(storage.setCloudAIAllowed(true, scope: scope))
        let capture = TestVoiceCapture()
        let playback = RecordedReplies()
        let model = HomeViewModel(capture: capture, playback: playback, replies: playback)
        model.loadMessages()
        defer { model.endConversation() }

        func waitFor(line: UInt = #line, _ ready: () -> Bool) async throws {
            let limit = ContinuousClock.now + .seconds(12)
            while !ready(), ContinuousClock.now < limit { try await Task.sleep(for: .milliseconds(25)) }
            _ = try XCTUnwrap(ready() ? true : nil,
                "phase=\(model.conversationState) foreground=\(UIApplication.shared.applicationState == .active) audibleTurn=\(playback.audibleTurn) playback=\(playback.playbackNotice ?? "ok")",
                line: line)
        }

        model.activateVoice()
        try await waitFor { model.conversationState == .listening }
        capture.result = "Good morning."
        capture.onUtteranceEnd?()
        try await waitFor { playback.audibleTurn == 1 }
        try await waitFor { model.conversationState == .listening }
        capture.result = "Could we slow down?"
        capture.onUtteranceEnd?()
        try await waitFor { playback.audibleTurn == 2 }
        if SignatureSpeech.enabled {
            let interrupt = try XCTUnwrap(playback.interrupt)
            interrupt()
            try await waitFor { model.conversationState == .listening }
            XCTAssertFalse(playback.isSpeaking)
        } else {
            try await waitFor { model.conversationState == .listening }
        }
        XCTAssertEqual(model.messages.map(\.role), ["user", "assistant", "user", "assistant"])
        XCTAssertNil(playback.playbackNotice)
    }
}

// Synthetic chat and recognition keep this test independent of account credentials.
// Playback still goes through the streaming decoder, audio engine and real completion.
@MainActor
private final class RecordedReplies: ReplyStreaming, ReplyPlaying {
    var isSpeaking = false
    var playbackNotice: String?
    var interrupt: (@MainActor () -> Void)?
    private var turn = 0
    private(set) var audibleTurn = 0
    private var player: SignatureAudioPlayer?
    private var task: Task<Void, Never>?

    func streamMessage(messages: [Message], imageData: Data?,
                       onChunk: @escaping @MainActor @Sendable (StreamChunk) -> Void) -> Task<Void, Never> {
        Task {
            onChunk(.text(turn == 0 ? "Good morning. What would you like to work on first?" : "That sounds hard. We can slow down. I'm here with you."))
            onChunk(.done)
        }
    }

    func speak(_ text: String, preferredVoice: String, island: Bool,
               onSpokenInterruption: (@MainActor () -> Void)?) {
        stopSpeaking()
        turn += 1
        let current = turn
        interrupt = onSpokenInterruption
        let audio = SignatureAudioPlayer(onLevel: { [weak self] level in
            if level > 0.1 { self?.audibleTurn = current }
        })
        player = audio
        isSpeaking = true
        task = Task {
            do { try await playRecording(current == 1 ? "welcome" : "concern", on: audio) }
            catch { if !Task.isCancelled { playbackNotice = error.localizedDescription } }
            if !Task.isCancelled { stopSpeaking() }
        }
    }

    func stopSpeaking() {
        task?.cancel()
        task = nil
        player?.stop()
        player = nil
        isSpeaking = false
        interrupt = nil
    }
}
