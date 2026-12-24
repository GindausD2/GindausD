import Foundation

/// Retains an explicit request across cold launch and initial sign-in, then consumes it once.
/// Requests never bypass Home's access gate or start a microphone in the background.
@MainActor
enum MaxShortcutRequest {
    enum Action: Equatable { case voice, islandTalk, brain(UUID), reply(UUID), island, camera, saveThought, type, call(UUID), email(UUID), inbox, day, commitments }
    private static let brainKey = "max.pendingBrainReview"
    private static let directKey = "max.pendingDirectVoice"
    private static let replyKey = "max.pendingIslandReply"
    private static let voiceKey = "max.pendingVoiceActivation"
    private static let thoughtKey = "max.pendingThoughtCapture"
    private static let islandKey = "max.pendingIslandActivation"
    private static let cameraKey = "max.pendingCameraActivation"
    private static let typeKey = "max.pendingTypeActivation"
    private static let inboxKey = "max.pendingInboxReview"
    private static let emailKey = "max.pendingEmailReview"
    private static let dayKey = "max.pendingDay"
    private static let commitmentsKey = "max.pendingCommitments"
    private static let callKey = "max.pendingCallActivation"
    private static let requestedAtKey = "max.shortcutRequestedAt"
    private static let lifetime: TimeInterval = 5 * 60

    static func enqueue(_ action: Action, defaults: UserDefaults = .standard, notify: Bool = true, now: Date = Date()) {
        clear(defaults: defaults)
        switch action {
        case .brain(let id): defaults.set(id.uuidString, forKey: brainKey)
        case .islandTalk: defaults.set(true, forKey: directKey)
        case .reply(let id): defaults.set(id.uuidString, forKey: replyKey)
        case .voice: defaults.set(true, forKey: voiceKey)
        case .island: defaults.set(true, forKey: islandKey)
        case .camera: defaults.set(true, forKey: cameraKey)
        case .saveThought: defaults.set(true, forKey: thoughtKey)
        case .type: defaults.set(true, forKey: typeKey)
        case .inbox: defaults.set(true, forKey: inboxKey)
        case .email(let id): defaults.set(id.uuidString, forKey: emailKey)
        case .day: defaults.set(true, forKey: dayKey)
        case .commitments: defaults.set(true, forKey: commitmentsKey)
        case .call(let id): defaults.set(id.uuidString, forKey: callKey)
        }
        defaults.set(now, forKey: requestedAtKey)
        if notify { NotificationCenter.default.post(name: .maxWidgetActivate, object: nil) }
    }

    static func takePending(canEnterHome: Bool, isActive: Bool, defaults: UserDefaults = .standard, now: Date = Date()) -> Action? {
        guard canEnterHome, isActive else { return nil }
        guard let requestedAt = defaults.object(forKey: requestedAtKey) as? Date,
              (0...lifetime).contains(now.timeIntervalSince(requestedAt)) else {
            clear(defaults: defaults)
            return nil
        }
        let action: Action?
        if defaults.bool(forKey: voiceKey) { action = .voice }
        else if let raw = defaults.string(forKey: brainKey), let id = UUID(uuidString: raw) { action = .brain(id) }
        else if defaults.bool(forKey: directKey) { action = .islandTalk }
        else if let raw = defaults.string(forKey: replyKey), let id = UUID(uuidString: raw) { action = .reply(id) }
        else if defaults.bool(forKey: islandKey) { action = .island }
        else if defaults.bool(forKey: cameraKey) { action = .camera }
        else if defaults.bool(forKey: thoughtKey) { action = .saveThought }
        else if defaults.bool(forKey: typeKey) { action = .type }
        else if defaults.bool(forKey: inboxKey) { action = .inbox }
        else if defaults.bool(forKey: dayKey) { action = .day }
        else if defaults.bool(forKey: commitmentsKey) { action = .commitments }
        else if let rawID = defaults.string(forKey: emailKey), let id = UUID(uuidString: rawID) { action = .email(id) }
        else if let rawID = defaults.string(forKey: callKey), let id = UUID(uuidString: rawID) { action = .call(id) }
        else { return nil }
        clear(defaults: defaults)
        return action
    }

    static func accountDidChange(hadPreviousUser: Bool, defaults: UserDefaults = .standard) {
        // Initial session restoration/sign-in may complete the request. Sign-out or switching
        // an existing account must discard it instead of carrying it to another person.
        if hadPreviousUser { clear(defaults: defaults) }
    }

    private static func clear(defaults: UserDefaults) {
        defaults.removeObject(forKey: brainKey)
        defaults.removeObject(forKey: directKey)
        defaults.removeObject(forKey: replyKey)
        defaults.removeObject(forKey: voiceKey)
        defaults.removeObject(forKey: islandKey)
        defaults.removeObject(forKey: cameraKey)
        defaults.removeObject(forKey: typeKey)
        defaults.removeObject(forKey: inboxKey)
        defaults.removeObject(forKey: emailKey)
        defaults.removeObject(forKey: dayKey)
        defaults.removeObject(forKey: commitmentsKey)
        defaults.removeObject(forKey: callKey)
        defaults.removeObject(forKey: thoughtKey)
        defaults.removeObject(forKey: requestedAtKey)
    }
}
