import AVFoundation
import Speech
import SwiftUI

@MainActor
final class MacWindowVoice: ObservableObject {
    @Published private(set) var isListening = false
    @Published private(set) var error: String?

    private let synthesizer = AVSpeechSynthesizer()
    private var engine: AVAudioEngine?
    private var recognition: SFSpeechRecognitionTask?
    private var deadline: Task<Void, Never>?
    private var silence: Task<Void, Never>?
    private var session = UUID()

    func listen(update: @escaping @MainActor (String) -> Void, submit: @escaping @MainActor () -> Void) async {
        stop()
        error = nil
        let id = session
        guard await AVCaptureDevice.requestAccess(for: .audio), session == id else {
            if session == id { error = "Allow microphone access in System Settings." }
            return
        }
        let permission = await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { continuation.resume(returning: $0) }
        }
        guard session == id else { return }
        guard permission == .authorized else {
            error = "Allow Speech Recognition in System Settings."
            return
        }
        guard let recognizer = SFSpeechRecognizer(), recognizer.isAvailable, recognizer.supportsOnDeviceRecognition else {
            error = "On-device recognition is unavailable for your language. You can type the command."
            return
        }

        let audio = AVAudioEngine()
        let input = audio.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else {
            error = "No usable microphone was found."
            return
        }

        let request = SFSpeechAudioBufferRecognitionRequest()
        request.requiresOnDeviceRecognition = true
        request.shouldReportPartialResults = true
        input.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in request.append(buffer) }
        engine = audio
        do {
            try audio.start()
        } catch {
            stop()
            self.error = "Max couldn’t start the microphone."
            return
        }

        isListening = true
        recognition = recognizer.recognitionTask(with: request) { [weak self] result, failure in
            let transcript = result?.bestTranscription.formattedString
            let isFinal = result?.isFinal == true
            let finished = isFinal || failure != nil
            Task { @MainActor in
                guard let self, self.session == id else { return }
                if let transcript, !transcript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    update(transcript)
                    self.silence?.cancel()
                    if isFinal {
                        self.stop()
                        submit()
                    } else if !finished {
                        self.silence = Task { [weak self] in
                            do { try await Task.sleep(for: .milliseconds(1800)) } catch { return }
                            guard let self, self.session == id else { return }
                            self.stop()
                            submit()
                        }
                    }
                }
                if finished, self.session == id { self.stop() }
            }
        }
        deadline = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(20)) } catch { return }
            guard let self, self.session == id else { return }
            self.stop()
        }
    }

    func speak(_ text: String) {
        stop()
        synthesizer.speak(AVSpeechUtterance(string: String(text.prefix(600))))
    }

    func stop() {
        session = UUID()
        deadline?.cancel()
        deadline = nil
        silence?.cancel()
        silence = nil
        if let engine {
            engine.stop()
            engine.inputNode.removeTap(onBus: 0)
        }
        engine = nil
        recognition?.cancel()
        recognition = nil
        synthesizer.stopSpeaking(at: .immediate)
        isListening = false
    }
}
