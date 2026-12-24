import ActivityKit
import Foundation

// MARK: - MaxActivityAttributes
//
// Shared model used by both the main app (to start/update/end activities)
// and the MaxLiveActivity widget extension (to render the Dynamic Island UI).
//
// The widget extension target in Xcode must also include this file or
// import it from a shared framework.

public struct MaxActivityAttributes: ActivityAttributes {
    public typealias MaxActivityState = ContentState

    // MARK: - Dynamic content (updated during the activity's lifetime)

    public struct ContentState: Codable, Hashable {
        /// Current conversation phase shown in the Dynamic Island
        public var phase: Phase
        /// Latest transcript snippet (truncated to ~60 chars for compact display)
        public var snippet: String
        // These optional values also decode activities created by older builds.
        public var replyID: UUID?
        public var macLastActive: Date?
        public var pendingEmails: Int?
        public var audioLevel: UInt8?
        public var isVoiceSession: Bool?
        public var thought: ThoughtCaptureState?

        public struct ThoughtCaptureState: Codable, Hashable {
            let id: UUID
            let startedAt: Date?
        }
        /// Optional action card shown after a tool executes (Uber, flight, email, etc.)
        public var toolCard: ToolCard?

        /// Proactive email reminder shown in the Dynamic Island while Max is idle
        public var emailAlert: EmailAlert?
        public var camera: CameraCard?

        public init(phase: Phase, snippet: String, toolCard: ToolCard? = nil, emailAlert: EmailAlert? = nil, camera: CameraCard? = nil) {
            self.phase = phase
            self.snippet = snippet
            self.toolCard = toolCard
            self.emailAlert = emailAlert
            self.camera = camera
        }

        public var statusLabel: String {
            if let camera { return camera.stage.label }
            if let card = toolCard {
                if card.reminderStage == .setting { return "Setting reminder" }
                return "Ready"
            }
            return emailAlert == nil ? phase.label : "New mail"
        }

        public var statusSymbol: String {
            if let camera { return camera.stage.symbol }
            if let toolCard { return toolCard.iconName }
            return emailAlert == nil ? phase.symbolName : "envelope.fill"
        }

        public struct CameraCard: Codable, Hashable {
            public enum Stage: String, Codable, Hashable {
                case open, capturing, captured, identifying, result

                public var label: String {
                    switch self {
                    case .open: "Camera open"
                    case .capturing: "Taking photo…"
                    case .captured: "Photo ready"
                    case .identifying: "Identifying…"
                    case .result: "Identification ready"
                    }
                }

                public var symbol: String {
                    switch self {
                    case .open, .capturing: "camera"
                    case .captured: "photo"
                    case .identifying: "viewfinder"
                    case .result: "checkmark.circle.fill"
                    }
                }
            }

            public let stage: Stage
            public let result: String?
            public let thumbnail: UUID?

            init(stage: Stage, result: String? = nil, thumbnail: UUID? = nil) {
                self.stage = stage
                self.result = result.map { String($0.unicodeScalars.prefix(160)) }
                self.thumbnail = thumbnail
            }

            static var previewDirectory: URL? {
                FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: "group.com.gindausd.max")?
                    .appendingPathComponent("Library/Caches/VisualActivity", isDirectory: true)
            }

            var thumbnailURL: URL? {
                thumbnail.flatMap { Self.previewDirectory?.appendingPathComponent($0.uuidString + ".jpg") }
            }
        }

        // MARK: - Email Alert

        /// Shown persistently in the Dynamic Island when unread important emails exist.
        public struct EmailAlert: Codable, Hashable {
            public var count: Int
            public var latestFrom: String
            public var latestSubject: String

            public init(count: Int, latestFrom: String, latestSubject: String) {
                self.count = count
                self.latestFrom = latestFrom
                self.latestSubject = latestSubject
            }
        }

        public enum Phase: String, Codable, Hashable {
            case idle      // waiting for input
            case listening // mic is active, recording user speech
            case thinking  // waiting for Max’s response
            case speaking  // TTS is playing the response
            case interrupted
            case ended

            public var label: String {
                switch self {
                case .idle:      return "Ready"
                case .listening: return "Listening…"
                case .thinking:  return "Thinking…"
                case .speaking:  return "Speaking…"
                case .interrupted: return "Interrupted"
                case .ended: return "Conversation ended"
                }
            }

            public var symbolName: String {
                switch self {
                case .idle:      return "waveform"
                case .listening: return "mic.fill"
                case .thinking:  return "brain"
                case .speaking:  return "speaker.wave.2.fill"
                case .interrupted: return "exclamationmark.circle"
                case .ended: return "waveform"
                }
            }
        }

        // MARK: - Tool Action Card

        /// A compact card displayed in the Dynamic Island after a tool action completes.
        public struct ToolCard: Codable, Hashable {
            public enum Kind: String, Codable, Hashable {
                case uber, flight, email, call, calendar, directions, news, reminder, weather, thought, alarm, recap, mac, brain
            }
            /// Card type — drives the icon tint and compact trailing icon
            public var kind: Kind
            /// Bold primary line (e.g. "LHR → JFK")
            public var line1: String
            /// Dim secondary line (e.g. "Apr 22 · 2 passengers")
            public var line2: String
            /// SF Symbol name for the leading icon
            public var iconName: String
            public enum ReminderStage: String, Codable, Hashable { case setting, set }
            public var reminderStage: ReminderStage?
            public struct DraftProgress: Codable, Hashable {
                public let id: UUID
                public let recipient: Bool
                public let subject: Bool
                public let body: Bool
                public var complete: Bool { recipient && subject && body }
            }

            public struct Recap: Codable, Hashable {
                public let open: Int
                public let done: Int
                public var openTitle: String?
                public var doneTitle: String?
            }

            public var brainID: UUID?
            public var draft: DraftProgress?
            public var recap: Recap?
            public var navigationPreview: UUID? = nil
            public var navigationURL: URL? = nil
            public var callRequestID: UUID? = nil
            public var routeSummary: String?
            public var attributionURL: URL?
            public var countdownUntil: Date?
            static var navigationDirectory: URL? {
                FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: "group.com.gindausd.max")?.appendingPathComponent("Library/Caches/NavigationActivity", isDirectory: true)
            }
            var navigationImageURL: URL? {
                navigationPreview.flatMap { Self.navigationDirectory?.appendingPathComponent($0.uuidString + ".jpg") }
            }

            public var taskHeading: String? {
                if reminderStage == .setting { return "Setting reminder…" }
                if reminderStage == .set { return "Reminder set" }
                return nil
            }

            public init(kind: Kind, line1: String, line2: String, iconName: String, reminderStage: ReminderStage? = nil) {
                self.kind = kind
                self.line1 = line1
                self.line2 = line2
                self.iconName = iconName
                self.reminderStage = reminderStage
            }
        }
    }

    // MARK: - Static attributes (set once at activity start, never change)

    /// User-visible session label (e.g. "Max is listening")
    public var sessionLabel: String

    public init(sessionLabel: String = "Max AI") {
        self.sessionLabel = sessionLabel
    }
}

extension MaxActivityAttributes.ContentState {
    var activeVoice: Bool { phase == .listening || phase == .thinking || phase == .speaking }
    var hasSnippet: Bool { !snippet.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    var showsKeyboard: Bool { phase == .idle && thought == nil && camera == nil && toolCard == nil }
    var hasCard: Bool { thought != nil || camera != nil || toolCard != nil || emailAlert != nil }

    var isStandby: Bool { phase == .idle && !hasCard && !hasSnippet }
    var showsNudge: Bool { isStandby && (pendingEmails ?? 0) > 0 }

    static let macLifetime: TimeInterval = 180
    static func recentMac(_ date: Date?, at now: Date) -> Bool {
        guard let date else { return false }
        return (0..<macLifetime).contains(now.timeIntervalSince(date))
    }

    var islandLabel: String {
        if let thought { return thought.startedAt == nil ? "Review thought" : "Recording thought" }
        if let camera { return camera.stage.label }
        if activeVoice { return phase.label }
        if let card = toolCard {
            if card.kind == .brain { return "Max Brain" }
            if card.draft != nil { return "Email draft" }
            if card.recap != nil { return "Your day" }
            if let heading = card.taskHeading { return heading }
            if card.kind == .mac { return "Mac status" }
            if card.kind == .directions { return "Directions" }
        }
        if showsNudge { return "Email follow-up" }
        return statusLabel
    }

    var islandSymbol: String {
        if let thought { return thought.startedAt == nil ? "doc.text" : "record.circle" }
        if let camera { return camera.stage.symbol }
        if activeVoice { return phase == .thinking ? "ellipsis" : phase.symbolName }
        if toolCard?.kind == .mac { return "link" }
        if toolCard != nil || emailAlert != nil { return statusSymbol }
        if showsNudge { return "envelope.badge" }
        if phase == .ended { return "stop.circle" }
        return phase == .idle ? "mic" : phase.symbolName
    }

    // Keep private inbox fields and raw drafts out of the cross-process payload.
    func displayState() -> Self {
        var copy = self
        if let mail = emailAlert {
            copy.emailAlert = .init(count: mail.count, latestFrom: "", latestSubject: "")
        }
        if var card = toolCard {
            card.line1 = String(card.line1.unicodeScalars.prefix(125))
            card.line2 = String(card.line2.unicodeScalars.prefix(150))
            copy.toolCard = card
        }
        func fits(_ state: Self) -> Bool {
            ((try? JSONEncoder().encode(state).count) ?? Int.max) < 3800
        }
        if !fits(copy) { copy.snippet = "" }
        if !fits(copy) { copy.toolCard?.line2 = "" }
        if !fits(copy) { copy.toolCard = nil }
        return copy
    }
}
