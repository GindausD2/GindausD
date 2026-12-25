import SwiftUI
#if os(iOS)
import UIKit
#endif

struct ThoughtsView: View {
    @ObservedObject var store: ThoughtStore
    var scope: String?
    var canSync = true
    var prepareRecording: () -> Void = {}
    @Binding var captureRequested: Bool
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var capture = ThoughtCapture()
    #if os(macOS)
    @State private var liveActivity = MacRecordingActivity()
    #endif
    @State private var title = ""
    @State private var draftAudio: Data?
    @State private var draftTranscript = ""
    @State private var showingEditor = false
    @State private var selectedID: UUID?
    private struct AlertEditor: Identifiable {
        let thought: MaxThought
        let kind: ThoughtAlertKind
        var id: ThoughtAlertKind { kind }
    }
    @State private var alertEditor: AlertEditor?
    @State private var message: String?
    @State private var recordingTask: Task<Void, Never>?
    @State private var finishTask: Task<Void, Never>?
    @State private var draftScope: String?
    @State private var draftID = UUID()
    @State private var draftDate = Date()
    @State private var recoveryNotice: String?
    @State private var confirmingDiscard = false

    init(store: ThoughtStore, scope: String?, canSync: Bool = true,
         prepareRecording: @escaping () -> Void = {}, captureRequested: Binding<Bool> = .constant(false)) {
        self.store = store
        self.scope = scope
        self.canSync = canSync
        self.prepareRecording = prepareRecording
        _captureRequested = captureRequested
    }

    #if os(watchOS)
    @State private var showRequests = false
    #endif
    @State private var showBrain = false
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text("Your Space").font(.largeTitle.bold()).accessibilityAddTraits(.isHeader)
                #if os(watchOS)
                Button("Mac requests") { showRequests = true }
                    .sheet(isPresented: $showRequests) { NavigationStack { WatchMacRequestView() } }
                Button("Max Brain") { showBrain = true }
                    .sheet(isPresented: $showBrain) { BrainPeerView(localInputs: { try store.brainInputs(owner: $0) }) }
                #endif
                Text("Thoughts").font(.headline).accessibilityAddTraits(.isHeader)
                Button(action: openEditor) {
                    Label("Save a thought", systemImage: "mic")
                }
                .buttonStyle(.borderedProminent)
                ForEach(store.thoughts) { thought in
                    Button {
                        capture.stopPlayback()
                        selectedID = selectedID == thought.id ? nil : thought.id
                    } label: {
                        VStack(alignment: .leading) {
                            Text(thought.title).font(.headline)
                            Text("Saved from \(thought.source)").font(.caption).foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .buttonStyle(.plain)
                    .padding(10)
                    .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 14))
                    if selectedID == thought.id {
                        if let audio = thought.audio {
                            Button { capture.play(audio) } label: { Label("Play recording", systemImage: "play.circle") }
                        }
                        if let transcript = thought.transcript, !transcript.isEmpty {
                            #if os(watchOS)
                            Text(transcript)
                            #else
                            Text(transcript).textSelection(.enabled)
                            transcriptActions(transcript)
                            #endif
                        }
                        Button { alertEditor = AlertEditor(thought: thought, kind: .reminder) } label: {
                            Label(store.alert(for: thought.id, kind: .reminder) == nil ? "Remind me" : "Manage reminder", systemImage: "bell")
                        }
                        #if os(iOS) && canImport(AlarmKit)
                        if #available(iOS 26.0, *), !ProcessInfo.processInfo.isiOSAppOnMac {
                            Button { alertEditor = AlertEditor(thought: thought, kind: .alarm) } label: {
                                Label(store.alert(for: thought.id, kind: .alarm) == nil ? "Set alarm" : "Manage alarm", systemImage: "alarm")
                            }
                        }
                        #endif
                    }
                }
                if canSync {
                    Button(store.syncing ? "Syncing…" : "Sync with iCloud") {
                        if store.enableSync() { Task { await store.sync() } }
                    }
                    .disabled(store.syncing || scope == nil)
                    Text("Sync shares eligible thoughts, including audio and transcripts, across devices using your Apple Account. Copies in iCloud can remain after you delete your Max account.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if let status = store.status { Text(status).font(.caption).foregroundStyle(.secondary) }
                if let message = message ?? capture.error { Text(message).font(.caption) }
            }
            .padding()
            .frame(maxWidth: 600)
            .frame(maxWidth: .infinity)
        }
        .onChange(of: captureRequested, initial: true) { _, requested in
            if requested {
                captureRequested = false
                openEditor()
            }
        }
        .task(id: scope) {
            store.open(scope: scope)
            selectedID = store.thoughts.first?.id
            if canSync && store.syncEnabled { await store.sync() }
        }
        .onChange(of: scope) { _, _ in
            showingEditor = false
            alertEditor = nil
            discardCapture()
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background {
                #if os(macOS)
                if showingEditor && !capture.recording && !capture.starting { checkpoint() }
                #else
                recordingTask?.cancel()
                if capture.recording { finishRecording() }
                else if showingEditor { checkpoint() }
                #endif
                capture.stopPlayback()
            }
            if phase == .active, canSync && store.syncEnabled { Task { await store.sync() } }
        }
        .onDisappear { discardCapture() }
        .onChange(of: store.thoughts.map(\.id), initial: true) { _, ids in
            if selectedID == nil { selectedID = ids.first }
        }
        .sheet(isPresented: $showingEditor, onDismiss: discardCapture) {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    Text("New thought").font(.headline)
                    TextField("Title", text: $title)
                    if let error = message ?? capture.error ?? recoveryNotice { Text(error).font(.caption) }
                    if draftAudio != nil && !capture.recording {
                        Label("Recording ready to save", systemImage: "checkmark.circle")
                            .font(.caption)
                    }
                    if capture.recording {
                        Label("Recording", systemImage: "record.circle.fill")
                            .foregroundStyle(.red)
                            .accessibilityAddTraits(.isHeader)
                        #if os(iOS)
                        ScrollViewReader { proxy in
                            ScrollView {
                                Text(capture.transcript.isEmpty ? "Your words will appear here." : capture.transcript)
                                    .textSelection(.enabled)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                Color.clear.frame(height: 1).id("transcript-end").accessibilityHidden(true)
                            }
                            .frame(minHeight: 56, maxHeight: 160)
                            .onChange(of: capture.transcript) { _, _ in proxy.scrollTo("transcript-end", anchor: .bottom) }
                        }
                        if !capture.transcript.isEmpty {
                            Button("Copy text", systemImage: "document.on.document") {
                                UIPasteboard.general.string = capture.transcript
                            }
                        }
                        #endif
                        Button(capture.finishing ? "Finishing…" : "Stop recording", action: finishRecording)
                            .disabled(capture.finishing)
                    } else {
                        Button(draftAudio == nil ? "Record thought" : "Record again") {
                            prepareRecording()
                            recordingTask = Task {
                                await capture.start { finishRecording() }
                            }
                        }
                        .disabled(capture.starting)
                    }
                    #if !os(watchOS)
                    if !capture.recording {
                        Text(draftAudio == nil ? "Thought" : "Transcript").font(.headline)
                        TextEditor(text: $draftTranscript).frame(minHeight: 90)
                            .accessibilityLabel("Edit transcript")
                        if !draftTranscript.isEmpty { transcriptActions(draftTranscript) }
                    }
                    #endif
                    Button("Save thought", action: save)
                        .disabled(scope == nil || capture.starting || capture.recording ||
                                  (draftAudio == nil && draftTranscript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
                                   title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty))
                    Button("Close") {
                        if checkpoint() { showingEditor = false }
                    }.disabled(capture.recording || capture.finishing || capture.starting)
                    Button("Discard draft…", role: .destructive) { confirmingDiscard = true }
                        .disabled(capture.finishing || capture.starting)
                }
                .padding()
            }
            .interactiveDismissDisabled()
            #if os(macOS)
            .onChange(of: capture.recording) { _, recording in
                if recording {
                    liveActivity.start(.thought, at: .now, stop: finishRecording)
                } else {
                    liveActivity.end()
                }
            }
            #endif
            .confirmationDialog("Discard this thought?", isPresented: $confirmingDiscard) {
                Button("Discard", role: .destructive) {
                    guard let draftScope, draftScope == scope else { return }
                    do {
                        try store.clearRecoveryDraft(expectedScope: draftScope)
                        showingEditor = false
                    } catch { message = "Max couldn’t discard the recovery draft." }
                }
            }
        }
        .sheet(item: $alertEditor) { editor in
            if let scope {
                ThoughtAlertView(store: store, thought: editor.thought, kind: editor.kind, scope: scope)
            }
        }
    }

    private func finishRecording() {
        guard finishTask == nil, capture.recording else { return }
        let expected = scope
        finishTask = Task { @MainActor in
            let audio = await capture.finish()
            guard !Task.isCancelled, showingEditor, scope == expected else { return }
            defer { finishTask = nil }
            if audio != nil || !capture.transcript.isEmpty {
                draftAudio = audio
                draftTranscript = capture.transcript
                checkpoint()
            }
        }
    }

    @ViewBuilder private func transcriptActions(_ text: String) -> some View {
        #if os(iOS)
        HStack {
            Button("Copy text", systemImage: "document.on.document") { UIPasteboard.general.string = text }
            ShareLink(item: text) { Label("Share text", systemImage: "square.and.arrow.up") }
        }
        #elseif os(macOS)
        ShareLink(item: text) { Label("Share text", systemImage: "square.and.arrow.up") }
        #endif
    }

    private func openEditor() {
        guard let scope, !showingEditor else { return }
        draftScope = scope
        message = nil
        recoveryNotice = nil
        do {
            let draft = try store.recoveryDraft(expectedScope: scope)
            title = draft?.title ?? ""
            draftAudio = draft?.audio
            draftTranscript = draft?.transcript ?? ""
            draftID = draft?.id ?? UUID()
            draftDate = draft?.createdAt ?? .now
            if draft != nil { recoveryNotice = "Recovered an unsaved thought from this device." }
            showingEditor = true
        } catch { message = "Max couldn’t read your draft. Try reopening Thoughts." }
    }

    private var currentDraft: MaxThought? {
        let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let text = draftTranscript.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty || !text.isEmpty || draftAudio != nil else { return nil }
        return MaxThought(id: draftID, title: name, createdAt: draftDate, source: Self.device,
                          audio: draftAudio, transcript: text.isEmpty ? nil : text)
    }

    @discardableResult
    private func checkpoint() -> Bool {
        guard let draftScope, draftScope == scope else { return false }
        guard let draft = currentDraft else { return true }
        do {
            try store.checkpoint(draft, expectedScope: draftScope)
            return true
        } catch {
            message = "Max couldn’t keep a recovery copy. Keep this editor open and try Save again."
            return false
        }
    }

    private func discardCapture() {
        #if os(macOS)
        liveActivity.end()
        #endif
        recordingTask?.cancel()
        finishTask?.cancel()
        finishTask = nil
        capture.discard()
        capture.stopPlayback()
        draftScope = nil
        draftAudio = nil
        draftTranscript = ""
        capture.error = nil
    }

    private func save() {
        guard let draftScope, draftScope == scope else {
            message = "Your account changed. Open a new thought to continue."
            return
        }
        guard var thought = currentDraft else { return }
        let firstLine = thought.transcript?.components(separatedBy: .newlines).first ?? ""
        let headline = thought.title.isEmpty ? firstLine : thought.title
        thought.title = headline.isEmpty ? "Voice thought" : String(headline.prefix(160))
        do {
            try store.save(thought, expectedScope: draftScope)
            // The stable ID also prevents reopening this draft if cleanup is interrupted.
            try? store.clearRecoveryDraft(expectedScope: draftScope)
            selectedID = thought.id
            #if os(iOS)
            LiveActivityService.shared.showReceipt(.init(kind: .thought, line1: "Thought saved",
                line2: "On this device", iconName: "bookmark.fill"))
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            #endif
            message = nil
            showingEditor = false
            if canSync && store.syncEnabled { Task { await store.sync() } }
        } catch { message = "Max couldn’t save this thought." }
    }

    private static var device: String {
        #if os(watchOS)
        "Apple Watch"
        #elseif os(macOS)
        "Mac"
        #else
        UIDevice.current.userInterfaceIdiom == .pad ? "iPad" : "iPhone"
        #endif
    }
}
