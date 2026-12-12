import Foundation
#if MAX_MAC_LIVE_ACTIVITIES
import ActivityKit
#endif

@MainActor
final class MacRecordingActivity {
    private static var activeTokens: Set<UUID> = []
    private static var stopActions: [UUID: () -> Void] = [:]
    private var stopToken: UUID?
    private var publish: ((MacRecordingPhase?) -> Void)?

    func start(_ kind: MacRecordingKind, at startedAt: Date, stop: @escaping () -> Void) {
        end()
        #if MAX_MAC_LIVE_ACTIVITIES
        guard #available(macOS 27.3, *), ActivityAuthorizationInfo().areActivitiesEnabled else { return }
        let token = UUID()
        let attributes = MacRecordingAttributes(kind: kind, startedAt: startedAt, stopToken: token)
        let initial = ActivityContent(state: MacRecordingAttributes.ContentState(phase: .recording), staleDate: nil)
        guard let activity = try? Activity.request(attributes: attributes, content: initial, pushType: nil) else { return }

        stopToken = token
        Self.activeTokens.insert(token)
        Self.stopActions[token] = stop
        var pending: Task<Void, Never>?
        publish = { phase in
            let previous = pending
            pending = Task {
                await previous?.value
                if let phase {
                    await activity.update(ActivityContent(state: .init(phase: phase), staleDate: nil))
                } else {
                    await activity.end(nil, dismissalPolicy: .immediate)
                }
            }
        }
        #endif
    }

    func advance(to phase: MacRecordingPhase) {
        removeStopAction()
        publish?(phase)
    }

    func end() {
        removeStopAction()
        if let stopToken { Self.activeTokens.remove(stopToken) }
        stopToken = nil
        publish?(nil)
        publish = nil
    }

    static func handle(_ url: URL) {
        guard url.scheme == "max-mac", url.host == "stop-recording",
              let token = UUID(uuidString: url.lastPathComponent),
              url.pathComponents.count == 2 else { return }
        stopActions[token]?()
    }

    static func dismissOrphanedActivities() async {
        #if MAX_MAC_LIVE_ACTIVITIES
        guard #available(macOS 27.3, *) else { return }
        for activity in Activity<MacRecordingAttributes>.activities
        where !activeTokens.contains(activity.attributes.stopToken) {
            await activity.end(nil, dismissalPolicy: .immediate)
        }
        #endif
    }

    private func removeStopAction() {
        if let stopToken { Self.stopActions.removeValue(forKey: stopToken) }
    }
}
