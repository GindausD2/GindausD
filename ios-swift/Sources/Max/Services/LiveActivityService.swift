import ActivityKit
import Foundation
import Combine
import UIKit

// MARK: - LiveActivityService
//
// Manages Max's persistent Dynamic Island presence.
//
// Session lifecycle:
//   startPersistentSession()         ← call once on sign-in / app launch
//   start()                          ← call when a conversation begins (transitions idle → listening)
//   update(phase:snippet:)           ← call as the conversation phase changes
//   showToolCard(_:)                 ← call after a tool executes to show the action card
//   keepAlive()                      ← call when a conversation ends (transitions back to idle, stays visible)
//   refreshStaleDate()               ← call from background task every ~4 hours to extend the system-managed window
//   stopPersistentSession()          ← call only on sign-out / user explicitly closes the island

typealias ToolCard = MaxActivityAttributes.ContentState.ToolCard

@MainActor
final class LiveActivityService: ObservableObject {

    static let shared = LiveActivityService()
    private init() {
        if let directory = CameraCard.previewDirectory { try? FileManager.default.removeItem(at: directory) }
        if let directory = ToolCard.navigationDirectory { try? FileManager.default.removeItem(at: directory) }
    }

    typealias CameraCard = MaxActivityAttributes.ContentState.CameraCard
    private var cameraSession: UUID?
    private var cameraImage: ObjectIdentifier?

    private var currentActivity: Activity<MaxActivityAttributes>?
    private var retiredIDs = Set<String>()
    private var generation = UUID()
    private var currentState = MaxActivityAttributes.ContentState(phase: .idle, snippet: "")
    private var updateTask: Task<Void, Never>?
    private var cardExpiryTask: Task<Void, Never>?
    private var cardExpiresAt: Date?
    private var messageExpiresAt: Date?
    private var systemStatus: String?
    private var messageExpiryTask: Task<Void, Never>?

    private var presenceAttempt = UUID()
    @Published private(set) var lastMac: Date?
    private var macKey: String { "max.island.mac." + StorageService.shared.accountScope }
    var macEnabled: Bool { UserDefaults.standard.bool(forKey: macKey) }
    var macStatus: String {
        guard macEnabled else { return "MacBook status off" }
        return MaxActivityAttributes.ContentState.recentMac(lastMac, at: .now)
            ? "MacBook connected" : "No recent MacBook check-in"
    }

    func setMacEnabled(_ enabled: Bool) {
        objectWillChange.send()
        UserDefaults.standard.set(enabled, forKey: macKey)
        if enabled { Task { await refreshMac() } } else { clearMac() }
    }

    func clearMac() {
        presenceAttempt = UUID()
        lastMac = nil
        if currentState.toolCard?.kind == .mac, let card = currentState.toolCard { clearToolCard(matching: card) }
        if currentState.macLastActive != nil { push(currentState) }
    }

    func refreshMac() async {
        let scope = StorageService.shared.accountScope
        guard macEnabled, scope == AuthService.shared.currentUser?.id else { return }
        let attempt = UUID()
        presenceAttempt = attempt
        let date = try? await MacPresence.lastSeen(scope: scope)
        guard presenceAttempt == attempt, macEnabled, !Task.isCancelled,
              StorageService.shared.accountScope == scope else { return }
        let valid = MaxActivityAttributes.ContentState.recentMac(date, at: .now) ? date : nil
        if lastMac != valid {
            lastMac = valid
            push(currentState)
        }
    }

    private var emailPromises: Int?
    func refreshFollowUps() {
        guard currentActivity != nil else { return }
        let scope = StorageService.shared.accountScope
        let count = (try? IslandDay.load(scope: scope))?.emailCount ?? 0
        let value: Int? = count > 0 ? count : nil
        if value != currentState.pendingEmails || currentState.macLastActive != lastMac {
            emailPromises = value
            push(currentState)
        }
    }

    func clearDraft(_ id: UUID) {
        guard let card = currentState.toolCard, card.draft?.id == id else { return }
        clearToolCard(matching: card)
    }

    // A shared iPhone must not inherit another account's Lock Screen opt-in.
    private static var voiceTextKey: String { "max.island.showVoiceText." + StorageService.shared.accountScope }
    static var showsVoiceText: Bool {
        get { UserDefaults.standard.bool(forKey: voiceTextKey) }
        set {
            UserDefaults.standard.set(newValue, forKey: voiceTextKey)
            if !newValue { shared.clearVoiceText() }
        }
    }

    private func clearVoiceText() {
        var state = currentState
        state.snippet = ""
        if let card = state.toolCard, card.kind == .recap || card.awaitingConfirmation == true {
            state.toolCard = nil
        }
        // The card may also need redacting even when the snippet was empty.
        if state != currentState || state.toolCard != nil { push(state) }
    }

    // MARK: - Persistent system-managed session

    /// Start (or resume) a standby Live Activity that stays in the Dynamic Island
    /// for up to the system-managed session window even when the app is closed.
    enum StartResult { case started, resumed, disabled, failed }

    @discardableResult
    func startPersistentSession() -> StartResult {
        guard ActivityAuthorizationInfo().areActivitiesEnabled else { return .disabled }

        if let existing = Activity<MaxActivityAttributes>.activities.first(where: {
            !retiredIDs.contains($0.id) && ($0.activityState == .active || $0.activityState == .stale)
        }) {
            if currentActivity?.id != existing.id {
                currentActivity = existing
                push(.init(phase: .idle, snippet: ""))
            } else if existing.activityState == .stale, !currentState.activeVoice,
                      currentState.camera == nil, currentState.thought == nil,
                      (cardExpiresAt ?? .distantPast) <= Date(),
                      (messageExpiresAt ?? .distantPast) <= Date() {
                // The host may have been suspended past the card deadline.
                // Retire the expired action without replaying it on re-entry.
                messageExpiryTask?.cancel()
                systemStatus = nil
                push(.init(phase: .idle, snippet: "", emailAlert: currentState.emailAlert))
            }
            refreshFollowUps()
            return .resumed
        }

        let attributes = MaxActivityAttributes(sessionLabel: "Max AI")
        let standbyState = MaxActivityAttributes.ContentState(phase: .idle, snippet: "")

        do {
            currentState = standbyState
            currentActivity = try Activity.request(
                attributes: attributes,
                content: .init(state: standbyState, staleDate: Date().addingTimeInterval(8 * 3600)),
                pushType: nil
            )
            refreshFollowUps()
            return .started
        } catch {
            currentActivity = nil
            return .failed
        }
    }

    var hasActiveConfirmation: Bool {
        hasActiveIsland && currentState.toolCard?.awaitingConfirmation == true &&
            (cardExpiresAt ?? .distantPast) > Date()
    }

    var hasActiveIsland: Bool {
        currentActivity?.activityState == .active || currentActivity?.activityState == .stale
    }

    var activeIslandID: String? { hasActiveIsland ? currentActivity?.id : nil }

    /// Observe this specific activity even during a recognition callback, model
    /// request or deferred ActivityKit update, when polling the UI isn't enough.
    func stopVoiceOnDismissal() -> Task<Void, Never>? {
        guard let activity = currentActivity else { return nil }
        return Task {
            for await state in activity.activityStateUpdates {
                guard !Task.isCancelled else { return }
                if state == .ended || state == .dismissed {
                    IslandVoiceTurn.shared.endSession()
                    return
                }
            }
        }
    }

    // A preview never writes a message, changes tools, confirms an action or starts audio.
    func previewAnswer(_ text: String, scope: String) {
        guard !Task.isCancelled, Self.showsVoiceText, hasActiveIsland, currentState.phase == .thinking,
              currentState.isVoiceSession == true, currentState.toolCard == nil, currentState.camera == nil,
              currentState.thought == nil, AuthService.shared.currentUser?.id == scope,
              StorageService.shared.allowsCloudAI(scope: scope) else { return }
        var state = currentState
        state.snippet = String(text.unicodeScalars.prefix(160))
        if state != currentState { push(state) }
    }

    /// Replace an unrelated standby card and await delivery before the intent can suspend.
    func showIslandTurn(_ phase: MaxActivityAttributes.ContentState.Phase, _ text: String = "",
                        level: UInt8? = nil, clearCard: Bool = false, isStatus: Bool = false,
                        thought: MaxActivityAttributes.ContentState.ThoughtCaptureState? = nil, replyID: UUID? = nil,
                        waitForDelivery: Bool = true) async {
        let ended = phase == .ended || phase == .interrupted
        let removeCard = clearCard || (ended && currentState.toolCard?.awaitingConfirmation == true)
        if removeCard { cardExpiryTask?.cancel() }
        if let cameraSession { clearCamera(session: cameraSession) }
        let snippet = Self.showsVoiceText || isStatus ? String(text.unicodeScalars.prefix(160)) : ""
        systemStatus = isStatus ? snippet : nil
        var state = MaxActivityAttributes.ContentState(phase: phase, snippet: snippet,
                                                       toolCard: removeCard ? nil : currentState.toolCard,
                                                       emailAlert: currentState.emailAlert)
        state.macLastActive = currentState.macLastActive
        state.pendingEmails = currentState.pendingEmails
        state.replyID = replyID
        state.thought = thought
        state.audioLevel = level
        state.isVoiceSession = phase == .listening || phase == .thinking || phase == .speaking
        messageExpiryTask?.cancel()
        messageExpiresAt = ended ? Date().addingTimeInterval(15) : nil
        if state != currentState { push(state) }
        if ended {
            messageExpiryTask = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(15)) } catch { return }
                guard let self, self.currentState.phase == phase else { return }
                self.update(phase: .idle)
            }
        }
        if waitForDelivery || ended { await updateTask?.value }
    }

    // MARK: - Conversation start

    /// Transition from standby idle → listening when a conversation begins.
    func start() {
        guard ActivityAuthorizationInfo().areActivitiesEnabled else { return }

        if currentActivity == nil || currentActivity?.activityState == .ended || currentActivity?.activityState == .dismissed {
            startPersistentSession()
        }

        cardExpiryTask?.cancel()
        if let cameraSession { clearCamera(session: cameraSession) }
        push(.init(phase: .listening, snippet: "", emailAlert: currentState.emailAlert))
    }

    // MARK: - Update

    func update(phase: MaxActivityAttributes.ContentState.Phase, snippet: String = "") {
        messageExpiryTask?.cancel()
        messageExpiresAt = nil
        systemStatus = nil
        let clipped = String(snippet.unicodeScalars.prefix(160))
        var state = currentState
        state.phase = phase
        state.replyID = nil
        if phase != currentState.phase { state.audioLevel = nil }
        state.isVoiceSession = nil
        state.thought = nil
        state.snippet = Self.showsVoiceText ? clipped : ""
        if state != currentState { push(state) }
    }

    // App voice, distinct from the LiveActivityIntent's audio owner. Text and
    // level travel together so intermediate text never resets the live meter.
    func updateAppVoice(_ phase: MaxActivityAttributes.ContentState.Phase,
                        snippet: String, level: CGFloat?) {
        guard currentState.phase == phase, currentState.isVoiceSession != true,
              currentState.thought == nil, currentState.camera == nil else { return }
        var state = currentState
        state.snippet = Self.showsVoiceText ? String(snippet.unicodeScalars.prefix(160)) : ""
        state.audioLevel = level.map { IslandVoiceTurn.meter($0) }
        if state != currentState { push(state) }
    }

    @discardableResult
    func updateCamera(session: UUID, stage: CameraCard.Stage, photo: UIImage?, result: String?, announce: Bool = false) -> Bool {
        guard ActivityAuthorizationInfo().areActivitiesEnabled else {
            clearCamera(session: session)
            return false
        }
        if currentActivity == nil || currentActivity?.activityState == .ended || currentActivity?.activityState == .dismissed {
            if let owner = cameraSession { clearCamera(session: owner) }
            startPersistentSession()
        }
        guard currentActivity != nil else { return false }
        if let owner = cameraSession, owner != session { clearCamera(session: owner) }
        cameraSession = session
        let source = photo.map(ObjectIdentifier.init)
        var thumbnail = currentState.camera?.thumbnail
        if cameraImage != source {
            removeCameraThumbnail()
            thumbnail = photo.flatMap(writeCameraThumbnail)
            cameraImage = source
        }
        var state = currentState
        state.camera = CameraCard(stage: stage, result: result, thumbnail: thumbnail)
        if state != currentState {
            let alert: AlertConfiguration? = announce && stage == .result
                ? AlertConfiguration(title: "Max", body: "Identification ready", sound: .default)
                : nil
            push(state, alert: alert)
        }
        return true
    }

    func clearCamera(session: UUID) {
        guard cameraSession == session else { return }
        removeCameraThumbnail()
        cameraSession = nil
        cameraImage = nil
        var state = currentState
        state.camera = nil
        push(state)
    }

    private func writeCameraThumbnail(_ image: UIImage) -> UUID? {
        guard let directory = CameraCard.previewDirectory, image.size.width > 0, image.size.height > 0 else { return nil }
        let id = UUID()
        let edge: CGFloat = 144
        let scale = max(edge / image.size.width, edge / image.size.height)
        let width = image.size.width * scale
        let height = image.size.height * scale
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let thumbnail = UIGraphicsImageRenderer(size: CGSize(width: edge, height: edge), format: format).image { _ in
            image.draw(in: CGRect(x: (edge - width) / 2, y: (edge - height) / 2, width: width, height: height))
        }
        guard let jpeg = thumbnail.jpegData(compressionQuality: 0.7) else { return nil }
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try jpeg.write(to: directory.appendingPathComponent(id.uuidString + ".jpg"), options: [.atomic, .completeFileProtection])
            return id
        } catch { return nil }
    }

    private func removeCameraThumbnail() {
        if let url = currentState.camera?.thumbnailURL { try? FileManager.default.removeItem(at: url) }
    }

    /// Call only after a successful save. Reuse the user's existing private
    /// iCloud link and never imply a successful upload from a local receipt.
    func thoughtSaved(scope: String) {
        guard StorageService.shared.accountScope == scope else { return }
        showToolCard(.init(kind: .thought, line1: "Thought saved", line2: "On this device",
                           iconName: "bookmark.fill"))
        Task { @MainActor in
            let store = ThoughtStore.shared
            guard let user = AuthService.shared.currentUser, user.id == scope, user.isDemo == false,
                  StorageService.shared.accountScope == scope, store.syncEnabled else { return }
            await store.sync()
        }
    }

    /// Foreground status updates must never interrupt an ongoing conversation,
    /// replace an approval, or start a session just to present a receipt.
    func showReceipt(_ card: ToolCard) {
        guard currentState.phase == .idle, currentState.camera == nil, currentState.thought == nil,
              currentState.toolCard == nil || currentState.toolCard?.kind == .completion ||
              currentState.toolCard?.kind == .device else { return }
        showToolCard(card)
    }

    func showToolCard(_ card: ToolCard) {
        guard hasActiveIsland else { return }
        cardExpiryTask?.cancel()
        var state = currentState
        state.toolCard = card
        let fallback: TimeInterval
        if card.draft != nil { fallback = 300 }
        else if card.awaitingConfirmation == true { fallback = 90 }
        else if card.kind == .directions { fallback = 90 }
        else if card.brainID != nil { fallback = 180 }
        else if card.callRequestID != nil { fallback = 120 }
        else { fallback = 25 }
        let deadline = card.draft.flatMap { IslandMailSession.shared.expiration($0.id) } ?? card.countdownUntil
        let delay = deadline.map { max(1, $0.timeIntervalSinceNow) } ?? fallback
        cardExpiresAt = Date().addingTimeInterval(delay)
        push(state)
        cardExpiryTask = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(delay)) } catch { return }
            guard let self, !Task.isCancelled else { return }
            if let id = card.navigationID, self.currentState.toolCard?.navigationID == id {
                // A new route snapshot still has the original card's deadline.
                if let latest = self.currentState.toolCard { self.clearToolCard(matching: latest) }
            } else {
                self.clearToolCard(matching: card)
            }
        }
    }

    func isShowingNavigation(_ id: UUID) -> Bool {
        hasActiveIsland && currentState.toolCard?.kind == .directions &&
            currentState.toolCard?.navigationID == id && (cardExpiresAt ?? .distantPast) > Date()
    }

    func clearNavigation(_ id: UUID) {
        guard let card = currentState.toolCard, card.kind == .directions, card.navigationID == id else { return }
        clearToolCard(matching: card)
    }

    func activeHandoff(matching url: URL) -> URL? {
        let auth = AuthService.shared
        guard let user = auth.currentUser, user.id == StorageService.shared.accountScope,
              !auth.isDemoExpired, !auth.isRestoringSession, !auth.isUpgradingDemo,
              user.allowsAccess(hasSubscription: StoreKitService.shared.isSubscribed, at: .now),
              currentActivity?.activityState == .active, currentState.camera == nil,
              currentState.thought == nil, currentState.phase != .interrupted,
              let card = currentState.toolCard, (cardExpiresAt ?? .distantPast) > Date() else { return nil }
        if card.kind == .uber, url == ToolCard.rideURL { return ToolCard.rideURL }
        guard let id = card.navigationID, isShowingNavigation(id),
              let destination = card.safeMapsURL, destination.absoluteString == url.absoluteString else { return nil }
        return destination
    }

    func updateNavigation(_ card: ToolCard) {
        guard !Task.isCancelled, card.kind == .directions, let id = card.navigationID, isShowingNavigation(id) else {
            if let url = card.navigationImageURL, url != currentState.toolCard?.navigationImageURL {
                try? FileManager.default.removeItem(at: url)
            }
            return
        }
        var next = currentState
        next.toolCard = card
        if next != currentState { push(next) }
    }

    func clearToolCard(matching card: ToolCard) {
        guard currentState.toolCard == card else { return }
        var state = currentState
        state.toolCard = nil
        push(state)
    }

    func end() { keepAlive() }

    func keepAlive() {
        guard currentActivity != nil else {
            startPersistentSession()
            return
        }
        update(phase: .idle)
    }

    // MARK: - Background refresh

    func refreshStaleDate() async {
        await refreshMac()
        refreshFollowUps()
        guard currentActivity != nil else {
            startPersistentSession()
            return
        }
        push(currentState)
        await updateTask?.value
    }

    // MARK: - Email Alerts

    func showEmailAlert(_ alert: MaxActivityAttributes.ContentState.EmailAlert) {
        var state = currentState
        state.emailAlert = alert
        push(state)
    }

    func clearEmailAlert() {
        guard currentState.emailAlert != nil else { return }
        var state = currentState
        state.emailAlert = nil
        push(state)
    }

    // MARK: - Stop (sign-out / explicit dismiss)

    func stopPersistentSession() {
        IslandVoiceTurn.shared.endSession()
        let activities = Activity<MaxActivityAttributes>.activities
        retiredIDs.formUnion(activities.map(\.id))
        generation = UUID()
        presenceAttempt = UUID()
        lastMac = nil
        emailPromises = nil
        IslandMailSession.shared.reset()
        removeCameraThumbnail()
        cameraSession = nil
        cameraImage = nil
        cardExpiryTask?.cancel()
        cardExpiresAt = nil
        messageExpiryTask?.cancel()
        messageExpiresAt = nil
        systemStatus = nil
        let pendingUpdate = updateTask
        updateTask?.cancel()
        updateTask = nil
        currentActivity = nil
        if let url = currentState.toolCard?.navigationImageURL { try? FileManager.default.removeItem(at: url) }
        currentState = .init(phase: .idle, snippet: "")
        Task {
            await pendingUpdate?.value
            for activity in activities { await activity.end(nil, dismissalPolicy: .immediate) }
        }
    }

    static func publication(_ state: MaxActivityAttributes.ContentState,
                            voiceText: Bool, systemStatus: String? = nil) -> MaxActivityAttributes.ContentState {
        var display = state.displayState()
        if !voiceText && display.snippet != systemStatus { display.snippet = "" }
        // Keep the count available for standby without masking active replies.
        if display.phase != .idle { display.emailAlert = nil }
        if !voiceText, var card = display.toolCard {
            card.recap?.openTitle = nil
            card.recap?.doneTitle = nil
            if card.awaitingConfirmation == true {
                card.line1 = card.kind == .recap ? "Save promise?" : "Review this change"
                card.line2 = "Say Confirm or Cancel"
            } else {
                switch card.kind {
                case .reminder where card.reminderStage != nil:
                    card.line1 = card.reminderStage == .setting ? "Saving in Max" : "Saved in Max"
                    card.line2 = ""
                case .reminder:
                    card.line2 = ""
                case .call where card.callRequestID != nil:
                    card.line1 = "Phone call"
                case .calendar:
                    card.line1 = "Calendar checked"
                    card.line2 = ""
                case .weather:
                    card.line1 = "Weather"
                    card.line2 = "Forecast ready"
                default: break
                }
            }
            display.toolCard = card
        }
        return display
    }

    static func staleDate(for display: MaxActivityAttributes.ContentState, cardExpiresAt: Date?,
                          messageExpiresAt: Date?, now: Date = .now) -> Date {
        var expiry = now.addingTimeInterval(display.activeVoice ? 150 : 8 * 3600)
        if let thought = display.thought, thought.startedAt == nil {
            expiry = min(expiry, now.addingTimeInterval(30))
        }
        if let deadline = cardExpiresAt { expiry = min(expiry, deadline) }
        if display.toolCard == nil, let deadline = messageExpiresAt { expiry = min(expiry, deadline) }
        if let mac = display.macLastActive, MaxActivityAttributes.ContentState.recentMac(mac, at: now),
           (display.isStandby && !display.showsNudge) || display.toolCard?.kind == .mac {
            expiry = min(expiry, mac.addingTimeInterval(MaxActivityAttributes.ContentState.macLifetime))
        }
        return expiry
    }


    // MARK: - Private

    private func push(_ state: MaxActivityAttributes.ContentState, alert: AlertConfiguration? = nil) {
        guard let activity = currentActivity else { return }
        if let old = currentState.toolCard?.navigationImageURL, old != state.toolCard?.navigationImageURL { try? FileManager.default.removeItem(at: old) }
        if state.toolCard == nil {
            cardExpiryTask?.cancel()
            cardExpiresAt = nil
        }
        if state.phase != .ended && state.phase != .interrupted { messageExpiresAt = nil }
        var next = state
        next.macLastActive = lastMac
        next.pendingEmails = emailPromises
        currentState = next
        let display = Self.publication(next, voiceText: Self.showsVoiceText, systemStatus: systemStatus)
        let stale = Self.staleDate(for: display, cardExpiresAt: cardExpiresAt, messageExpiresAt: messageExpiresAt)
        let version = generation
        let previous = updateTask
        previous?.cancel()
        updateTask = Task {
            await previous?.value
            guard !Task.isCancelled, generation == version, currentActivity?.id == activity.id else { return }
            await activity.update(.init(state: display, staleDate: stale), alertConfiguration: alert)
        }
    }

}
