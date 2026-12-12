import AppKit
import SwiftUI

@available(macOS 26.0, *)
struct MeetingCaptureView: View {
    @Environment(\.dismiss) private var dismiss
    @StateObject private var capture = MeetingCapture()
    @ObservedObject var store: ThoughtStore
    let scope: String

    @State private var title = ""
    @State private var includeMicrophone = false
    @State private var agreed = false
    @State private var language = "automatic"
    @State private var text = ""
    @State private var saveError: String?
    @State private var confirmDiscard = false
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Label("Meeting transcript", systemImage: "waveform")
                .font(.title2.weight(.semibold))
                .accessibilityAddTraits(.isHeader)
            if let message = capture.message {
                Text(message).font(.callout).foregroundStyle(.secondary)
            }
            switch capture.phase {
            case .idle: setup
            case .preparing:
                ProgressView("Preparing on-device transcription…").frame(maxWidth: .infinity, maxHeight: .infinity)
            case .choosing:
                ProgressView("Choose your call app in the macOS picker.").frame(maxWidth: .infinity, maxHeight: .infinity)
            case .starting:
                ProgressView("Starting audio capture…").frame(maxWidth: .infinity, maxHeight: .infinity)
            case .recording: recording
            case .transcribing:
                ProgressView("Transcribing on this Mac…").frame(maxWidth: .infinity, maxHeight: .infinity)
            case .review: review
            }
            if [.preparing, .choosing, .starting, .transcribing].contains(capture.phase) {
                Button("Cancel…") { confirmDiscard = true }
            }
        }
        .padding(26)
        .frame(minWidth: 520, minHeight: 380)
        .onChange(of: capture.transcript) { _, value in text = value }
        .onDisappear { capture.discard() }
        .interactiveDismissDisabled(capture.phase != .idle)
        .alert("Discard this meeting?", isPresented: $confirmDiscard) {
            Button("Keep working", role: .cancel) {}
            Button("Discard", role: .destructive) { capture.discard(); dismiss() }
        } message: {
            Text("Max will stop any active recording and remove its temporary audio.")
        }
    }

    private var setup: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Capture audio from a call app, then review the transcript before saving it in Thoughts.")
                .foregroundStyle(.secondary)
            TextField("Meeting title", text: $title).textFieldStyle(.roundedBorder)
            Picker("Transcription language", selection: $language) {
                Text("Mac language").tag("automatic")
                Text("English (US)").tag("en-US")
                Text("English (UK)").tag("en-GB")
                Text("French").tag("fr-FR")
                Text("Spanish").tag("es-ES")
            }
            Toggle("Include my microphone", isOn: $includeMicrophone)
            Text("Use a dedicated call app or close other audio tabs. Max captures audio from the selected app and does not save video. Select Stop when the meeting ends.")
                .font(.callout).foregroundStyle(.secondary)
            Toggle("Everyone on the call knows and agrees to recording", isOn: $agreed)
            Text("Max removes the temporary audio after transcription. Saved transcripts stay on this Mac.")
                .font(.caption).foregroundStyle(.secondary)
            Spacer(minLength: 0)
            HStack {
                Button("Close", role: .cancel) { dismiss() }
                Spacer()
                Button("Choose call app…") {
                    capture.chooseApp(includeMicrophone: includeMicrophone,
                                      language: language == "automatic" ? .current : Locale(identifier: language))
                }
                .buttonStyle(.borderedProminent)
                .disabled(!agreed)
            }
        }
    }

    private var recording: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label("Recording meeting", systemImage: "record.circle.fill")
                .font(.headline)
                .foregroundStyle(.red)
            if let startedAt = capture.startedAt {
                Text(startedAt, style: .timer)
                    .font(.system(.largeTitle, design: .monospaced))
                    .accessibilityLabel("Recording time")
            }
            Text(includeMicrophone ? "Capturing the selected app and your microphone." : "Capturing the selected app’s audio.")
                .foregroundStyle(.secondary)
            Text("You can switch back to your call while Max records.")
                .font(.callout).foregroundStyle(.secondary)
            Spacer(minLength: 0)
            HStack {
                Button("Discard…") { confirmDiscard = true }
                Spacer()
                Button("Stop & Transcribe") { capture.stop() }
                    .buttonStyle(.borderedProminent)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var review: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Review before saving. Source labels identify the audio channel, not individual speakers.")
                .font(.callout).foregroundStyle(.secondary)
            TextField("Meeting title", text: $title).textFieldStyle(.roundedBorder)
            TextEditor(text: $text)
                .font(.body)
                .accessibilityLabel("Edit meeting transcript")
                .frame(minHeight: 210)
                .padding(4)
                .overlay { RoundedRectangle(cornerRadius: 7).strokeBorder(.secondary.opacity(0.3)).allowsHitTesting(false) }
            if capture.canRetry { Button("Retry transcription") { capture.retryTranscript() } }
            if let saveError { Text(saveError).font(.callout).foregroundStyle(.secondary) }
            HStack {
                Button("Discard…") { confirmDiscard = true }
                Button(copied ? "Copied" : "Copy transcript") {
                    NSPasteboard.general.clearContents()
                    copied = NSPasteboard.general.setString(text, forType: .string)
                }
                .disabled(cleanedText.isEmpty)
                Spacer()
                Button("Save on this Mac") { save() }
                    .buttonStyle(.borderedProminent)
                    .disabled(cleanedText.isEmpty)
            }
        }
        .onChange(of: text) { _, _ in copied = false }
    }

    private var cleanedText: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func save() {
        guard !cleanedText.isEmpty, cleanedText.utf8.count <= 512 * 1024 else {
            saveError = "Shorten the transcript before saving. Max supports up to 512 KB of text."
            return
        }
        let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let thought = MaxThought(id: capture.sessionID, title: name.isEmpty ? "Meeting transcript" : String(name.prefix(160)),
                                 createdAt: capture.startedAt ?? Date(), source: "Mac meeting",
                                 audio: nil, transcript: cleanedText, localOnly: true)
        do {
            try store.save(thought, expectedScope: scope)
            dismiss()
        } catch {
            saveError = "Max couldn’t save this transcript. You can still copy it before closing."
        }
    }
}
