import AppKit
import ScreenCaptureKit
import SwiftUI

@MainActor
struct WindowTextView: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var guidance: MacLiveGuidance
    @StateObject private var capture = WindowTextCapture()
    @StateObject private var voice = MacWindowVoice()
    @State private var command = ""
    @State private var answer: String?
    @State private var watchLive = false
    @State private var ownApproval: UUID?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Read a window")
                .font(.title2.bold())
            Text("Choose a window to read its visible text on this Mac.")
                .foregroundStyle(.secondary)

            Toggle("Keep reading the selected window", isOn: $watchLive)
                .disabled(capture.isWorking)

            if capture.isWorking {
                ProgressView(capture.isWatching ? "Watching selected window" : "Reading window…")
            }
            if let message = capture.message {
                Text(message)
                    .foregroundStyle(.secondary)
            }
            if !capture.text.isEmpty {
                ScrollView {
                    Text(capture.text)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .accessibilityLabel("Recognized window text")
                Button("Clear text") { capture.clear(); clearVoice() }
            }

            HStack {
                TextField("Read this window or find a word", text: $command)
                    .onSubmit(runCommand)
                Button(voice.isListening ? "Stop Mic" : "Speak", systemImage: voice.isListening ? "mic.slash" : "mic") {
                    if voice.isListening {
                        voice.stop()
                    } else {
                        Task { await voice.listen(update: { command = $0 }, submit: runCommand) }
                    }
                }
                Button("Ask", action: runCommand).disabled(command.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            if let error = voice.error { Text(error).foregroundStyle(.secondary) }
            if let answer {
                Text(answer).font(.callout).textSelection(.enabled)
            }
            if let approval = guidance.approval, approval.id == ownApproval {
                HStack {
                    Text("Open \(approval.app.rawValue) on this Mac?")
                    Spacer()
                    Button("Cancel") { guidance.stop() }
                    Button("Allow") { guidance.approveLaunch(approval.id) }
                }
            } else if ownApproval != nil, let status = guidance.status {
                Text(status).font(.callout)
            }

            HStack {
                Button("Choose Window", systemImage: "macwindow") { clearVoice(); capture.chooseWindow(watching: watchLive) }
                    .buttonStyle(.borderedProminent)
                    .disabled(capture.isWorking)
                if capture.isWatching {
                    Button("Stop Watching") { capture.clear(); clearVoice() }
                }
                Spacer()
                Button("Done") { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
        }
        .padding(24)
        .frame(width: 500)
        .frame(minHeight: 220, maxHeight: 540)
        .onDisappear { capture.clear(); clearVoice() }
    }

    private func clearVoice() {
        voice.stop()
        if let ownApproval, guidance.approval?.id == ownApproval { guidance.stop(showStatus: false) }
        ownApproval = nil
        answer = nil
        command = ""
    }

    private func runCommand() {
        let request = command.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !request.isEmpty else { return }
        let normalized = request.trimmingCharacters(in: .punctuationCharacters).lowercased()
        let response: String
        if normalized == "stop" {
            capture.clear()
            clearVoice()
            return
        } else if let app = MacLiveGuidance.BuiltInApp.allCases.first(where: { normalized == "open \($0.rawValue.lowercased())" }) {
            guard !guidance.canStop else {
                answer = "Finish or stop the current Max action first."
                return
            }
            guidance.setMode(.execute)
            guidance.prepareLaunch(app)
            ownApproval = guidance.approval?.id
            response = guidance.approval == nil ? (guidance.status ?? "Max could not prepare the launch.")
                : "Review the app launch before allowing it."
        } else if let query = ["find ", "look for "].first(where: { normalized.hasPrefix($0) }) {
            let keyword = request.dropFirst(query.count).trimmingCharacters(in: .punctuationCharacters.union(.whitespaces))
            let lines = capture.text.split(separator: "\n").filter { String($0).localizedCaseInsensitiveContains(keyword) }
            if keyword.isEmpty {
                response = "Say Find followed by a word or phrase."
            } else if capture.text.isEmpty {
                response = "Choose a window with visible text first."
            } else if lines.isEmpty {
                response = "I couldn’t find that phrase in the visible text."
            } else {
                response = lines.prefix(3).joined(separator: "\n")
            }
        } else if ["read", "read the window", "read this window", "what is on my screen", "what am i looking at"].contains(normalized) {
            response = capture.text.isEmpty ? "Choose a window with visible text first." : String(capture.text.prefix(600))
        } else {
            response = "Try Read this window, Find followed by a word, Open Calculator, or Stop."
        }
        answer = response
        voice.speak(response)
    }
}

@MainActor
private final class WindowTextCapture: NSObject, ObservableObject {
    @Published private(set) var text = ""
    @Published private(set) var message: String?
    @Published private(set) var isWorking = false
    @Published private(set) var isWatching = false

    private var pickerVisible = false
    private var captureTask: Task<Void, Never>?
    private var captureID = UUID()

    func chooseWindow(watching: Bool) {
        guard !isWorking else { return }
        let picker = SCContentSharingPicker.shared
        guard !picker.isActive else {
            message = "Finish the current screen-sharing selection or recording before choosing a window."
            return
        }

        clear()
        isWatching = watching
        var configuration = SCContentSharingPickerConfiguration()
        configuration.allowedPickerModes = [.singleWindow]
        configuration.allowsChangingSelectedContent = false
        if let bundleID = Bundle.main.bundleIdentifier {
            configuration.excludedBundleIDs = [bundleID]
        }
        picker.defaultConfiguration = configuration
        picker.add(self)
        pickerVisible = true
        isWorking = true
        picker.isActive = true
        picker.present()
    }

    func clear() {
        captureID = UUID()
        captureTask?.cancel()
        captureTask = nil
        stopPicker()
        isWorking = false
        isWatching = false
        text = ""
        message = nil
    }

    private func stopPicker() {
        guard pickerVisible else { return }
        pickerVisible = false
        let picker = SCContentSharingPicker.shared
        picker.remove(self)
        picker.isActive = false
    }

    private func readWindow(_ filter: SCContentFilter) {
        guard pickerVisible else { return }
        let id = captureID
        captureTask = Task {
            defer {
                if id == captureID {
                    stopPicker()
                    isWorking = false
                    isWatching = false
                    captureTask = nil
                }
            }
            do {
                let bounds = filter.contentRect.size
                let nativeScale = CGFloat(filter.pointPixelScale)
                guard bounds.width > 0, bounds.height > 0, nativeScale > 0 else {
                    message = "Max couldn’t read this window. Choose a visible window and try again."
                    return
                }
                let scale = min(nativeScale, 4096 / max(bounds.width, bounds.height))
                let configuration = SCStreamConfiguration()
                configuration.width = max(1, Int(bounds.width * scale))
                configuration.height = max(1, Int(bounds.height * scale))
                configuration.capturesAudio = false

                repeat {
                    let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration)
                    try Task.checkCancellation()
                    let recognition = Task.detached(priority: .userInitiated) {
                        try Task.checkCancellation()
                        return try WindowTextRecognition.read(image)
                    }
                    let result = try await withTaskCancellationHandler {
                        try await recognition.value
                    } onCancel: {
                        recognition.cancel()
                    }
                    guard id == captureID, !Task.isCancelled else { return }
                    if text != result { text = result }
                    let feedback = result.isEmpty ? "Max didn’t detect any text in the selected window." : nil
                    if message != feedback { message = feedback }
                    if isWatching { try await Task.sleep(for: .seconds(2)) }
                } while isWatching
            } catch {
                guard id == captureID, !Task.isCancelled else { return }
                text = ""
                message = "Max couldn’t capture or read this window. Check screen recording permissions and try again."
            }
        }
    }
}

extension WindowTextCapture: SCContentSharingPickerObserver {
    nonisolated func contentSharingPicker(_ picker: SCContentSharingPicker, didUpdateWith filter: SCContentFilter, for stream: SCStream?) {
        guard stream == nil else { return }
        Task { @MainActor [weak self] in
            guard let self, self.captureTask == nil else { return }
            self.readWindow(filter)
        }
    }

    nonisolated func contentSharingPicker(_ picker: SCContentSharingPicker, didCancelFor stream: SCStream?) {
        guard stream == nil else { return }
        Task { @MainActor [weak self] in
            guard let self, self.pickerVisible, self.captureTask == nil else { return }
            self.clear()
        }
    }

    nonisolated func contentSharingPickerStartDidFailWithError(_ error: Error) {
        Task { @MainActor [weak self] in
            guard let self, self.pickerVisible, self.captureTask == nil else { return }
            self.clear()
            self.message = "The macOS window picker couldn’t open. Check screen recording permissions."
        }
    }
}
