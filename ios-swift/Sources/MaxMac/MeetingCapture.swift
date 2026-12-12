import AVFoundation
import Combine
import CoreMedia
import ScreenCaptureKit
import Speech

@available(macOS 26.0, *)
@MainActor
final class MeetingCapture: NSObject, ObservableObject {
    enum Phase: Equatable { case idle, preparing, choosing, starting, recording, transcribing, review }

    @Published private(set) var phase: Phase = .idle
    @Published private(set) var startedAt: Date?
    @Published private(set) var transcript = ""
    @Published private(set) var message: String?

    private(set) var sessionID = UUID()
    private var pendingTracks: [MeetingAudioWriter.Track] = []
    private var captureNotice: String?
    private var stream: SCStream?
    private var writer: MeetingAudioWriter?
    private var directory: URL?
    private var locale: Locale?
    private var work: Task<Void, Never>?
    private var includeMicrophone = false
    private var observingPicker = false
    private let liveActivity = MacRecordingActivity()

    func chooseApp(includeMicrophone: Bool, language: Locale) {
        guard phase == .idle else { return }
        let id = UUID()
        sessionID = id
        message = nil
        phase = .preparing
        self.includeMicrophone = includeMicrophone
        work = Task {
            do {
                guard SpeechTranscriber.isAvailable,
                      let locale = await SpeechTranscriber.supportedLocale(equivalentTo: language) else {
                    throw MeetingError.unsupported
                }
                if includeMicrophone {
                    guard await AVCaptureDevice.requestAccess(for: .audio) else {
                        throw MeetingError.microphoneDenied
                    }
                }
                guard sessionID == id, !Task.isCancelled else { return }
                let transcriber = SpeechTranscriber(locale: locale, preset: .transcription)
                let installation = try await AssetInventory.assetInstallationRequest(supporting: [transcriber])
                if let installation {
                    try await installation.downloadAndInstall()
                }
                guard sessionID == id, !Task.isCancelled else { return }
                self.locale = locale
                let picker = SCContentSharingPicker.shared
                var config = SCContentSharingPickerConfiguration()
                config.allowedPickerModes = [.singleApplication]
                config.allowsChangingSelectedContent = false
                if let bundleID = Bundle.main.bundleIdentifier { config.excludedBundleIDs = [bundleID] }
                picker.defaultConfiguration = config
                picker.add(self)
                observingPicker = true
                picker.isActive = true
                phase = .choosing
                picker.present()
            } catch {
                guard sessionID == id else { return }
                fail(error)
            }
        }
    }

    private func start(_ filter: SCContentFilter) {
        guard phase == .choosing else { return }
        phase = .starting
        let id = sessionID
        work = Task {
            do {
                let folder = FileManager.default.temporaryDirectory.appendingPathComponent("MaxMeeting-\(id.uuidString)", isDirectory: true)
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
                directory = folder
                let writer = MeetingAudioWriter(directory: folder)
                self.writer = writer
                let config = SCStreamConfiguration()
                config.capturesAudio = true
                config.excludesCurrentProcessAudio = true
                config.sampleRate = 24000
                config.channelCount = 1
                config.captureMicrophone = includeMicrophone
                let stream = SCStream(filter: filter, configuration: config, delegate: self)
                self.stream = stream
                try stream.addStreamOutput(writer, type: .audio, sampleHandlerQueue: writer.queue)
                if includeMicrophone {
                    try stream.addStreamOutput(writer, type: .microphone, sampleHandlerQueue: writer.queue)
                }
                try await stream.startCapture()
                guard sessionID == id, !Task.isCancelled else {
                    try? await stream.stopCapture()
                    return
                }
                let started = Date.now
                startedAt = started
                phase = .recording
                liveActivity.start(.meeting, at: started) { [weak self] in self?.stop() }
            } catch {
                guard sessionID == id else { return }
                fail(error)
            }
        }
    }

    func stop(note: String? = nil) {
        guard phase == .recording, let activeStream = stream, let writer, let locale else { return }
        phase = .transcribing
        liveActivity.advance(to: .transcribing)
        let id = sessionID
        work = Task {
            try? await activeStream.stopCapture()
            guard sessionID == id, !Task.isCancelled else { return }
            stream = nil
            stopPicker()
            let result = writer.finish()
            self.writer = nil
            guard !result.tracks.isEmpty else {
                fail(MeetingError.noSpeech)
                return
            }
            let sources = Set(result.tracks.map(\.source))
            var notices = [note].compactMap { $0 }
            if result.missingSamples {
                notices.append("Some audio was unavailable. Max kept the parts it captured.")
            }
            if includeMicrophone && sources.count == 1 {
                let missing = sources.contains(.call) ? "The microphone" : "The selected app"
                notices.append("\(missing) didn’t deliver any audio.")
            }
            captureNotice = notices.isEmpty ? nil : notices.joined(separator: " ")
            pendingTracks = result.tracks
            await finishTranscript(locale: locale, id: id)
        }
    }

    func retryTranscript() {
        guard phase == .review, !pendingTracks.isEmpty, let locale else { return }
        phase = .transcribing
        liveActivity.advance(to: .transcribing)
        let id = sessionID
        work = Task { await finishTranscript(locale: locale, id: id) }
    }

    var canRetry: Bool { !pendingTracks.isEmpty }

    private func finishTranscript(locale: Locale, id: UUID) async {
        let tracks = pendingTracks
        do {
            let result = try await Self.transcribe(tracks, locale: locale)
            guard sessionID == id, !Task.isCancelled else { return }
            guard !result.text.isEmpty else { throw MeetingError.noSpeech }
            transcript = result.text
            if result.failed {
                message = [captureNotice, "Some audio couldn’t be transcribed. Retry to try the full recording again."]
                    .compactMap { $0 }.joined(separator: " ")
            } else {
                message = captureNotice
                pendingTracks.removeAll()
                removeAudio()
            }
            phase = .review
            liveActivity.advance(to: .review)
        } catch {
            guard sessionID == id, !Task.isCancelled else { return }
            message = [captureNotice, "Max kept this meeting’s audio. Retry transcription or discard it."]
                .compactMap { $0 }.joined(separator: " ")
            phase = .review
            liveActivity.advance(to: .review)
        }
    }

    func discard() {
        liveActivity.end()
        sessionID = UUID()
        pendingTracks.removeAll()
        captureNotice = nil
        work?.cancel()
        work = nil
        let oldStream = stream
        stream = nil
        stopPicker()
        writer?.discard()
        writer = nil
        removeAudio()
        if let oldStream { Task { try? await oldStream.stopCapture() } }
        startedAt = nil
        locale = nil
        transcript = ""
        message = nil
        phase = .idle
    }

    private func stopPicker() {
        guard observingPicker else { return }
        let picker = SCContentSharingPicker.shared
        picker.remove(self)
        picker.isActive = false
        observingPicker = false
    }

    private func removeAudio() {
        if let directory { try? FileManager.default.removeItem(at: directory) }
        directory = nil
    }

    private func fail(_ error: Error) {
        discard()
        message = (error as? MeetingError)?.errorDescription ??
            "Max couldn’t finish meeting capture. Check your audio permissions and try again."
    }

    private struct Passage: Sendable {
        var time: Double
        var source: MeetingAudioWriter.Source
        var text: String
    }

    private nonisolated static func transcribe(_ tracks: [MeetingAudioWriter.Track], locale: Locale) async throws -> (text: String, failed: Bool) {
        let start = tracks.map(\.start).min() ?? 0
        var passages: [Passage] = []
        var failed = false
        for track in tracks {
            try Task.checkCancellation()
            do {
                passages += try await transcribe(track, sessionStart: start, locale: locale)
            } catch {
                try Task.checkCancellation()
                failed = true
            }
        }
        let lines = passages.enumerated().sorted {
            $0.element.time == $1.element.time ? $0.offset < $1.offset : $0.element.time < $1.element.time
        }.map { item in
            let line = item.element
            let seconds = Int(line.time)
            let time = String(format: "%02d:%02d", seconds / 60, seconds % 60)
            return "[\(time)] \(line.source.label): \(line.text)"
        }
        return (lines.joined(separator: "\n\n"), failed)
    }

    private nonisolated static func transcribe(_ track: MeetingAudioWriter.Track, sessionStart: Double,
                                                locale: Locale) async throws -> [Passage] {
        let transcriber = SpeechTranscriber(locale: locale, preset: .transcription)
        let analyzer = SpeechAnalyzer(modules: [transcriber])
        let file = try AVAudioFile(forReading: track.url)
        let listener = Task {
            var result: [Passage] = []
            for try await part in transcriber.results where part.isFinal {
                let text = String(part.text.characters).trimmingCharacters(in: .whitespacesAndNewlines)
                let seconds = CMTimeGetSeconds(part.range.start)
                if !text.isEmpty && seconds.isFinite {
                    result.append(Passage(time: max(0, track.start - sessionStart + seconds), source: track.source, text: text))
                }
            }
            return result
        }
        do {
            return try await withTaskCancellationHandler {
                try await analyzer.start(inputAudioFile: file, finishAfterFile: true)
                return try await listener.value
            } onCancel: {
                listener.cancel()
                Task { await analyzer.cancelAndFinishNow() }
            }
        } catch {
            listener.cancel()
            await analyzer.cancelAndFinishNow()
            throw error
        }
    }

}

@available(macOS 26.0, *)
extension MeetingCapture: SCContentSharingPickerObserver, SCStreamDelegate {
    nonisolated func contentSharingPicker(_ picker: SCContentSharingPicker, didUpdateWith filter: SCContentFilter, for stream: SCStream?) {
        guard stream == nil else { return }
        Task { @MainActor [weak self] in self?.start(filter) }
    }

    nonisolated func contentSharingPicker(_ picker: SCContentSharingPicker, didCancelFor stream: SCStream?) {
        guard stream == nil else { return }
        Task { @MainActor [weak self] in
            guard let self, phase == .choosing else { return }
            discard()
        }
    }

    nonisolated func contentSharingPickerStartDidFailWithError(_ error: Error) {
        Task { @MainActor [weak self] in
            guard let self, phase == .choosing else { return }
            fail(error)
        }
    }

    nonisolated func stream(_ stream: SCStream, didStopWithError error: Error) {
        Task { @MainActor [weak self] in
            guard let self, self.stream === stream else { return }
            if phase == .recording { stop(note: "macOS ended capture early. Review the transcript for missing parts.") }
        }
    }
}

private enum MeetingError: LocalizedError {
    case unsupported, microphoneDenied, invalidAudio, noSpeech

    var errorDescription: String? {
        switch self {
        case .unsupported: "On-device transcription isn’t available for this Mac or language."
        case .microphoneDenied: "Allow microphone access in System Settings, or turn off Include my microphone."
        case .invalidAudio: "The audio source changed or couldn’t be read. Start a new capture with a stable audio device."
        case .noSpeech: "Max couldn’t detect speech. Check the selected app and its audio, then try again."
        }
    }
}

@available(macOS 26.0, *)
private final class MeetingAudioWriter: NSObject, SCStreamOutput, @unchecked Sendable {
    enum Source: String, Hashable, Sendable {
        case call, microphone
        var label: String { self == .call ? "Call audio" : "My microphone" }
    }

    struct Track: Sendable {
        let url: URL
        let start: Double
        let source: Source
    }

    struct Result {
        let tracks: [Track]
        let missingSamples: Bool
    }

    private struct Output {
        let track: Track
        let file: AVAudioFile
        let clockStart: Double
    }

    let queue = DispatchQueue(label: "app.max.meeting-audio")
    private let directory: URL
    private var outputs: [Source: Output] = [:]
    private var completed: [Track] = []
    private var sourceEnds: [Source: Double] = [:]
    private var retryAfter: [Source: TimeInterval] = [:]
    private var missingSamples = false
    private var closed = false

    init(directory: URL) { self.directory = directory }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        let source: Source
        switch type {
        case .audio: source = .call
        case .microphone: source = .microphone
        default: return // Screen frames are never requested or saved.
        }
        let count = CMSampleBufferGetNumSamples(sampleBuffer)
        guard !closed, count > 0 else { return }
        let now = ProcessInfo.processInfo.systemUptime
        guard (retryAfter[source] ?? 0) <= now else { return }
        do {
            let timestamp = CMTimeGetSeconds(CMSampleBufferGetPresentationTimeStamp(sampleBuffer))
            guard count <= Int(Int32.max), timestamp.isFinite,
                  CMSampleBufferDataIsReady(sampleBuffer),
                  let description = CMSampleBufferGetFormatDescription(sampleBuffer) else {
                throw MeetingError.invalidAudio
            }
            let format = AVAudioFormat(cmAudioFormatDescription: description)
            guard format.sampleRate.isFinite, format.sampleRate > 0, format.sampleRate <= 384_000,
                  let pcm = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(count)) else {
                throw MeetingError.invalidAudio
            }
            pcm.frameLength = AVAudioFrameCount(count)
            guard CMSampleBufferCopyPCMDataIntoAudioBufferList(sampleBuffer, at: 0, frameCount: Int32(count),
                                                             into: pcm.mutableAudioBufferList) == 0 else {
                throw MeetingError.invalidAudio
            }

            if let active = outputs[source] {
                let plan = MeetingAudioTimeline.plan(clockStart: active.clockStart, timestamp: timestamp,
                                                     sampleRate: format.sampleRate, writtenFrames: active.file.framePosition,
                                                     sameFormat: active.file.processingFormat == format)
                switch plan {
                case .append:
                    try active.file.write(from: pcm)
                    return
                case .pad(let frames):
                    try insertSilence(frames: frames, file: active.file, format: format)
                    try active.file.write(from: pcm)
                    return
                case .newSegment:
                    seal(source)
                }
            }
            let name = source.rawValue + "-" + UUID().uuidString + ".caf"
            let url = directory.appendingPathComponent(name)
            let file = try AVAudioFile(forWriting: url, settings: format.settings,
                                       commonFormat: format.commonFormat, interleaved: format.isInterleaved)
            let trackStart = max(timestamp, sourceEnds[source] ?? timestamp)
            let active = Output(track: Track(url: url, start: trackStart, source: source),
                                file: file, clockStart: timestamp)
            outputs[source] = active
            try file.write(from: pcm)
        } catch {
            missingSamples = true
            seal(source)
            // Keep prior audio for both sources and allow this source to recover.
            retryAfter[source] = now + 0.75
        }
    }

    private func seal(_ source: Source) {
        guard let output = outputs.removeValue(forKey: source) else { return }
        let frames = output.file.framePosition
        guard frames > 0 else { return }
        completed.append(output.track)
        sourceEnds[source] = output.track.start + Double(frames) / output.file.processingFormat.sampleRate
    }

    private func insertSilence(frames: Int64, file: AVAudioFile, format: AVAudioFormat) throws {
        var remaining = frames
        guard let silence = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 8192) else {
            throw MeetingError.invalidAudio
        }
        while remaining > 0 {
            silence.frameLength = AVAudioFrameCount(min(8192, remaining))
            for buffer in UnsafeMutableAudioBufferListPointer(silence.mutableAudioBufferList) {
                if let data = buffer.mData { memset(data, 0, Int(buffer.mDataByteSize)) }
            }
            try file.write(from: silence)
            remaining -= Int64(silence.frameLength)
        }
    }

    func finish() -> Result {
        queue.sync {
            closed = true
            for source in Array(outputs.keys) { seal(source) }
            let tracks = completed.sorted {
                $0.start == $1.start ? $0.source.rawValue < $1.source.rawValue : $0.start < $1.start
            }
            completed.removeAll()
            return Result(tracks: tracks, missingSamples: missingSamples)
        }
    }

    func discard() {
        queue.sync {
            closed = true
            outputs.removeAll()
            completed.removeAll()
        }
    }
}
