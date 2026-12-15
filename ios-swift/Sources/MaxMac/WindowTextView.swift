import AppKit
import ScreenCaptureKit
import SwiftUI

@MainActor
struct WindowTextView: View {
    @Environment(\.dismiss) private var dismiss
    @StateObject private var capture = WindowTextCapture()

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Read a window")
                .font(.title2.bold())
            Text("Choose a window to read its visible text. Max processes the snapshot on this Mac.")
                .foregroundStyle(.secondary)

            if capture.isWorking {
                ProgressView("Reading window…")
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
                Button("Clear text") { capture.clear() }
            }

            HStack {
                Button("Choose Window", systemImage: "macwindow") { capture.chooseWindow() }
                    .buttonStyle(.borderedProminent)
                    .disabled(capture.isWorking)
                Spacer()
                Button("Done") { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
        }
        .padding(24)
        .frame(width: 500)
        .frame(minHeight: 220, maxHeight: 540)
        .onDisappear { capture.clear() }
    }
}

@MainActor
private final class WindowTextCapture: NSObject, ObservableObject {
    @Published private(set) var text = ""
    @Published private(set) var message: String?
    @Published private(set) var isWorking = false

    private var pickerVisible = false
    private var captureTask: Task<Void, Never>?
    private var captureID = UUID()

    func chooseWindow() {
        guard !isWorking else { return }
        let picker = SCContentSharingPicker.shared
        guard !picker.isActive else {
            message = "Finish the current screen-sharing selection or recording before choosing a window."
            return
        }

        clear()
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
                text = result
                if result.isEmpty { message = "Max didn’t detect any text in the selected window." }
            } catch {
                guard id == captureID, !Task.isCancelled else { return }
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
