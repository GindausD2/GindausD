import Foundation
#if MAX_MAC_LIVE_ACTIVITIES
import ActivityKit
#endif

enum MacRecordingKind: String, Codable, Hashable {
    case thought, meeting
}

enum MacRecordingPhase: String, Codable, Hashable {
    case recording, transcribing, review
}

#if MAX_MAC_LIVE_ACTIVITIES
@available(macOS 27.3, *)
struct MacRecordingAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        let phase: MacRecordingPhase
    }

    let kind: MacRecordingKind
    let startedAt: Date
    let stopToken: UUID
}
#endif
