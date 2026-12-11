import ActivityKit
import Foundation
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
final class LiveActivityService {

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
    private var messageExpiryTask: Task<Void, Never>?

    static var showsVoiceText: Bool {
        get { UserDefaults.standard.bool(forKey: "max.island.showVoiceText") }
        set {
            UserDefaults.standard.set(newValue, forKey: "max.island.showVoiceText")
            if !newValue { shared.clearVoiceText() }
        }
    }

    private func clearVoiceText() {
        var state = currentState
        state.snippet = ""
        if state != currentState { push(state) }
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
            }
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
            return .started
        } catch {
            currentActivity = nil
            return .failed
        }
    }

    var hasActiveIsland: Bool {
        currentActivity?.activityState == .active || currentActivity?.activityState == .stale
    }

    /// Replace an unrelated standby card and await delivery before the intent can suspend.
    func showIslandTurn(_ phase: MaxActivityAttributes.ContentState.Phase, _ text: String = "",
                        level: UInt8? = nil, clearCard: Bool = false, isStatus: Bool = false,
                        thought: MaxActivityAttributes.ContentState.ThoughtCaptureState? = nil) async {
        if clearCard { cardExpiryTask?.cancel() }
        if let cameraSession { clearCamera(session: cameraSession) }
        let snippet = Self.showsVoiceText || isStatus ? String(text.unicodeScalars.prefix(160)) : ""
        var state = MaxActivityAttributes.ContentState(phase: phase, snippet: snippet,
                                                       toolCard: clearCard ? nil : currentState.toolCard)
        state.thought = thought
        state.audioLevel = level
        state.isVoiceSession = phase == .listening || phase == .thinking || phase == .speaking
        if state != currentState { push(state) }
        if phase == .ended || phase == .interrupted {
            messageExpiryTask?.cancel()
            messageExpiryTask = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(15)) } catch { return }
                guard let self, self.currentState.phase == phase else { return }
                self.update(phase: .idle)
            }
        }
        await updateTask?.value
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
        let clipped = String(snippet.suffix(80))
        var state = currentState
        state.phase = phase
        state.audioLevel = nil
        state.isVoiceSession = nil
        state.snippet = Self.showsVoiceText ? clipped : ""
        push(state)
    }

    func updateVoiceMeter(_ level: CGFloat, phase: MaxActivityAttributes.ContentState.Phase) {
        guard currentState.phase == phase, currentState.isVoiceSession != true else { return }
        var state = currentState
        state.audioLevel = IslandVoiceTurn.meter(level)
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

    func showToolCard(_ card: ToolCard) {
        guard currentActivity != nil else { return }
        cardExpiryTask?.cancel()
        var state = currentState
        state.toolCard = card
        push(state)
        if card.reminderStage != .setting {
            cardExpiryTask = Task { [weak self] in
                let delay = card.countdownUntil.map { max(1, $0.timeIntervalSinceNow) } ?? (card.kind == .directions ? 90 : 25)
                do { try await Task.sleep(for: .seconds(delay)) } catch { return }
                self?.clearToolCard(matching: card)
            }
        }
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
        let activities = Activity<MaxActivityAttributes>.activities
        retiredIDs.formUnion(activities.map(\.id))
        generation = UUID()
        removeCameraThumbnail()
        cameraSession = nil
        cameraImage = nil
        cardExpiryTask?.cancel()
        messageExpiryTask?.cancel()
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

    // MARK: - Private

    private func push(_ state: MaxActivityAttributes.ContentState, alert: AlertConfiguration? = nil) {
        guard let activity = currentActivity else { return }
        if let old = currentState.toolCard?.navigationImageURL, old != state.toolCard?.navigationImageURL { try? FileManager.default.removeItem(at: old) }
        currentState = state
        let version = generation
        let previous = updateTask
        previous?.cancel()
        updateTask = Task {
            await previous?.value
            guard !Task.isCancelled, generation == version, currentActivity?.id == activity.id else { return }
            await activity.update(.init(state: state, staleDate: Date().addingTimeInterval(8 * 3600)), alertConfiguration: alert)
        }
    }

}
