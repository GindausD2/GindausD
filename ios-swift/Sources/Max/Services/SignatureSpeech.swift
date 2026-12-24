import AVFoundation
import Foundation

enum SignatureSpeechError: Error {
    case response(Int, String?), invalidAudio
}

private final class VoiceRedirectPolicy: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

enum SignatureSpeech {
    static let provider = "max-qwen-v1"
    static let format = "s16le;rate=24000;channels=1"
    static var enabled: Bool {
        let value = Bundle.main.object(forInfoDictionaryKey: "MAX_QWEN_VOICE_PREVIEW") as? String
        return ["yes", "true", "1"].contains(value?.lowercased() ?? "")
    }

    // Read on the cooperative executor. Only complete PCM blocks enter the UI actor.
    static func receive(_ request: URLRequest, configuration: URLSessionConfiguration = .ephemeral,
                        play: @MainActor (Data) async throws -> Void) async throws {
        configuration.urlCache = nil
        configuration.timeoutIntervalForResource = 135
        let session = URLSession(configuration: configuration, delegate: VoiceRedirectPolicy(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let (bytes, response) = try await session.bytes(for: request)
        try await withTaskCancellationHandler {
            guard let http = response as? HTTPURLResponse else { throw SignatureSpeechError.invalidAudio }
            guard http.statusCode == 200 else {
                var errorData = Data()
                for try await byte in bytes {
                    guard errorData.count < 8192 else { break }
                    errorData.append(byte)
                }
                let json = (try? JSONSerialization.jsonObject(with: errorData)) as? [String: Any]
                throw SignatureSpeechError.response(http.statusCode, json?["code"] as? String)
            }
            guard http.mimeType == "audio/pcm", http.value(forHTTPHeaderField: "X-Max-Audio-Format") == format else {
                throw SignatureSpeechError.invalidAudio
            }
            var block = Data(), count = 0
            block.reserveCapacity(3840) // 80 ms of mono PCM
            for try await byte in bytes {
                count += 1
                guard count <= 4_320_000 else { throw SignatureSpeechError.invalidAudio }
                block.append(byte)
                if block.count == 3840 {
                    try Task.checkCancellation()
                    try await play(block)
                    block.removeAll(keepingCapacity: true)
                }
            }
            guard count > 0, count.isMultiple(of: 2) else { throw SignatureSpeechError.invalidAudio }
            if !block.isEmpty { try await play(block) }
        } onCancel: { bytes.task.cancel() }
    }
}

@MainActor
final class SignatureAudioPlayer {
    private let engine = AVAudioEngine()
    private let player = AVAudioPlayerNode()
    private let format = AVAudioFormat(standardFormatWithSampleRate: 24_000, channels: 1)!
    private var pending = 0
    private var active = true
    private var started = false
    private var metering = false
    private var monitoringInput = false
    private let onLevel: @MainActor (CGFloat) -> Void
    private let onInterruption: (@MainActor () -> Void)?
    private let reuseIslandSession: Bool

    init(onLevel: @escaping @MainActor (CGFloat) -> Void, onInterruption: (@MainActor () -> Void)? = nil,
         reuseIslandSession: Bool = false) {
        self.onLevel = onLevel
        self.onInterruption = onInterruption
        self.reuseIslandSession = reuseIslandSession
    }

    private nonisolated static func rms(_ buffer: AVAudioPCMBuffer) -> Float {
        guard let samples = buffer.floatChannelData?[0], buffer.frameLength > 0 else { return 0 }
        let count = Int(buffer.frameLength)
        var sum: Float = 0
        for i in 0..<count { sum += samples[i] * samples[i] }
        return sqrt(sum / Float(count))
    }

    private func start() throws {
        let session = AVAudioSession.sharedInstance()
        if !reuseIslandSession, onInterruption != nil, AVAudioApplication.shared.recordPermission == .granted {
            try session.setCategory(.playAndRecord, mode: .voiceChat, options: [.defaultToSpeaker, .allowBluetoothHFP])
            try session.setActive(true)
            let input = engine.inputNode
            if (try? input.setVoiceProcessingEnabled(true)) != nil, input.isVoiceProcessingEnabled,
               input.outputFormat(forBus: 0).sampleRate > 0 {
                // The input tap only measures echo-cancelled energy. Speech recognition
                // starts after playback stops, using Max's existing recording path.
                var voicedSeconds: Double = 0
                var triggered = false
                input.installTap(onBus: 0, bufferSize: 1024, format: nil) { [weak self] buffer, _ in
                    guard !triggered, buffer.format.sampleRate > 0 else { return }
                    let loud = Self.rms(buffer) > 0.032
                    voicedSeconds = loud ? voicedSeconds + Double(buffer.frameLength) / buffer.format.sampleRate : 0
                    if voicedSeconds >= 0.16 {
                        triggered = true
                        Task { @MainActor in
                            guard let self, self.active else { return }
                            self.onInterruption?()
                        }
                    }
                }
                monitoringInput = true
            }
        }
        if !monitoringInput && !reuseIslandSession {
            try session.setCategory(.playback, mode: .spokenAudio, options: [.duckOthers])
            try session.setActive(true)
        }
        engine.attach(player)
        engine.connect(player, to: engine.mainMixerNode, format: format)
        engine.mainMixerNode.installTap(onBus: 0, bufferSize: 1024, format: nil) { [weak self] buffer, _ in
            let rms = Self.rms(buffer)
            let level = VoiceService.normalizedLevel(decibels: 20 * log10(max(0.00001, rms)))
            Task { @MainActor in
                guard let self, self.active else { return }
                self.onLevel(level)
            }
        }
        metering = true
        try engine.start()
    }

    func enqueue(_ data: Data) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while pending >= 12 && active {
            guard engine.isRunning, ContinuousClock.now < deadline else { throw SignatureSpeechError.invalidAudio }
            try await Task.sleep(for: .milliseconds(15))
        }
        try Task.checkCancellation()
        guard active else { throw CancellationError() }
        guard !data.isEmpty, data.count.isMultiple(of: 2) else { throw SignatureSpeechError.invalidAudio }
        if !started {
            try start()
            started = true
        }
        guard engine.isRunning else { throw SignatureSpeechError.invalidAudio }
        let frames = AVAudioFrameCount(data.count / 2)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames),
              let output = buffer.floatChannelData?[0] else { throw SignatureSpeechError.invalidAudio }
        buffer.frameLength = frames
        data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            for i in 0..<Int(frames) {
                let value = UInt16(raw[2*i]) | (UInt16(raw[2*i+1]) << 8)
                output[i] = Float(Int16(bitPattern: value)) / 32768
            }
        }
        pending += 1
        player.scheduleBuffer(buffer, completionCallbackType: .dataPlayedBack) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.active else { return }
                self.pending -= 1
            }
        }
        if !player.isPlaying { player.play() }
    }

    func drain() async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while active && pending > 0 {
            guard ContinuousClock.now < deadline else { throw SignatureSpeechError.invalidAudio }
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    func stop() {
        guard active else { return }
        active = false
        if monitoringInput { engine.inputNode.removeTap(onBus: 0) }
        if metering { engine.mainMixerNode.removeTap(onBus: 0) }
        if player.engine != nil { player.stop() }
        engine.stop()
        pending = 0
    }
}
