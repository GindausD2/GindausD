import AVFoundation
import Combine
import Foundation

@MainActor
final class ThoughtCapture: ObservableObject {
    @Published private(set) var recording = false
    @Published private(set) var starting = false
    @Published private(set) var finishing = false
    @Published var error: String?
    @Published private(set) var transcript = ""
    #if os(iOS)
    private var previewSubscription: AnyCancellable?
    private var ownsSession = false
    #endif
    private var recorder: AVAudioRecorder?
    private var player: AVAudioPlayer?
    private var recordingFile: URL?
    private var limit: Task<Void, Never>?

    func start(onLimit: @escaping @MainActor () -> Void) async {
        guard recorder == nil, !starting, !recording, !finishing else { return }
        starting = true
        defer { starting = false }
        error = nil
        transcript = ""
        #if os(iOS)
        let voice = VoiceService.shared
        voice.onUtteranceEnd = nil
        voice.onRecordingLimit = onLimit
        do {
            try await voice.startRecording(localOnly: true)
            voice.onThoughtInterruption = onLimit
            ownsSession = true
            previewSubscription = voice.transcriptUpdates.sink { [weak self] in self?.transcript = $0 }
            error = voice.transcriptionNotice
            recording = true
            limit = Task {
                do { try await Task.sleep(for: .seconds(60)) }
                catch { return }
                onLimit()
            }
        } catch is CancellationError {
            return
        } catch {
            self.error = error.localizedDescription
        }
        #else
        guard await AVAudioApplication.requestRecordPermission(), !Task.isCancelled else {
            error = "Allow microphone access to record a thought."
            return
        }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".m4a")
        do {
            let settings: [String: Any] = [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 16000,
                                              AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 24000]
            let recorder = try AVAudioRecorder(url: url, settings: settings)
            guard recorder.record(forDuration: 60) else { throw CocoaError(.fileWriteUnknown) }
            self.recorder = recorder
            recordingFile = url
            recording = true
            limit = Task {
                do { try await Task.sleep(for: .seconds(60)) }
                catch { return }
                onLimit()
            }
        } catch {
            try? FileManager.default.removeItem(at: url)
            self.error = "Max couldn’t start recording."
        }
        #endif
    }

    func finish() async -> Data? {
        guard recording, !finishing else { return nil }
        finishing = true
        defer { finishing = false; recording = false }
        limit?.cancel()
        limit = nil
        #if os(iOS)
        guard ownsSession else { return nil }
        let voice = VoiceService.shared
        let finalized = await voice.finishThoughtRecording()
        guard ownsSession else { return nil }
        ownsSession = false
        previewSubscription = nil
        guard let finalized else {
            error = "The recording was interrupted. Try again."
            return nil
        }
        transcript = finalized.transcript
        guard let wave = finalized.audio else {
            error = "No audio could be recovered. You can still save the transcript."
            return nil
        }
        // Keep WAV as a playable fallback if compression fails.
        return await Task.detached(priority: .userInitiated) { Self.compressedAudio(wave) }.value
        #else
        recorder?.stop()
        recorder = nil
        recording = false
        guard let url = recordingFile else { return nil }
        recordingFile = nil
        defer { try? FileManager.default.removeItem(at: url) }
        guard let data = try? Data(contentsOf: url), !data.isEmpty else {
            self.error = "Max couldn’t read the recording."
            return nil
        }
        return data
        #endif
    }

    func discard() {
        limit?.cancel(); limit = nil
        #if os(iOS)
        if ownsSession { VoiceService.shared.stopRecording() }
        ownsSession = false
        previewSubscription = nil
        #else
        recorder?.stop(); recorder = nil
        if let recordingFile { try? FileManager.default.removeItem(at: recordingFile) }
        recordingFile = nil
        #endif
        recording = false
    }

    #if os(iOS)
    nonisolated private static func compressedAudio(_ wave: Data) -> Data {
        let temporary = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let source = temporary.appendingPathExtension("wav")
        let destination = temporary.appendingPathExtension("m4a")
        defer {
            try? FileManager.default.removeItem(at: source)
            try? FileManager.default.removeItem(at: destination)
        }
        do {
            try wave.write(to: source, options: .completeFileProtection)
            let input = try AVAudioFile(forReading: source)
            let settings: [String: Any] = [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 16000,
                                          AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 24000]
            do {
                let output = try AVAudioFile(forWriting: destination, settings: settings)
                guard let buffer = AVAudioPCMBuffer(pcmFormat: input.processingFormat, frameCapacity: 4096) else { return wave }
                while input.framePosition < input.length {
                    try input.read(into: buffer)
                    guard buffer.frameLength > 0 else { break }
                    try output.write(from: buffer)
                }
            }
            return try Data(contentsOf: destination)
        } catch { return wave }
    }
    #endif

    func play(_ audio: Data) {
        do {
            player = try AVAudioPlayer(data: audio)
            if player?.play() != true { throw CocoaError(.fileReadUnknown) }
        } catch { self.error = "Max couldn’t play this recording." }
    }

    func stopPlayback() {
        player?.stop()
        player = nil
    }
}
