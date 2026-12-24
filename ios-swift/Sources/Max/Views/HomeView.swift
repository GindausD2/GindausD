import SwiftUI
import PhotosUI
import Combine
import Contacts
import ContactsUI
import UIKit
import WidgetKit

// MARK: - HomeView

struct HomeView: View {
    @EnvironmentObject private var authService: AuthService

    @ObservedObject private var playback = VoiceService.shared
    @ObservedObject private var reminderApproval = ReminderApprovalService.shared
    @ObservedObject private var factApproval = FactApproval.shared
    @ObservedObject private var lifeApproval = LifeMemoryApproval.shared
    @StateObject private var viewModel: HomeViewModel
    @State private var showCompanion: Bool = false
    @State private var openReminders = false
    @State private var showThoughts = false
    @State private var showThoughtsDock = false
    @State private var recordThoughtRequested = false
    @State private var showAlarms = false
    @State private var quickSaveKind: VisualSaveKind?
    @State private var quickNoteTitle: String?
    @State private var quickSaveMessage: String?
    @State private var pendingSaveConfirmation: String?
    @State private var showContactPicker = false
    @State private var selectedPhone: (number: String, scope: String)?
    @ObservedObject private var thoughtStore = ThoughtStore.shared

    private var thoughtScope: String? { authService.currentUser?.id?.lowercased() }
    @State private var showProfile = false
    @State private var showReport = false
    @State private var showProjectResume = false
    @State private var inspectedMemory: MemoryLink?
    @State private var inspectedLifeMemory: MemoryLink?
    @State private var showEmailBrief = false
    @State private var isTyping: Bool
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var islandNotice: String?
    @State private var directVoice = false
    @State private var privateReply: String?
    @State private var islandMail: IslandMail?
    @State private var islandDay = false
    @State private var islandPromises = false
    @State private var islandCallError: String?
    @State private var showHistory: Bool = false
    @State private var showCamera = false
    @State private var showImageSources = false
    @State private var showPhotoLibrary = false
    @State private var selectedPhoto: PhotosPickerItem?
    @State private var photoLoadFailed = false
    @State private var showVisualIntelligence = false
    @State private var capturedImage: UIImage? = nil
    @State private var pendingImage: UIImage? = nil
    @FocusState private var composerFocused: Bool

    private struct MemoryLink: Identifiable {
        let id: String
        var account: String = ""
    }

    private let liveActivity = LiveActivityService.shared

    init(viewModel: HomeViewModel? = nil) {
        _viewModel = StateObject(wrappedValue: viewModel ?? HomeViewModel())
        _isTyping = State(initialValue: !(viewModel?.inputText.isEmpty ?? true))
    }

    var body: some View {
        GeometryReader { geometry in
            let wide = horizontalSizeClass == .regular &&
                geometry.size.width >= (dynamicTypeSize.isAccessibilitySize ? 980 : 640)
            HStack(spacing: 0) {
                memoryPresentations
                    .frame(width: wide && showThoughtsDock ? geometry.size.width * 0.52 : geometry.size.width)
                if wide && showThoughtsDock {
                    Divider().accessibilityHidden(true)
                    thoughtsPanel
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(CompanionCanvas())
                }
            }
            .safeAreaInset(edge: .top) {
                if directVoice {
                    HStack {
                        MaxLogoView(width: 26)
                        Text(playback.isRecording ? "Listening…" : (playback.isSpeaking && !playback.isPreparingSpeech ? "Speaking…" : "Thinking…"))
                        Spacer()
                        Button("Stop") { IslandVoiceTurn.shared.endSession() }.frame(minHeight: 44)
                    }.padding(.horizontal).background(.thinMaterial)
                }
            }
            .alert("Max’s reply", isPresented: Binding(get: { privateReply != nil }, set: { if !$0 { privateReply = nil } })) {
                Button("Done", role: .cancel) { privateReply = nil }
            } message: { Text(privateReply ?? "") }
            .onChange(of: wide, initial: true) { _, wide in
                showThoughtsDock = wide
                if wide { showThoughts = false }
            }
        }
            .sheet(isPresented: $showThoughts) {
                NavigationStack {
                    thoughtsPanel
                        .toolbar { ToolbarItem(placement: .confirmationAction) {
                            Button("Done") { showThoughts = false }
                        } }
                }
            }
            .sheet(isPresented: $showAlarms) {
                if let thoughtScope { HomeAlarmsView(store: thoughtStore, scope: thoughtScope) }
            }
            .onChange(of: thoughtScope, initial: true) { previous, current in
                thoughtStore.open(scope: current)
                if previous != current {
                    quickSaveKind = nil
                    quickNoteTitle = nil
                    quickSaveMessage = nil
                    pendingSaveConfirmation = nil
                    showAlarms = false
                    recordThoughtRequested = false
                }
            }
            .sheet(item: $quickSaveKind, onDismiss: {
                quickSaveMessage = pendingSaveConfirmation
                pendingSaveConfirmation = nil
                quickNoteTitle = nil
            }) { kind in
                VisualSaveView(kind: kind, text: "", account: StorageService.shared.accountScope,
                               noteTitle: quickNoteTitle) { pendingSaveConfirmation = $0 }
            }
            .sheet(isPresented: $showContactPicker, onDismiss: {
                if let selectedPhone, selectedPhone.scope == StorageService.shared.accountScope {
                    viewModel.phoneCallTarget = selectedPhone.number
                }
                selectedPhone = nil
            }) {
                let scope = StorageService.shared.accountScope
                MaxPhoneNumberPicker { number in
                    if let number, StorageService.shared.accountScope == scope { selectedPhone = (number, scope) }
                    showContactPicker = false
                }
            }
            .alert(quickSaveMessage ?? "", isPresented: Binding(
                get: { quickSaveMessage != nil },
                set: { if !$0 { quickSaveMessage = nil } }
            )) {
                Button("OK", role: .cancel) { quickSaveMessage = nil }
            }
            .alert("Review phone call", isPresented: Binding(
                get: { viewModel.phoneCallTarget != nil }, set: { if !$0 { viewModel.phoneCallTarget = nil } }
            ), presenting: viewModel.phoneCallTarget) { target in
                Button("Call") {
                    viewModel.phoneCallTarget = nil
                    let scope = StorageService.shared.accountScope
                    Task { @MainActor in
                        do { try await ToolsService.shared.openPhonePrompt(target: target, scope: scope) }
                        catch { if StorageService.shared.accountScope == scope { islandCallError = error.localizedDescription } }
                    }
                }
                Button("Cancel", role: .cancel) { viewModel.phoneCallTarget = nil }
            } message: { target in
                Text("Open the iPhone call prompt for \(target)?")
            }
            .alert("Couldn’t open the phone call", isPresented: Binding(
                get: { islandCallError != nil }, set: { if !$0 { islandCallError = nil } }
            )) {
                Button("OK", role: .cancel) { islandCallError = nil }
            } message: {
                Text(islandCallError ?? "Try again in Max.")
            }
            .sheet(isPresented: $showReport) { SupportContactView(reporting: true) }
            .onAppear(perform: restoreConversation)
            .onChange(of: viewModel.conversationState) { _, state in updateLiveActivity(state) }
            .onChange(of: viewModel.isTranscribing) { _, _ in updateLiveActivity(viewModel.conversationState) }
            .onChange(of: playback.isPreparingSpeech) { _, _ in
                if viewModel.conversationState == .speaking { updateLiveActivity(.speaking) }
            }
            .task(id: viewModel.conversationState) { await sampleAppVoice() }
            .onReceive(NotificationCenter.default.publisher(for: .maxStartBriefing)) { _ in
                showProfile = false
                UserDefaults.standard.removeObject(forKey: "max.pendingBriefing")
                viewModel.startMorningBriefing()
            }
            .onReceive(NotificationCenter.default.publisher(for: .maxOpenReminders)) { _ in
                openPendingReminders()
            }
            .onReceive(NotificationCenter.default.publisher(for: .maxWidgetActivate)) { _ in
                handlePendingShortcut()
            }
    }

    private var thoughtsPanel: some View {
        ThoughtsView(store: thoughtStore, scope: thoughtScope,
                     canSync: authService.currentUser?.isDemo == false,
                     prepareRecording: { viewModel.endConversation() },
                     captureRequested: $recordThoughtRequested)
    }

    private var conversationLayout: some View {
        ZStack {
            CompanionCanvas()

            VStack(spacing: 0) {
                topBar
                if authService.currentUser?.isDemo == true {
                    trialBanner
                }
                transcriptArea
            }
            .frame(maxWidth: 740)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: 0) {
                if let img = pendingImage {
                    imagePendingBar(img: img)
                        .padding(.horizontal, 16)
                        .padding(.bottom, 8)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
                bottomDock
                    .padding(.horizontal, 16)
                    .padding(.bottom, 12)
            }
            .frame(maxWidth: 740)
            .frame(maxWidth: .infinity)
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.24), value: pendingImage != nil)
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.24), value: viewModel.isDictating)
        }
    }

    private var conversationInteractions: some View {
        conversationLayout
            .onDisappear { viewModel.endConversation() }
            .onChange(of: viewModel.inputText) { _, text in
                if !text.isEmpty { isTyping = true }
            }
            .onChange(of: viewModel.isDictating) { _, active in if active { composerFocused = false } }
            .onChange(of: voiceTurnActive) { _, active in if active { composerFocused = false } }
            .alert("Voice input unavailable", isPresented: Binding(
                get: { viewModel.dictationError != nil },
                set: { if !$0 { viewModel.dictationError = nil } }
            )) {
                Button("OK", role: .cancel) { viewModel.dictationError = nil }
            } message: { Text(viewModel.dictationError ?? "Please try again.") }
            .alert("Max controls unavailable", isPresented: Binding(
                get: { islandNotice != nil },
                set: { if !$0 { islandNotice = nil } }
            )) {
                Button("iPhone settings") {
                    if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
                }
                Button("OK", role: .cancel) { islandNotice = nil }
            } message: { Text(islandNotice ?? "Please try again.") }
            .onChange(of: authService.currentUser) { _, _ in
                viewModel.showAIPrivacy = false
                showProjectResume = false
                showEmailBrief = false
                inspectedMemory = nil
                inspectedLifeMemory = nil
                pendingImage = nil
                isTyping = false
                composerFocused = false
                selectedPhone = nil
                showContactPicker = false
                viewModel.phoneCallTarget = nil
                viewModel.brainVisit = nil
                privateReply = nil
                islandMail = nil
                islandDay = false
                islandPromises = false
                islandCallError = nil
                viewModel.endConversation()
                viewModel.loadMessages()
            }
            .onChange(of: scenePhase) { _, phase in
                if phase == .background && !IslandVoiceTurn.shared.isRunning && !playback.ownsThoughtRecording { viewModel.endConversation() }
                if phase == .active { handlePendingShortcut() }
            }
            .onReceive(NotificationCenter.default.publisher(for: .maxQuickReply)) { notification in
                UserDefaults.standard.removeObject(forKey: "max.pendingQuickReply")
                if let prompt = notification.object as? String { showProfile = false; viewModel.inputText = prompt; viewModel.sendTextMessage() }
            }
    }

    private var conversationPresentation: some View {
        conversationInteractions
            .sheet(isPresented: $viewModel.showAIPrivacy) {
                AIPrivacyView(scope: StorageService.shared.accountScope)
            }
            .sheet(isPresented: $showCompanion, onDismiss: { openReminders = false }) { CompanionView(openReminders: openReminders) }
            .sheet(isPresented: $showProfile) { CompanionProfileSheet(onClearHistory: viewModel.clearHistory) }
            .sheet(isPresented: $showHistory) {
                ConversationHistoryView(onNewChat: {
                    showHistory = false
                    isTyping = false
                    composerFocused = false
                    viewModel.startNewChat()
                }, onContinue: { id, scope in
                    guard viewModel.continueConversation(id: id, scope: scope) else { return }
                    pendingImage = nil
                    isTyping = false
                    composerFocused = false
                    showHistory = false
                })
            }
            .sheet(item: Binding(get: { reminderApproval.pending }, set: { if $0 == nil { reminderApproval.cancel() } })) { proposal in
                ReminderApprovalView(proposal: proposal) { approved in reminderApproval.resolve(id: proposal.id, approved: approved) }
                    .onDisappear { reminderApproval.resolve(id: proposal.id, approved: false) }
            }
            .fullScreenCover(isPresented: $showVisualIntelligence) {
                VisualIntelligenceView(account: StorageService.shared.accountScope)
            }
            .confirmationDialog("Add a Photo", isPresented: $showImageSources, titleVisibility: .visible) {
                if UIImagePickerController.isSourceTypeAvailable(.camera) {
                    Button("Take Photo") { showCamera = true }
                }
                Button("Choose from Library") { showPhotoLibrary = true }
            }
            .fullScreenCover(isPresented: $showCamera) {
                CameraPickerView(selectedImage: $capturedImage, isPresented: $showCamera).ignoresSafeArea()
            }
            .photosPicker(isPresented: $showPhotoLibrary, selection: $selectedPhoto, matching: .images)
            .task(id: selectedPhoto) {
                guard let item = selectedPhoto else { return }
                let scope = StorageService.shared.accountScope
                let data = try? await item.loadTransferable(type: Data.self)
                guard !Task.isCancelled, StorageService.shared.accountScope == scope else { return }
                selectedPhoto = nil
                if let data, let image = UIImage(data: data) { pendingImage = image }
                else { photoLoadFailed = true }
            }
            .sheet(item: Binding(get: { lifeApproval.pending }, set: { if $0 == nil { lifeApproval.cancel() } })) { proposal in
                LifeEventEditor(event: proposal.event, scope: proposal.scope) { savedID in lifeApproval.resolve(id: proposal.id, savedID: savedID) }
                    .onDisappear { lifeApproval.resolve(id: proposal.id, savedID: nil) }
            }
            .alert("Max couldn’t open this photo", isPresented: $photoLoadFailed) {
                Button("OK", role: .cancel) {}
            } message: { Text("Try choosing the photo again.") }
            .onChange(of: authService.currentUser?.storageScope) { _, _ in
                selectedPhoto = nil
                capturedImage = nil
                pendingImage = nil
                showPhotoLibrary = false
                showCamera = false
            }
            .onChange(of: capturedImage) { _, img in
                guard let img else { return }
                pendingImage = img
                capturedImage = nil
            }
    }

    private var memoryPresentations: some View {
        conversationPresentation
            .sheet(item: Binding(get: { factApproval.pending }, set: { if $0 == nil { factApproval.cancel() } })) { proposal in
                FactReviewView(proposal: proposal) { factApproval.finish(id: proposal.id, value: $0) }
                    .onDisappear { factApproval.finish(id: proposal.id, value: nil) }
            }
            .sheet(item: $islandMail) { IslandMailReview(mail: $0) }
            .sheet(isPresented: $islandDay) {
                NavigationStack {
                    List {
                        TodayOverview()
                        NavigationLink("Commitments") { CommitmentsView(scope: StorageService.shared.accountScope) }
                    }
                        .navigationTitle("Your day")
                        .toolbar { Button("Done") { islandDay = false } }
                }
            }
            .sheet(isPresented: $islandPromises) { CommitmentsView(scope: StorageService.shared.accountScope) }
            .sheet(isPresented: $showEmailBrief) { EmailBriefView() }
            .sheet(item: $inspectedMemory) { link in MemoryView(initialFactID: link.id) }
            .sheet(item: $inspectedLifeMemory) { link in
                MemoryReplayView(eventID: link.id, scope: link.account)
            }
            .sheet(isPresented: $showProjectResume) {
                ProjectResumeView(account: StorageService.shared.accountScope)
            }
            .sheet(item: $viewModel.connectedRequest) { request in
                ConnectedMemoryView(request: request)
            }
            .sheet(item: $viewModel.brainVisit) { BrainView(visit: $0) }
            .sheet(item: $viewModel.commitmentReview) { review in
                CommitmentEditor(review: review) { viewModel.didSaveCommitment(scope: review.scope) }
            }
            .sheet(item: $viewModel.thoughtDraft) { draft in
                AddFactView(account: draft.account, capturedText: draft.text, captureNotice: draft.notice) {
                    guard StorageService.shared.accountScope == draft.account else { return }
                    liveActivity.showToolCard(.init(kind: .memory, line1: "Thought saved",
                        line2: "In Max", iconName: "checkmark.circle.fill"))
                }
            }
    }

    private func openPendingReminders() {
        guard UserDefaults.standard.bool(forKey: "max.pendingReminders") else { return }
        UserDefaults.standard.removeObject(forKey: "max.pendingReminders")
        openReminders = true
        showCompanion = true
    }

    private func restoreConversation() {
        viewModel.loadMessages()
        openPendingReminders()
        if scenePhase == .active { liveActivity.startPersistentSession() }
        handlePendingShortcut()
        if UserDefaults.standard.bool(forKey: "max.pendingBriefing") {
            showProfile = false
            UserDefaults.standard.removeObject(forKey: "max.pendingBriefing")
            viewModel.startMorningBriefing()
        }
        if let prompt = UserDefaults.standard.string(forKey: "max.pendingQuickReply") {
            showProfile = false
            UserDefaults.standard.removeObject(forKey: "max.pendingQuickReply")
            viewModel.inputText = prompt
            viewModel.sendTextMessage()
        }
    }

    private func updateLiveActivity(_ state: ConversationState) {
        guard !IslandVoiceTurn.shared.isRunning else { return }
        if viewModel.isTranscribing {
            liveActivity.update(phase: .thinking)
            return
        }
        switch state {
        case .idle: liveActivity.keepAlive()
        case .listening: liveActivity.start()
        case .thinking: liveActivity.update(phase: .thinking, snippet: viewModel.islandSnippet)
        case .speaking:
            guard playback.isSpeaking else { return }
            liveActivity.update(phase: playback.isPreparingSpeech ? .thinking : .speaking,
                                snippet: viewModel.islandSnippet)
        }
    }

    // Sample once per interval instead of writing every token or audio-buffer update.
    @MainActor
    private func sampleAppVoice() async {
        while !Task.isCancelled && viewModel.conversationState != .idle {
            do { try await Task.sleep(for: .milliseconds(1200)) } catch { return }
            guard !Task.isCancelled, !IslandVoiceTurn.shared.isRunning, !viewModel.isTranscribing,
                  liveActivity.hasActiveIsland else { continue }
            switch viewModel.conversationState {
            case .listening:
                liveActivity.updateAppVoice(.listening, snippet: viewModel.islandSnippet, level: playback.inputLevel)
            case .thinking:
                liveActivity.updateAppVoice(.thinking, snippet: viewModel.islandSnippet, level: nil)
            case .speaking:
                guard playback.isSpeaking, !playback.isPreparingSpeech else { continue }
                liveActivity.updateAppVoice(.speaking, snippet: viewModel.islandSnippet, level: playback.measuredOutputLevel)
            case .idle: return
            }
        }
    }

    private func handlePendingShortcut() {
        // Home only exists after the existing authentication/demo/subscription gate.
        guard let action = MaxShortcutRequest.takePending(
            canEnterHome: !authService.isRestoringSession && !authService.isUpgradingDemo &&
                !authService.isDemoExpired && authService.currentUser?.allowsAccess(
                hasSubscription: StoreKitService.shared.isSubscribed, at: Date()) == true,
            isActive: scenePhase == .active
        ) else { return }
        showProfile = false
        showCompanion = false
        showHistory = false
        showCamera = false
        composerFocused = false
        if action == .camera {
            if !showVisualIntelligence { openVisualIntelligence() }
            return
        }
        showVisualIntelligence = false
        if action == .type {
            IslandVoiceTurn.shared.cancel()
            openTextEntry()
            viewModel.continueFromIsland()
            return
        }
        if case .brain(let id) = action {
            IslandVoiceTurn.shared.cancel()
            viewModel.brainVisit = BrainHost.take(id, scope: StorageService.shared.accountScope)
            if viewModel.brainVisit == nil { islandNotice = "This review expired. Open Max Brain and try again." }
            return
        }
        if case .reply(let id) = action {
            privateReply = IslandVoiceTurn.shared.readReply(id, scope: StorageService.shared.accountScope)
            if privateReply == nil { islandNotice = "That reply has expired." }
            return
        }
        if action == .islandTalk {
            guard !directVoice, !IslandVoiceTurn.shared.isRunning, viewModel.conversationState == .idle else { return }
            directVoice = true
            let scope = StorageService.shared.accountScope
            Task { @MainActor in
                defer { directVoice = false }
                guard scenePhase == .active, StorageService.shared.accountScope == scope else { return }
                do { try await IslandVoiceTurn.shared.activate(direct: true) }
                catch is IslandVoiceTurn.ForegroundNeeded {
                    guard scenePhase == .active, StorageService.shared.accountScope == scope else { return }
                    viewModel.activateVoice()
                } catch is CancellationError {} catch {
                    if StorageService.shared.accountScope == scope { islandNotice = error.localizedDescription }
                }
            }
            return
        }
        if action == .inbox {
            IslandVoiceTurn.shared.cancel()
            openEmailBrief()
            return
        }
        if action == .day || action == .commitments {
            IslandVoiceTurn.shared.cancel()
            islandDay = action == .day
            islandPromises = action == .commitments
            return
        }
        if case .email(let id) = action {
            IslandVoiceTurn.shared.cancel()
            liveActivity.clearDraft(id)
            islandMail = IslandMailSession.shared.review(id, scope: StorageService.shared.accountScope)
            if islandMail == nil { islandNotice = "The email draft expired. Ask Max to draft it again." }
            return
        }
        if case .call(let id) = action {
            IslandVoiceTurn.shared.cancel()
            if let target = IslandVoiceTurn.shared.takeCall(id: id, scope: StorageService.shared.accountScope) {
                viewModel.phoneCallTarget = target
            } else {
                islandCallError = "This call request expired. Ask Max to call again."
            }
            return
        }
        let result = liveActivity.startPersistentSession()
        if action == .saveThought {
            openThoughtRecording()
        } else if action == .voice {
            viewModel.activateVoice()
        } else {
            switch result {
            case .started, .resumed: break
            case .disabled:
                islandNotice = "Allow Live Activities for Max in iPhone settings, then run Start Max Island again."
            case .failed:
                islandNotice = "iOS couldn't start Max's Live Activity. Try again while Max is open."
            }
        }
    }

    // MARK: - Trial Banner

    private var trialBanner: some View {
        let days = authService.demoTrialDaysRemaining
        let urgent = days <= 2
        return HStack(spacing: 8) {
            Image(systemName: urgent ? "exclamationmark.triangle.fill" : "clock.fill")
                .font(.system(size: 12, weight: .semibold))
            Text(days == 0
                 ? "Your free trial has ended"
                 : days == 1
                 ? "1 day left in your free trial"
                 : "\(days) days left in your free trial")
                .font(.system(size: 13, weight: .medium))
            Spacer()
            Button {
                authService.beginDemoUpgrade()
            } label: {
                Text("Continue with Apple")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(urgent ? Color.red : Color(hex: "#315E73"),
                                in: Capsule())
            }
        }
        .foregroundStyle(urgent ? Color.red : Color(hex: "#315E73"))
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(
            (urgent ? Color.red : Color(hex: "#315E73")).opacity(0.08)
        )
    }

    // MARK: - Top Bar

    private var topBar: some View {
        HStack {
            pencilMenu

            Spacer()
            MaxJourneyLogo(width: 44)
                .accessibilityLabel("Max")
            Spacer()

            Button { viewModel.endConversation(); composerFocused = false; showProfile = true } label: {
                Image(systemName: "person.crop.circle")
                    .font(.system(size: 18, weight: .regular))
                    .frame(width: 44, height: 44)
                    .glassCard(cornerRadius: 22, interactive: true)
            }
            .accessibilityLabel("Your space and settings")
        }
        .buttonStyle(.plain)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 22)
        .padding(.top, 10)
        .padding(.bottom, 8)
    }

    private var pencilMenu: some View {
        Menu {
            Button("Family & Friends", systemImage: "person.2") {
                viewModel.endConversation()
                composerFocused = false
                showContactPicker = true
            }
            Button("Record", systemImage: "waveform", action: openThoughtRecording)
            alarmMenuButton
            Button("Daily Reflection", systemImage: "moon.circle") {
                viewModel.endConversation()
                composerFocused = false
                quickNoteTitle = "Daily Reflection"
                quickSaveKind = .note
            }
            Button("Report a response", systemImage: "flag", action: openReport)
            Button("Attach a photo", systemImage: "photo") { showImageSources = true }
            Button("Project Resume", systemImage: "arrow.uturn.right", action: openProjectResume)
            Button("Save a thought", systemImage: "mic.badge.plus") { openPromptDraft("Remember this: ") }
            Button("Email Brief", systemImage: "envelope", action: openEmailBrief)
            Menu("Rides, flights and food", systemImage: "airplane") {
                Button("Plan a ride", systemImage: "car") { openPromptDraft("Help me plan a ride from ") }
                Button("Plan a flight", systemImage: "airplane") { openPromptDraft("Help me plan a flight from ") }
                Button("Find food nearby", systemImage: "fork.knife") { openPromptDraft("Suggest places to eat near ") }
            }
            Button("Conversation history", systemImage: "clock.arrow.circlepath", action: openHistory)
            Button("New Chat", systemImage: "square.and.pencil", action: startNewChat)
        } label: {
            Image(systemName: "square.and.pencil")
                .font(.system(size: 18, weight: .regular))
                .frame(width: 44, height: 44)
                .glassCard(cornerRadius: 22, interactive: true)
        }
        .accessibilityLabel("Quick actions")
        .accessibilityHint("Opens the pencil menu")
    }

    private func startNewChat() {
        pendingImage = nil
        showProfile = false
        isTyping = false
        composerFocused = false
        viewModel.startNewChat()
    }

    private func openHistory() {
        viewModel.endConversation()
        composerFocused = false
        showHistory = true
    }

    private func openEmailBrief() {
        viewModel.endConversation()
        composerFocused = false
        showEmailBrief = true
    }

    private func openProjectResume() {
        viewModel.endConversation()
        composerFocused = false
        showProjectResume = true
    }

    private func openReport() {
        viewModel.endConversation()
        composerFocused = false
        showReport = true
    }

    private func openPromptDraft(_ prompt: String) {
        openTextEntry()
        if viewModel.inputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            viewModel.inputText = prompt
        }
    }

    // MARK: - Transcript

    private var transcriptArea: some View {
        GeometryReader { geometry in
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 2) {
                        if viewModel.messages.isEmpty {
                            emptyState(availableHeight: geometry.size.height)
                                .frame(minHeight: max(0, geometry.size.height - 24))
                                .id("empty")
                        } else {
                            ForEach(viewModel.messages) { msg in
                                VStack(alignment: .leading, spacing: 4) {
                                    TranscriptBubble(message: msg, isStreaming: msg.isStreaming)
                                    if let destination = viewModel.handoffURL(for: msg) {
                                        Link(destination: destination) {
                                            Label(destination == ToolCard.rideURL ? "Open Uber" : "Open in Apple Maps",
                                                  systemImage: destination == ToolCard.rideURL ? "car.fill" : "map")
                                                .font(.callout.weight(.semibold))
                                                .frame(minHeight: 44)
                                        }
                                        .padding(.horizontal, 20)
                                    }
                                    if let credit = msg.weatherCredit { WeatherCreditLink(credit: credit).padding(.horizontal, 20) }
                                    meetingLinks(for: msg)
                                    if viewModel.relatedOffer?.messageID == msg.id {
                                        HStack {
                                            Button("Review related memory", systemImage: "point.3.connected.trianglepath.dotted") {
                                                viewModel.openRelatedMemory()
                                            }
                                            Button("Dismiss", role: .cancel) { viewModel.dismissRelatedMemory() }
                                        }
                                        .font(.caption)
                                        .padding(.horizontal, 20)
                                    }
                                    ForEach(msg.memoryReferences ?? [], id: \.self) { id in
                                        if let fact = StorageService.shared.recallFacts().first(where: { $0.id == id }) {
                                            Button {
                                                inspectedMemory = MemoryLink(id: id)
                                            } label: {
                                                Label("Memory consulted: \(fact.key) · \(fact.scopeLabel)", systemImage: "brain")
                                                    .font(.caption)
                                            }
                                            .padding(.horizontal, 20)
                                        }
                                    }
                                }
                                .id(msg.id)
                            }
                        }
                    }
                    .padding(.vertical, 12)
                }
                .onChange(of: viewModel.messages.count) { _, _ in
                    if let last = viewModel.messages.last {
                        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.25)) { proxy.scrollTo(last.id, anchor: .bottom) }
                    }
                }
                .onChange(of: viewModel.streamingText) { _, _ in
                    if let last = viewModel.messages.last { proxy.scrollTo(last.id, anchor: .bottom) }
                }
            }
        }
    }

    private func meetingLinks(for message: Message) -> some View {
        let ids = message.lifeMemoryReference.map { [$0] } ?? message.followUpMeetingReferences ?? []
        return ForEach(ids, id: \.self) { id in
            if let meeting = StorageService.shared.loadLifeEvents().first(where: { $0.id == id }) {
                Button {
                    inspectedLifeMemory = MemoryLink(id: id, account: StorageService.shared.accountScope)
                } label: {
                    Label("Open saved meeting: \(meeting.title)", systemImage: "person.crop.rectangle")
                        .font(.caption)
                }
                .padding(.horizontal, 20)
            }
        }
    }

    private func emptyState(availableHeight: CGFloat) -> some View {
        let compact = availableHeight < 420 || dynamicTypeSize.isAccessibilitySize
        return VStack(spacing: 18) {
            Spacer(minLength: 16)
            if !compact {
                Text("A LITTLE SPACE FOR YOUR DAY")
                    .font(.caption2.weight(.semibold))
                    .tracking(2)
                    .foregroundStyle(.secondary)
            }
            Text("Make room for\nwhat matters.")
                .font(.system(compact ? .title : .largeTitle, design: .rounded).weight(.medium))
                .tracking(-1)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            Text("A thought, a plan, a little help.\nStart wherever you are.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            if !compact && !viewModel.isDictating && viewModel.inputText.isEmpty {
                HStack(spacing: 10) {
                    draftSuggestion("Plan my day", icon: "sun.horizon")
                    draftSuggestion("Write a thought", icon: "square.and.pencil")
                }.padding(.top, 10)
            }
            Spacer(minLength: 16)
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 24)
        .padding(.vertical, 12)
    }

    private func draftSuggestion(_ title: String, icon: String) -> some View {
        Button {
            viewModel.inputText = title == "Write a thought" ? "Remember this: " : "Help me plan my day. "
            isTyping = true
            composerFocused = true
        } label: {
            Label(title, systemImage: icon)
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 14)
                .frame(minHeight: 44)
                .glassCard(cornerRadius: 23, interactive: true)
        }
        .buttonStyle(.plain)
        .disabled(viewModel.conversationState != .idle || viewModel.isTranscribing)
        .accessibilityHint("Start an editable message")
    }

    // MARK: - Bottom Dock (liquid glass)

    @ViewBuilder private var bottomDock: some View {
        if viewModel.isDictating {
            VoiceToTextPanel(
                transcript: viewModel.liveTranscript,
                isPreparing: viewModel.conversationState != .listening && !viewModel.isTranscribing,
                isFinishing: viewModel.isTranscribing,
                onCancel: viewModel.endConversation,
                onDone: viewModel.handleMicTap
            )
        } else {
            regularDock
        }
    }

    private var regularDock: some View {
        VStack(spacing: 8) {
            if voiceTurnActive {
                statusPill.transition(.opacity)
                if viewModel.conversationState == .listening, !viewModel.liveTranscript.isEmpty {
                    ScrollView {
                        Text(viewModel.liveTranscript)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .textSelection(.enabled)
                    }
                    .frame(maxHeight: 94)
                    .padding(.horizontal, 12)
                    .accessibilityLabel("Live transcription")
                }
            } else if !isTyping && !composerFocused {
                Text("Tap the orb to talk")
                    .font(.caption).foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            if voiceTurnActive || (!isTyping && !composerFocused) {
                orbDock
                if viewModel.conversationState == .idle, let account = authService.currentUser?.storageScope {
                    NextUpCard(account: account)
                }
            }
            if !voiceTurnActive { textComposer }
        }
        .buttonStyle(.plain)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.24), value: viewModel.conversationState)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.24), value: isTyping)
    }

    private var voiceTurnActive: Bool {
        viewModel.conversationState != .idle || viewModel.isTranscribing || viewModel.startingVoice
    }

    private var orbDock: some View {
        HStack(spacing: 12) {
            conversationActions
                .glassCard(cornerRadius: 22, interactive: true)
            Spacer(minLength: 0)
            if voiceTurnActive {
                orbButton
            } else {
                orbButton
                    .contextMenu { voiceActions }
                    .accessibilityActions { voiceActions }
            }
            Spacer(minLength: 0)
            Button(action: openVisualIntelligence) {
                Image(systemName: "viewfinder")
                    .font(.system(size: 21, weight: .medium))
                    .foregroundStyle(Color(hex: "#315E73"))
                    .frame(width: 44, height: 44)
                    .glassCard(cornerRadius: 22, interactive: true)
            }
            .accessibilityLabel("Visual Intelligence")
            .accessibilityHint("Open Max’s camera")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 4)
    }

    private func openVisualIntelligence() {
        viewModel.endConversation()
        composerFocused = false
        showVisualIntelligence = true
    }

    private var orbButton: some View {
        Button(action: viewModel.handleOrbTap) {
            OrbView(state: viewModel.orbState(isPlayingSpeech: playback.isSpeaking && !playback.isPreparingSpeech),
                    size: voiceTurnActive || dynamicTypeSize.isAccessibilitySize ? 64 : 84)
                .contentShape(Circle())
        }
        .accessibilityLabel(viewModel.orbAccessibilityLabel)
        .accessibilityHint(viewModel.orbAccessibilityHint)
    }

    @ViewBuilder private var voiceActions: some View {
        Button("Talk to Max", systemImage: "waveform") {
            composerFocused = false
            viewModel.activateVoice()
        }
        Button("Dictate a message", systemImage: "text.bubble") {
            composerFocused = false
            viewModel.handleMicTap()
        }
    }

    @ViewBuilder private var alarmMenuButton: some View {
        if #available(iOS 26.0, *), !ProcessInfo.processInfo.isiOSAppOnMac {
            Button("Alarms", systemImage: "alarm") {
                viewModel.endConversation()
                composerFocused = false
                showAlarms = true
            }
            .disabled(thoughtScope == nil)
        }
    }

    private var conversationActions: some View {
        Menu {
            Section("Conversation") {
                Button("Type a message", systemImage: "keyboard", action: openTextEntry)
                if !voiceTurnActive { voiceActions }
                Button("New conversation", systemImage: "square.and.pencil", action: startNewChat)
                Button("Conversation history", systemImage: "clock.arrow.circlepath", action: openHistory)
            }
            Section("Your day") {
                Button("Plan your day", systemImage: "square.grid.2x2") {
                    viewModel.endConversation()
                    showCompanion = true
                }
                Button("Morning briefing", systemImage: "sun.horizon") { viewModel.startMorningBriefing() }
                alarmMenuButton
                Button("Email Brief", systemImage: "envelope", action: openEmailBrief)
            }
            Section("Capture and remember") {
                Button("Save a thought", systemImage: "mic.badge.plus", action: openThoughtRecording)
                Button("Thoughts", systemImage: "waveform") {
                    viewModel.endConversation()
                    if !showThoughtsDock { showThoughts = true }
                }
                Button("Dictate a memory", systemImage: "brain") { viewModel.startThoughtCapture() }
                Menu("Save", systemImage: "square.and.arrow.down") {
                    ForEach(VisualSaveKind.allCases) { kind in
                        Button(kind.title) {
                            viewModel.endConversation()
                            composerFocused = false
                            quickNoteTitle = nil
                            quickSaveKind = kind
                        }
                    }
                }
                Button("Project Resume", systemImage: "arrow.uturn.right", action: openProjectResume)
            }
            Section("Photos and support") {
                Button("Visual Intelligence", systemImage: "viewfinder", action: openVisualIntelligence)
                Button("Attach a photo", systemImage: "photo") { showImageSources = true }
                Button("Report a response", systemImage: "flag", action: openReport)
            }
        } label: {
            Image(systemName: "plus")
                .font(.system(size: 20, weight: .regular))
                .foregroundStyle(.secondary)
                .frame(width: 44, height: 44)
        }
        .accessibilityLabel("Conversation actions")
    }

    private var textComposer: some View {
        let editing = composerFocused || isTyping
        let canSend = (!viewModel.inputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || pendingImage != nil)
            && viewModel.conversationState == .idle && !viewModel.isTranscribing
        return VStack(spacing: 8) {
            HStack(spacing: 10) {
                Button {
                    if editing {
                        composerFocused = false
                        isTyping = false
                    } else {
                        openTextEntry()
                    }
                } label: {
                    Image(systemName: editing ? "chevron.down" : "keyboard")
                        .font(.system(size: 17, weight: .medium))
                        .foregroundStyle(editing ? Color.secondary : Color(hex: "#315E73"))
                        .frame(width: 44, height: 44)
                }
                .accessibilityLabel(editing ? "Hide keyboard" : "Type to Max")
                TextField("Message Max", text: $viewModel.inputText, axis: .vertical)
                    .font(.body)
                    .lineLimit(1...4)
                    .fixedSize(horizontal: false, vertical: true)
                    .focused($composerFocused)
                    .submitLabel(.send)
                    .onSubmit { sendDraft() }
                    .disabled(viewModel.conversationState != .idle || viewModel.isTranscribing)
                    .accessibilityLabel("Message Max")
                Button { sendDraft() } label: {
                    Image(systemName: "arrow.up")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(canSend ? Color.white : Color.secondary.opacity(0.5))
                        .frame(width: 44, height: 44)
                        .background(canSend ? Color(hex: "#315E73") : Color.secondary.opacity(0.08), in: Circle())
                }
                .disabled(!canSend)
                .accessibilityLabel("Send message")
            }
            if viewModel.prefersTextReplyForDraft {
                HStack(spacing: 16) {
                    Text("Voice draft").font(.caption).foregroundStyle(.secondary)
                    if !viewModel.inputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        Button("Copy", systemImage: "document.on.document") {
                            UIPasteboard.general.string = viewModel.inputText
                        }
                        .frame(minHeight: 44)
                        ShareLink(item: viewModel.inputText) { Label("Share", systemImage: "square.and.arrow.up") }
                            .frame(minHeight: 44)
                    }
                }
                .font(.caption)
            }
        }
        .padding(.leading, 4)
        .padding(.trailing, 10)
        .padding(.vertical, 5)
        .glassCard(cornerRadius: 34, depth: .regular)
    }

    private func openThoughtRecording() {
        guard thoughtScope != nil else { return }
        composerFocused = false
        recordThoughtRequested = true
        if !showThoughtsDock { showThoughts = true }
    }

    private func openTextEntry() {
        viewModel.endConversation()
        isTyping = true
        composerFocused = true
    }

    private func sendDraft() {
        guard !voiceTurnActive, !viewModel.isDictating else { return }
        var imageData: Data? = nil
        if let image = pendingImage {
            guard viewModel.reviewCloudAIIfNeeded() else { return }
            guard let jpeg = PhotoUpload.jpeg(image) else {
                photoLoadFailed = true
                return
            }
            imageData = jpeg
        }
        guard viewModel.sendTextMessage(imageData: imageData) else { return }
        pendingImage = nil
        composerFocused = false
        isTyping = false
    }

    // MARK: - Status Pill

    private var statusPill: some View {
        HStack(spacing: 8) {
            Circle()
                .fill(statusColor)
                .frame(width: 7, height: 7)
                .shadow(color: statusColor.opacity(0.9), radius: 4)
            Text(statusText)
                .font(.caption.weight(.semibold))
                .foregroundStyle(statusColor)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 7)
        .background(
            Capsule()
                .fill(statusColor.opacity(0.10))
                .overlay(Capsule().strokeBorder(statusColor.opacity(0.25), lineWidth: 0.5))
        )
    }

    private var statusColor: Color {
        if colorScheme == .dark { return Color(hex: "#B8E3F0") }
        if viewModel.isTranscribing { return Color(hex: "#315E73") }
        switch viewModel.conversationState {
        case .idle:      return .gray
        case .listening: return Color(hex: "#315E73")
        case .thinking:  return Color(hex: "#315E73")
        case .speaking:  return Color(hex: "#315E73")
        }
    }

    private var statusText: String {
        if viewModel.startingVoice { return "Getting the microphone ready…" }
        if viewModel.isTranscribing { return "Transcribing…" }
        switch viewModel.conversationState {
        case .idle:      return "Idle"
        case .listening: return "Recording… tap to send"
        case .thinking:  return "Thinking…"
        case .speaking:
            if let fallback = playback.playbackNotice { return fallback }
            if playback.isPreparingSpeech { return "Getting Max’s voice ready…" }
            return "Max is speaking…"
        }
    }

    // MARK: - Camera Button

    private var cameraButton: some View {
        Button { showImageSources = true } label: {
            ZStack {
                Circle()
                    .fill(Color(white: 0.0).opacity(0.06))
                    .frame(width: 50, height: 50)
                    .overlay(
                        Circle().strokeBorder(Color(white: 0.0).opacity(0.12), lineWidth: 1)
                    )
                Image(systemName: "camera.fill")
                    .font(.system(size: 18, weight: .medium))
                    .foregroundStyle(Color(white: 0.30))
            }
        }
    }

    // MARK: - Image Pending Bar

    private func imagePendingBar(img: UIImage) -> some View {
        HStack(spacing: 12) {
            Image(uiImage: img)
                .resizable()
                .scaledToFill()
                .frame(width: 52, height: 52)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))

            Text("Send this image to Max?")
                .font(.subheadline)
                .foregroundStyle(.primary)

            Spacer()

            Button { withAnimation { pendingImage = nil } } label: {
                Image(systemName: "xmark.circle.fill")
                    .font(.system(size: 20))
                    .foregroundStyle(Color.secondary)
            }
            .buttonStyle(.plain)

            Button(action: sendDraft) {
                Text("Send")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(Color(hex: "#315E73"), in: Capsule())
            }
            .buttonStyle(.plain)
            .disabled(voiceTurnActive || viewModel.isDictating)
            .accessibilityLabel("Send attached photo")
        }
        .padding(12)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(Color.white.opacity(0.5), lineWidth: 1)
        )
        .shadow(color: .black.opacity(0.08), radius: 12, y: 4)
    }
}

private struct MaxPhoneNumberPicker: UIViewControllerRepresentable {
    let onSelection: (String?) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onSelection: onSelection) }

    func makeUIViewController(context: Context) -> CNContactPickerViewController {
        let picker = CNContactPickerViewController()
        picker.delegate = context.coordinator
        picker.displayedPropertyKeys = [CNContactPhoneNumbersKey]
        picker.predicateForEnablingContact = NSPredicate(format: "phoneNumbers.@count > 0")
        picker.predicateForSelectionOfProperty = NSPredicate(format: "key == %@", CNContactPhoneNumbersKey)
        return picker
    }

    func updateUIViewController(_ controller: CNContactPickerViewController, context: Context) {}

    @MainActor
    final class Coordinator: NSObject, CNContactPickerDelegate {
        let onSelection: (String?) -> Void

        init(onSelection: @escaping (String?) -> Void) { self.onSelection = onSelection }

        func contactPicker(_ picker: CNContactPickerViewController, didSelect property: CNContactProperty) {
            onSelection((property.value as? CNPhoneNumber)?.stringValue)
        }

        func contactPickerDidCancel(_ picker: CNContactPickerViewController) { onSelection(nil) }
    }
}

private struct WeatherCreditLink: View {
    let credit: WeatherCredit
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Link(destination: credit.legalURL) {
            AsyncImage(url: colorScheme == .dark ? credit.darkMarkURL : credit.lightMarkURL) { image in
                image.resizable().scaledToFit()
            } placeholder: {
                Text("Apple Weather").font(.caption)
            }
            .frame(height: 20)
        }
        .accessibilityLabel("Apple Weather data attribution")
    }
}

// MARK: - HomeViewModel

@MainActor
final class HomeViewModel: ObservableObject {
    @Published var messages: [Message] = []
    @Published var phoneCallTarget: String?
    @Published var inputText: String = ""
    @Published var conversationState: ConversationState = .idle
    @Published var streamingText: String = ""
    @Published var isTranscribing: Bool = false
    @Published private(set) var isDictating = false
    @Published private(set) var startingVoice = false
    @Published private(set) var liveTranscript = ""
    @Published private(set) var prefersTextReplyForDraft = false
    @Published var dictationError: String?
    @Published var showAIPrivacy = false
    struct ThoughtDraft: Identifiable {
        let id = UUID()
        let account: String
        let text: String
        let notice: String?
    }
    @Published var thoughtDraft: ThoughtDraft?
    @Published var brainVisit: BrainVisit?
    @Published var commitmentReview: CommitmentReview?
    @Published var connectedRequest: ConnectedMemoryRequest?
    struct RelatedOffer {
        let scope: String
        let sourceID: String
        let messageID: String
    }
    @Published private(set) var relatedOffer: RelatedOffer?
    private var lastMemoryOffer: Date?
    private var capturingThought = false
    private var islandVoiceReply = ""
    private var shareAppVoiceStream = false

    // Private recall, draft dictation, typed messages and images never become
    // an Island transcript. Opt-in is checked again at publication time.
    var islandSnippet: String {
        guard LiveActivityService.showsVoiceText, !capturingThought, !isDictating,
              loadedScope == storage.accountScope else { return "" }
        let text: String
        switch conversationState {
        case .listening: text = liveTranscript
        case .thinking: text = shareAppVoiceStream ? streamingText : ""
        case .speaking: text = islandVoiceReply
        case .idle: return ""
        }
        return IslandMailSession.shared.hidesInput(text) ? "" : text
    }

    private let storage = StorageService.shared
    private let claude: any ReplyStreaming
    private let voice: any ReplyPlaying
    private let capture: any VoiceCapturing
    private let isForeground: @MainActor () -> Bool
    private let signaturePreviewEnabled: Bool
    private var voiceSubscriptions = Set<AnyCancellable>()
    private var voiceInputTask: Task<Void, Never>?
    private var dictationBaseDraft = ""
    private var dictationScope: String?

    private var streamTask: Task<Void, Never>?
    private var speechCompletionTask: Task<Void, Never>?
    private var turnID = UUID()
    private var continuousActive = false
    private var loadedScope: String?
    private var streamingMessageId: String? = nil
    private var currentConversationId: String = UUID().uuidString
    private var conversationStartedAt: Date = Date()

    init(capture: (any VoiceCapturing)? = nil, playback: (any ReplyPlaying)? = nil,
         replies: (any ReplyStreaming)? = nil,
         isForeground: @escaping @MainActor () -> Bool = { UIApplication.shared.applicationState == .active },
         signaturePreviewEnabled: Bool? = nil) {
        self.isForeground = isForeground
        self.signaturePreviewEnabled = signaturePreviewEnabled ?? SignatureSpeech.enabled
        self.claude = replies ?? ClaudeService.shared
        self.voice = playback ?? VoiceService.shared
        let capture = capture ?? VoiceService.shared
        self.capture = capture
        capture.transcriptUpdates.sink { [weak self] text in
            guard let self else { return }
            let scope = self.isDictating ? self.dictationScope : self.loadedScope
            guard scope == self.storage.accountScope,
                  self.isDictating || self.conversationState == .listening else { return }
            self.liveTranscript = text
        }.store(in: &voiceSubscriptions)
        capture.recordingUpdates.sink { [weak self] recording in
            guard let self, !recording, !self.isTranscribing, self.conversationState == .listening else { return }
            if self.isDictating {
                self.completeDictation(self.capture.currentTranscript, expectedTurn: self.turnID, scope: self.dictationScope)
            } else {
                // An interruption ends the listening turn without sending partial speech.
                self.continuousActive = false
                self.liveTranscript = ""
                self.conversationState = .idle
            }
        }.store(in: &voiceSubscriptions)
    }

    func orbState(isPlayingSpeech: Bool) -> OrbState {
        if startingVoice || isTranscribing { return .thinking }
        switch conversationState {
        case .idle:      return .idle
        case .listening: return .listening
        case .thinking:  return .thinking
        case .speaking:  return isPlayingSpeech ? .speaking : .thinking
        }
    }

    var orbAccessibilityLabel: String {
        if startingVoice || isTranscribing { return "Cancel voice input" }
        switch conversationState {
        case .idle: return "Hear Max"
        case .listening: return "Send voice message"
        case .thinking: return "Stop response"
        case .speaking: return "Stop Max speaking"
        }
    }

    var orbAccessibilityHint: String {
        if isDictating { return "Finish dictation and review your message before sending" }
        return conversationState == .idle && !startingVoice && !isTranscribing ? "Tap to hear Max. Voice options are also in Conversation actions." : ""
    }

    private var islandHandoffAt: Date?
    // Keep the coordinate-bearing URL out of persisted and synced chat data.
    private var handoff: (scope: String, messageID: String, url: URL)?

    func handoffURL(for message: Message) -> URL? {
        guard let handoff, handoff.scope == storage.accountScope,
              message.id == handoff.messageID else { return nil }
        return handoff.url
    }

    func continueFromIsland() {
        islandHandoffAt = IslandVoiceTurn.shared.context(for: storage.accountScope).isEmpty ? nil : .now
    }

    func loadMessages() {
        if loadedScope != storage.accountScope {
            handoff = nil
            islandHandoffAt = nil
            connectedRequest = nil
            relatedOffer = nil
            lastMemoryOffer = nil
            inputText = ""
            prefersTextReplyForDraft = false
            currentConversationId = UUID().uuidString
            conversationStartedAt = Date()
        }
        loadedScope = storage.accountScope
        messages = storage.loadMessages()
        if let id = storage.activeConversationID {
            currentConversationId = id
            conversationStartedAt = storage.loadConversations().first { $0.id == id }?.startedAt ?? messages.first?.timestamp ?? .now
        }
    }

    func clearHistory() {
        handoff = nil
        islandHandoffAt = nil
        endConversation()
        storage.clearMessages()
        messages = []
    }

    func startNewChat() {
        archiveCurrentConversation()
        clearHistory()
        inputText = ""
        prefersTextReplyForDraft = false
        currentConversationId = UUID().uuidString
        conversationStartedAt = Date()
    }

    func continueConversation(id: String, scope: String) -> Bool {
        guard loadedScope == scope, storage.accountScope == scope,
              let selected = storage.loadConversations().first(where: { $0.id == id }) else { return false }
        endConversation()
        islandHandoffAt = nil
        archiveCurrentConversation()
        inputText = ""
        prefersTextReplyForDraft = false
        currentConversationId = selected.id
        conversationStartedAt = selected.startedAt
        messages = selected.messages
        storage.saveActiveConversationID(selected.id)
        storage.saveMessages(messages)
        return true
    }

    private func pushToWidget(_ text: String) {
        let clean = ReplyText.display(text)
        guard !clean.isEmpty else { return }
        let def = UserDefaults(suiteName: "group.com.gindausd.max")
        def?.set(clean, forKey: "max:widget_last_message")
        def?.set(Date(), forKey: "max:widget_last_message_time")
        WidgetCenter.shared.reloadAllTimelines()
    }

    private func archiveCurrentConversation() {
        guard loadedScope == storage.accountScope else { return }
        let saveable = messages.filter { !$0.isStreaming && !$0.content.isEmpty }
        guard !saveable.isEmpty else { return }
        let firstUserText = saveable.first(where: { $0.role == "user" })?.content ?? "Conversation"
        let title = String(firstUserText.prefix(70))
        let conv = Conversation(
            id: currentConversationId,
            title: title,
            messages: saveable,
            startedAt: conversationStartedAt,
            updatedAt: Date()
        )
        storage.saveConversation(conv)
        storage.saveActiveConversationID(currentConversationId)
    }

    func reviewCloudAIIfNeeded() -> Bool {
        guard storage.allowsCloudAI(scope: storage.accountScope) else {
            showAIPrivacy = true
            return false
        }
        return true
    }

    @discardableResult
    func sendTextMessage(imageData: Data? = nil) -> Bool {
        let text = inputText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty || imageData != nil, conversationState == .idle, !isDictating, !isTranscribing, !startingVoice else { return false }
        if imageData == nil, let request = BrainHost.resolve(text, scope: storage.accountScope) {
            inputText = ""
            prefersTextReplyForDraft = false
            brainVisit = BrainVisit(scope: storage.accountScope, command: request)
            return true
        }
        let local = imageData == nil && isLocalRequest(text)
        guard local || reviewCloudAIIfNeeded() else { return false }
        let allowSpeech = !prefersTextReplyForDraft
        inputText = ""
        prefersTextReplyForDraft = false
        let displayText = text.isEmpty ? "What do you see in this image?" : text
        addUserMessage(displayText, includesImage: imageData != nil)
        streamResponse(userText: displayText, imageData: imageData, allowSpeech: allowSpeech)
        return true
    }

    func handleMicTap() {
        if isDictating {
            if conversationState == .listening && !isTranscribing { finishDictation() }
            return
        }
        switch conversationState {
        case .idle:                startDictation()
        case .listening:           stopListening()
        case .thinking, .speaking: stopSpeaking()
        }
    }

    func handleVoiceTap() {
        if startingVoice || isTranscribing {
            endConversation()
            return
        }
        switch conversationState {
        case .idle: activateVoice()
        case .listening: stopListening()
        case .thinking, .speaking: endConversation()
        }
    }

    func handleOrbTap() {
        if isDictating { handleMicTap(); return }
        if usesSignatureVoice && continuousActive && conversationState == .speaking {
            interruptToListen()
            return
        }
        guard conversationState == .idle, !startingVoice, !isTranscribing else {
            handleVoiceTap()
            return
        }
        continuousActive = false
        turnID = UUID()
        let reply = messages.last(where: { $0.role == "assistant" && !$0.isStreaming && !$0.content.isEmpty && !$0.content.hasPrefix("⚠️") && !$0.content.hasPrefix("Error:") })
        guard reply?.isPrivateRecall != true else { return }
        playSpeech(reply?.content ?? "Hi, I'm Max. I'm here. What's on your mind?")
    }

    var usesSignatureVoice: Bool {
        signaturePreviewEnabled && storage.loadSettings().voiceProvider == SignatureSpeech.provider
    }

    private func interruptToListen() {
        guard conversationState == .speaking, continuousActive, isForeground() else { return }
        speechCompletionTask?.cancel()
        voice.stopSpeaking()
        conversationState = .idle
        startListening()
    }

    private func playSpeech(_ text: String, continueListening: Bool = false, shareReply: Bool = false) {
        islandVoiceReply = shareReply && LiveActivityService.showsVoiceText
            ? String(ReplyText.display(text).unicodeScalars.prefix(160)) : ""
        speechCompletionTask?.cancel()
        let speechID = turnID
        let speechScope = storage.accountScope
        let interrupt: (@MainActor () -> Void)?
        if usesSignatureVoice && continueListening && continuousActive {
            interrupt = { [weak self] in self?.interruptToListen() }
        } else { interrupt = nil }
        voice.speak(text, preferredVoice: storage.loadSettings().preferredVoice, island: false,
                    onSpokenInterruption: interrupt)
        guard voice.isSpeaking else { conversationState = .idle; return }
        conversationState = .speaking
        speechCompletionTask = Task { [weak self] in
            guard let self else { return }
            while self.voice.isSpeaking {
                do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
            }
            guard self.turnID == speechID, self.storage.accountScope == speechScope, !Task.isCancelled else { return }
            self.islandVoiceReply = ""
            self.conversationState = .idle
            if continueListening, self.continuousActive, !self.usesSignatureVoice || self.voice.playbackNotice == nil,
               self.isForeground() { self.startListening() }
        }
    }

    func activateVoice() {
        guard conversationState == .idle, !isTranscribing, !isDictating else { return }
        startListening(autoFinish: true)
    }

    func sendPlacesQuery() {
        guard conversationState == .idle, !isDictating, !startingVoice, !isTranscribing else { return }
        guard reviewCloudAIIfNeeded() else { return }
        let query = "What interesting places are near me right now?"
        addUserMessage(query)
        streamResponse(userText: query, imageData: nil)
    }

    func startMorningBriefing() {
        guard conversationState == .idle, !isDictating, !startingVoice, !isTranscribing else { return }
        conversationState = .thinking
        let briefingID = UUID(); turnID = briefingID
        let scope = storage.accountScope
        streamTask = Task {
            let snapshot = await BriefingService.shared.snapshot()
            guard turnID == briefingID, !Task.isCancelled, storage.accountScope == scope else { return }
            conversationState = .idle
            LiveActivityService.shared.showToolCard(.init(kind: .briefing, line1: "Briefing ready",
                line2: "Read in Max", iconName: "sunrise.fill"))
            addUserMessage("Give me my daily briefing.")
            var reply = Message(role: "assistant", content: snapshot.text)
            reply.weatherCredit = snapshot.credit
            if let index = messages.indices.last { appendPrivateMemoryReply(reply, userIndex: index) }
            if storage.loadSettings().voiceEnabled { playSpeech(snapshot.spoken) }
        }
    }

    func startThoughtCapture() {
        guard conversationState == .idle, !startingVoice, !isDictating, !isTranscribing, thoughtDraft == nil else { return }
        guard storage.usesSavedMemory else {
            dictationError = "Saved Memory is paused. Turn it on in Your Space → Memory to save a thought."
            return
        }
        capturingThought = true
        startDictation()
    }

    func endConversation() {
        phoneCallTarget = nil
        islandVoiceReply = ""
        shareAppVoiceStream = false
        capturingThought = false
        thoughtDraft = nil
        brainVisit = nil
        commitmentReview = nil
        FactApproval.shared.cancel()
        LifeMemoryApproval.shared.cancel()
        ReminderApprovalService.shared.cancel()
        continuousActive = false
        turnID = UUID()
        voiceInputTask?.cancel(); voiceInputTask = nil
        startingVoice = false
        isDictating = false
        liveTranscript = ""
        dictationScope = nil
        streamTask?.cancel(); streamTask = nil
        speechCompletionTask?.cancel(); speechCompletionTask = nil
        conversationState = .idle
        voice.stopSpeaking(); capture.stopRecording()
        isTranscribing = false
        streamingText = ""
        messages.removeAll { $0.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        for index in messages.indices { messages[index].isStreaming = false }
        streamingMessageId = nil
        if loadedScope == storage.accountScope { storage.saveMessages(messages) }
    }

    private func startDictation() {
        guard !startingVoice, !isTranscribing else { return }
        continuousActive = false
        capture.onUtteranceEnd = nil
        capture.onRecordingLimit = { [weak self] in
            guard let self, self.isDictating, !self.isTranscribing else { return }
            self.finishDictation()
        }
        dictationError = nil
        dictationBaseDraft = inputText
        dictationScope = storage.accountScope
        liveTranscript = ""
        isDictating = true
        startingVoice = true
        let activationID = UUID(); turnID = activationID
        let scope = storage.accountScope
        voiceInputTask = Task { [weak self] in
            guard let self else { return }
            defer { if self.turnID == activationID { self.startingVoice = false } }
            do {
                try await self.capture.startRecording()
                guard self.turnID == activationID, self.storage.accountScope == scope, !Task.isCancelled else { return }
                self.conversationState = .listening
            } catch {
                guard self.turnID == activationID, self.storage.accountScope == scope, !(error is CancellationError) else { return }
                self.isDictating = false
                self.liveTranscript = ""
                self.dictationScope = nil
                self.capturingThought = false
                self.dictationError = error.localizedDescription
            }
        }
    }

    private func finishDictation() {
        isTranscribing = true
        let finishingID = turnID
        let scope = dictationScope
        voiceInputTask = Task { [weak self] in
            guard let self else { return }
            let result = await self.capture.stopAndTranscribe()
            guard !Task.isCancelled else { return }
            self.completeDictation(result, expectedTurn: finishingID, scope: scope)
        }
    }

    private func completeDictation(_ result: String?, expectedTurn: UUID, scope: String?) {
        guard isDictating, turnID == expectedTurn else { return }
        isDictating = false
        isTranscribing = false
        conversationState = .idle
        liveTranscript = ""
        dictationScope = nil
        let isThought = capturingThought
        capturingThought = false
        guard scope == storage.accountScope else { inputText = ""; prefersTextReplyForDraft = false; return }
        let text = result?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !text.isEmpty else { dictationError = "Couldn't catch that. Your draft is still here — try again."; return }
        if isThought {
            thoughtDraft = ThoughtDraft(account: storage.accountScope, text: text, notice: capture.transcriptionNotice)
            return
        }
        inputText = dictationBaseDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        inputText += (inputText.isEmpty ? "" : " ") + text
        prefersTextReplyForDraft = true
        dictationError = capture.transcriptionNotice
    }

    private func startListening(autoFinish: Bool = false) {
        guard !startingVoice, !isTranscribing else { return }
        liveTranscript = ""
        startingVoice = true
        dictationError = nil
        let activationID = UUID()
        turnID = activationID
        let scope = storage.accountScope
        voiceInputTask = Task {
            defer { if turnID == activationID { startingVoice = false } }
            do {
                continuousActive = storage.loadSettings().continuousConversation ?? false
                capture.onUtteranceEnd = { [weak self] in
                    guard let self, self.turnID == activationID, self.conversationState == .listening,
                          !self.isTranscribing, autoFinish || self.continuousActive else { return }
                    self.stopListening()
                }
                capture.onRecordingLimit = { [weak self] in self?.stopListening() }
                try await capture.startRecording()
                guard turnID == activationID, storage.accountScope == scope, !Task.isCancelled else { return }
                conversationState = .listening
                if UIApplication.shared.applicationState == .active {
                    UIImpactFeedbackGenerator(style: .soft).impactOccurred()
                }
            } catch {
                guard turnID == activationID, storage.accountScope == scope, !(error is CancellationError) else { return }
                continuousActive = false
                dictationError = error.localizedDescription
            }
        }
    }

    private func stopListening() {
        guard conversationState == .listening, !isDictating else { return }
        isTranscribing = true
        conversationState = .idle
        let listeningID = turnID
        let scope = storage.accountScope
        voiceInputTask = Task {
            let transcription = await capture.stopAndTranscribe()
            guard turnID == listeningID, storage.accountScope == scope, !Task.isCancelled else { return }
            isTranscribing = false
            liveTranscript = ""
            guard let transcription, !transcription.isEmpty else {
                addSystemError("Couldn't catch that — please try again.")
                return
            }
            if let notice = capture.transcriptionNotice {
                // A fallback or limited recording always gets a review step.
                continuousActive = false
                inputText += (inputText.isEmpty ? "" : " ") + transcription
                prefersTextReplyForDraft = true
                dictationError = notice
                return
            }
            if let request = BrainHost.resolve(transcription, scope: scope) {
                continuousActive = false
                brainVisit = BrainVisit(scope: scope, command: request)
                return
            }
            guard isLocalRequest(transcription) || reviewCloudAIIfNeeded() else {
                continuousActive = false
                inputText += (inputText.isEmpty ? "" : " ") + transcription
                prefersTextReplyForDraft = true
                return
            }
            addUserMessage(transcription)
            streamResponse(userText: transcription, imageData: nil, spoken: true)
        }
    }

    private func stopSpeaking() { endConversation() }

    private func addUserMessage(_ text: String, includesImage: Bool = false) {
        var msg = Message(role: "user", content: text)
        if !includesImage, ToolsService.navigationDestination(in: text) != nil { msg.isPrivateRecall = true }
        messages.append(msg)
        storage.saveMessages(messages)
    }

    private func addSystemError(_ text: String) {
        let msg = Message(role: "assistant", content: "⚠️ \(text)")
        messages.append(msg)
        storage.saveMessages(messages)
    }

    private func respondToFollowUps(_ question: String) -> Bool {
        guard let person = FollowUps.requestedPerson(question),
              let current = messages.indices.last, messages[current].role == "user" else { return false }
        let enabled = storage.usesSavedMemory
        let open = enabled ? FollowUps.open(for: person, reminders: storage.loadReminders()) : []
        let people = Set(open.compactMap { $0.followUpPerson.map(MemoryIdentity.normalize) })
        let shown = Array(open.prefix(10))
        let text: String
        if !enabled {
            text = "Saved Memory is paused. Turn it on to look up personal follow-ups."
        } else if people.count > 1 {
            text = "More than one person matches. Ask again with their full name."
        } else if shown.isEmpty {
            text = "I found no open follow-ups for that person."
        } else {
            let name = shown.first?.followUpPerson ?? person
            let lines = shown.map { reminder in
                "• \(reminder.title) — \(reminder.fireDate < Date() ? "Overdue · " : "")\(reminder.triggerSummary())"
            }
            let more = open.count > shown.count ? "\nMore follow-ups are in Reminders." : ""
            text = "Open follow-ups with \(name)\n\n" + lines.joined(separator: "\n") + more
        }
        var reply = Message(role: "assistant", content: text)
        if people.count == 1 {
            let savedIDs = Set(storage.loadLifeEvents().map(\.id))
            var seen: Set<String> = []
            reply.followUpMeetingReferences = shown.compactMap(\.followUpMeetingID)
                .filter { savedIDs.contains($0) && seen.insert($0).inserted }
        }
        appendPrivateMemoryReply(reply, userIndex: current)
        return true
    }

    private func appendPrivateMemoryReply(_ message: Message, userIndex: Int) {
        messages[userIndex].isPrivateRecall = true
        var reply = message
        reply.isPrivateRecall = true
        messages.append(reply)
        storage.saveMessages(messages)
        archiveCurrentConversation()
        continuousActive = false
        conversationState = .idle
    }

    private func respondToPeopleRecall(_ question: String) -> Bool {
        guard let current = messages.indices.last, messages[current].role == "user" else { return false }
        let previous = messages.dropLast().last
        let choices = previous?.role == "assistant" ? previous?.peopleRecallChoices ?? [] : []
        let enabled = storage.usesSavedMemory
        guard let answer = PeopleRecall.answer(question, events: enabled ? storage.loadLifeEvents() : [],
                                               previousChoices: choices) else { return false }
        var reply = Message(role: "assistant", content: enabled ? answer.text : "Saved memory is paused. Turn it on to look up a past meeting.")
        if enabled {
            reply.lifeMemoryReference = answer.eventID
            reply.peopleRecallChoices = answer.choices
        }
        appendPrivateMemoryReply(reply, userIndex: current)
        return true
    }

    private func isLocalRequest(_ text: String) -> Bool {
        ToolCard.requestsRideHandoff(text) || ToolsService.navigationDestination(in: text) != nil
            || IslandVoiceTurn.callTarget(in: text) != nil || ConnectedMemoryEngine.isRequest(text) || savedThoughtText(text) != nil
            || CommitmentCommand.draft(text) != nil || LocalWeatherRequest.recognizes(text)
            || storage.projectResumeAnswer(messages: messages + [Message(role: "user", content: text)]) != nil
            || storage.answerKnownFact(text) != nil
    }

    func didSaveCommitment(scope: String) {
        guard scope == storage.accountScope else { return }
        LiveActivityService.shared.showToolCard(.init(kind: .completion, line1: "Commitment saved",
            line2: "Review in Commitments", iconName: "checkmark.circle.fill"))
        messages.append(Message(role: "assistant", content: "Commitment saved. Open Your day → Commitments to set a reminder."))
        messages[messages.count - 1].isPrivateRecall = true
        storage.saveMessages(messages)
        archiveCurrentConversation()
    }

    private func savedThoughtText(_ input: String) -> String? {
        IslandVoiceTurn.inlineThought(input)
    }

    func openRelatedMemory() {
        guard let offer = relatedOffer, offer.scope == storage.accountScope, storage.usesSavedMemory,
              storage.connectedMemoryState(scope: offer.scope)?.suggestionsEnabled == true,
              ConnectedMemoryIndex.records(scope: offer.scope).contains(where: { $0.id == offer.sourceID }) else {
            relatedOffer = nil
            return
        }
        relatedOffer = nil
        connectedRequest = ConnectedMemoryRequest(scope: offer.scope, sourceID: offer.sourceID)
    }

    func dismissRelatedMemory() {
        if let offer = relatedOffer {
            _ = storage.updateConnectedMemory(scope: offer.scope) { $0.dismissed.insert(offer.sourceID) }
        }
        relatedOffer = nil
    }

    private func prepareRelatedMemory(for question: String, messageID: String) {
        let scope = storage.accountScope
        guard storage.usesSavedMemory, question.contains("?"),
              let state = storage.connectedMemoryState(scope: scope), state.suggestionsEnabled,
              lastMemoryOffer.map({ Date().timeIntervalSince($0) >= 900 }) ?? true else { return }
        let records = ConnectedMemoryIndex.records(scope: scope)
        guard let hit = ConnectedMemoryEngine.search(question, sources: records, state: state, proactive: true).first else { return }
        relatedOffer = RelatedOffer(scope: scope, sourceID: hit.id, messageID: messageID)
        lastMemoryOffer = .now
    }

    private func respondToLocalRequest(_ text: String, allowSpeech: Bool) -> Bool {
        guard let index = messages.indices.last, messages[index].role == "user" else { return false }
        if ToolCard.requestsRideHandoff(text), let url = ToolCard.rideURL {
            let reply = Message(role: "assistant", content: "Choose and confirm your ride in Uber. Nothing has been booked.")
            handoff = (storage.accountScope, reply.id, url)
            LiveActivityService.shared.showToolCard(.rideHandoff)
            appendPrivateMemoryReply(reply, userIndex: index)
            if allowSpeech && storage.loadSettings().voiceEnabled { playSpeech(reply.content) }
            return true
        }
        if let destination = ToolsService.navigationDestination(in: text) {
            let routeTurn = UUID()
            let scope = storage.accountScope
            let prompt = messages[index].id
            turnID = routeTurn
            handoff = nil
            conversationState = .thinking
            streamTask = Task { @MainActor [weak self] in
                let result = await NavigationPreviewService.shared.preview(destination, requestPermission: true)
                guard let self, !Task.isCancelled, self.turnID == routeTurn, self.storage.accountScope == scope,
                      self.messages.indices.contains(index), self.messages[index].id == prompt else { return }
                let reply: Message
                let spoken: String
                switch result {
                case .success(let preview):
                    reply = Message(role: "assistant", content: "Ready to open directions in Apple Maps.")
                    self.handoff = (scope, reply.id, preview.url)
                    spoken = preview.spoken
                case .failure(let issue):
                    reply = Message(role: "assistant", content: issue.rawValue)
                    spoken = issue.rawValue
                }
                self.appendPrivateMemoryReply(reply, userIndex: index)
                if allowSpeech && self.storage.loadSettings().voiceEnabled { self.playSpeech(spoken) }
            }
            return true
        }
        if let target = IslandVoiceTurn.callTarget(in: text) {
            appendPrivateMemoryReply(Message(role: "assistant", content: "I can help call \(target). Review the call to continue."), userIndex: index)
            phoneCallTarget = target
            return true
        }
        let scope = storage.accountScope
        if let thought = savedThoughtText(text) {
            let answer: String
            do {
                guard storage.usesSavedMemory else {
                    appendPrivateMemoryReply(Message(role: "assistant", content: "Saved Memory is paused. Nothing was saved to Thoughts."), userIndex: index)
                    return true
                }
                try ThoughtStore.shared.save(MaxThought(title: String(thought.prefix(100)), source: "Max chat", transcript: thought),
                                             expectedScope: scope.lowercased())
                LiveActivityService.shared.thoughtSaved(scope: scope)
                answer = "Saved to Thoughts on this device."
            } catch {
                answer = "Max couldn’t save this thought. Your words are still in this chat. Try again."
            }
            appendPrivateMemoryReply(Message(role: "assistant", content: answer), userIndex: index)
            if allowSpeech && storage.loadSettings().voiceEnabled { playSpeech(answer) }
            return true
        }
        if ConnectedMemoryEngine.isRequest(text) {
            if storage.usesSavedMemory {
                connectedRequest = ConnectedMemoryRequest(scope: scope, subject: ConnectedMemoryEngine.subject(text),
                                                          followUpsOnly: text.lowercased().contains("forgotten to follow up"))
                appendPrivateMemoryReply(Message(role: "assistant", content: "Open Connected Memory to review the saved sources."), userIndex: index)
            } else {
                appendPrivateMemoryReply(Message(role: "assistant", content: "Saved Memory is off. Turn it on to review connections."), userIndex: index)
            }
            return true
        }
        if let draft = CommitmentCommand.draft(text) {
            messages[index].isPrivateRecall = true
            storage.saveMessages(messages)
            continuousActive = false
            conversationState = .idle
            commitmentReview = CommitmentReview(draft: draft, scope: storage.accountScope)
            return true
        }
        if let (answer, references) = storage.projectResumeAnswer(messages: messages) ?? storage.answerKnownFact(text) {
            var reply = Message(role: "assistant", content: answer)
            reply.memoryReferences = references
            appendPrivateMemoryReply(reply, userIndex: index)
            return true
        }
        guard LocalWeatherRequest.recognizes(text) else { return false }
        let weatherTurn = UUID()
        turnID = weatherTurn
        conversationState = .thinking
        streamTask = Task { @MainActor [weak self] in
            let result = await CurrentWeatherService.lookup()
            guard let self, !Task.isCancelled, self.turnID == weatherTurn, self.storage.accountScope == scope,
                  self.messages.indices.contains(index) else { return }
            let answer: String
            var credit: WeatherCredit?
            switch result {
            case .forecast(let text, let source):
                answer = text
                credit = source
                var weather = ToolCard(kind: .weather, line1: "Local weather",
                    line2: LiveActivityService.showsVoiceText ? text : "Forecast ready", iconName: "cloud.sun.fill")
                weather.attributionURL = source.legalURL
                LiveActivityService.shared.showToolCard(weather)
            case .locationUnavailable: answer = "I couldn’t get your current location. Check Max’s location permission or try again when location is available."
            case .weatherUnavailable: answer = "Apple Weather is unavailable right now. Try again in a moment."
            }
            var message = Message(role: "assistant", content: answer)
            message.weatherCredit = credit
            self.appendPrivateMemoryReply(message, userIndex: index)
            if allowSpeech && self.storage.loadSettings().voiceEnabled { self.playSpeech(answer) }
        }
        return true
    }

    private func streamResponse(userText: String, imageData: Data? = nil, allowSpeech: Bool = true, spoken: Bool = false) {
        shareAppVoiceStream = false
        relatedOffer = nil
        if imageData == nil, respondToLocalRequest(userText, allowSpeech: allowSpeech)
            || respondToFollowUps(userText) || respondToPeopleRecall(userText) { return }
        let settings = storage.loadSettings()
        shareAppVoiceStream = spoken && imageData == nil && !IslandMailSession.shared.hidesInput(userText)
        let thisTurn = UUID(); turnID = thisTurn
        conversationState = .thinking

        let streamId = UUID().uuidString
        streamingMessageId = streamId
        messages.append(Message(id: streamId, role: "assistant", content: "", isStreaming: true))

        var fullText = ""
        var shareWithWidget = imageData == nil && !IslandMailSession.shared.hidesInput(userText)

        // Keep the last 40 messages (20 exchanges) to stay within token limits
        let appHistory = Message.nonprivateHistory(messages).filter {
            $0.id != streamId && !$0.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        let history: [Message]
        if let islandHandoffAt {
            let voiceHistory = IslandVoiceTurn.shared.context(for: storage.accountScope)
            history = voiceHistory.isEmpty ? appHistory : voiceHistory + appHistory.filter { $0.timestamp >= islandHandoffAt }
        } else {
            history = appHistory
        }
        var trimmed = history.count > 40 ? Array(history.suffix(40)) : history
        if let index = trimmed.lastIndex(where: { $0.role == "user" }) { trimmed[index].content = userText }

        streamTask = claude.streamMessage(
            messages: trimmed,
            imageData: imageData
        ) { [weak self] chunk in
            guard let self = self, self.turnID == thisTurn, self.loadedScope == self.storage.accountScope else { return }
            switch chunk {
            case .mascotMood:
                break
            case .memoryReferences(let ids):
                shareWithWidget = false
                self.shareAppVoiceStream = false
                if let index = self.messages.firstIndex(where: { $0.id == streamId }) {
                    Message.protectMemoryTurn(&self.messages, replyAt: index)
                    let existing = self.messages[index].memoryReferences ?? []
                    self.messages[index].memoryReferences = existing + ids.filter { !existing.contains($0) }
                    // The native approval sheet can outlive this stream.
                    // Persist the request's privacy before waiting for review.
                    self.storage.saveMessages(self.messages.filter { $0.id != streamId })
                }
            case .replaceText(let text):
                shareWithWidget = false
                self.shareAppVoiceStream = false
                fullText = text
                self.streamingText = ReplyText.display(text)
                if let index = self.messages.firstIndex(where: { $0.id == streamId }) {
                    self.messages[index].content = text
                    self.messages[index].memoryReferences = nil
                }
            case .text(let text):
                fullText += text
                self.streamingText = ReplyText.display(fullText, streaming: true)
                if let idx = self.messages.firstIndex(where: { $0.id == streamId }) {
                    self.messages[idx].content = fullText
                    self.messages[idx].isStreaming = true
                }
            case .resetReply:
                fullText = ""
                self.streamingText = ""
                if let idx = self.messages.firstIndex(where: { $0.id == streamId }) {
                    self.messages[idx].content = ""
                }
            case .done:
                if let idx = self.messages.firstIndex(where: { $0.id == streamId }) {
                    self.messages[idx].content = fullText
                    self.messages[idx].isStreaming = false
                }
                self.streamingMessageId = nil
                self.streamingText = ""
                self.storage.saveMessages(self.messages)
                self.archiveCurrentConversation()
                if shareWithWidget && !IslandMailSession.shared.hidesInput(fullText) { self.pushToWidget(fullText) }
                if imageData == nil { self.prepareRelatedMemory(for: userText, messageID: streamId) }
                if allowSpeech && settings.voiceEnabled && !fullText.isEmpty {
                    self.playSpeech(fullText, continueListening: true, shareReply: self.shareAppVoiceStream)
                } else {
                    self.conversationState = .idle
                }
            case .error(let errText):
                self.shareAppVoiceStream = false
                LiveActivityService.shared.showToolCard(.init(kind: .failure, line1: "Reply interrupted",
                    line2: "Open Max to try again", iconName: "exclamationmark.circle"))
                if errText == ClaudeError.consentRequired.errorDescription {
                    self.showAIPrivacy = true
                }
                self.continuousActive = false
                if let idx = self.messages.firstIndex(where: { $0.id == streamId }) {
                    self.messages[idx].content = fullText.isEmpty ? "Error: \(errText)" : fullText + "\n\nReply interrupted: " + errText
                    self.messages[idx].isStreaming = false
                }
                self.streamingMessageId = nil
                self.streamingText = ""
                self.conversationState = .idle
                self.storage.saveMessages(self.messages)
            }
        }
    }
}

#Preview {
    HomeView().environmentObject(AuthService.shared)
}

