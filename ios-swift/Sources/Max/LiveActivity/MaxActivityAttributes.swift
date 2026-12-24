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
                case briefing, webSearch, meeting, agent, device, completion, failure, offline, memory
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
            public var macStatusDisabled: Bool?
            public var awaitingConfirmation: Bool?
            public var navigationID: UUID?
            public var routeSummary: String?
            public var routeArrival: Date?
            public var routeInstruction: String?
            public var routeAsOf: Date?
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
    // Stale means the next update was delayed. It cannot authorize a new
    // recording, but it must never remove the user's stop control.
    var canStopIslandVoice: Bool { activeVoice && isVoiceSession == true && thought == nil && camera == nil }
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

    /// A single precedence order for the Lock Screen, compact VoiceOver label,
    /// expanded header and deep link. A tool result can outlive its spoken reply.
    var islandLabel: String {
        if let thought { return thought.startedAt == nil ? "Review thought" : "Recording" }
        if let camera { return camera.stage.label }
        if phase == .interrupted && toolCard?.kind != .offline { return "Interrupted" }
        if let card = toolCard { return card.islandStatus }
        if !activeVoice && emailAlert != nil { return "New mail" }
        if showsNudge { return "Follow-up" }
        switch phase {
        case .idle: return "Ready"
        case .listening: return "Listening"
        case .thinking: return "Thinking"
        case .speaking: return "Speaking"
        case .interrupted: return "Interrupted"
        case .ended: return replyID != nil || hasSnippet ? "Reply" : "Ended"
        }
    }

    var islandSymbol: String {
        if let thought { return thought.startedAt == nil ? "doc.text" : "record.circle" }
        if let camera { return camera.stage.symbol }
        if phase == .interrupted && toolCard?.kind != .offline { return phase.symbolName }
        if activeVoice { return phase == .thinking ? "ellipsis" : phase.symbolName }
        if toolCard?.kind == .mac { return "link" }
        if toolCard?.reminderStage == .set { return "checkmark.circle.fill" }
        if toolCard?.awaitingConfirmation == true { return "questionmark.circle" }
        if toolCard != nil || emailAlert != nil { return statusSymbol }
        if showsNudge { return "envelope.badge" }
        if phase == .ended { return replyID != nil || hasSnippet ? "text.bubble.fill" : "stop.circle" }
        return phase == .idle ? "mic" : phase.symbolName
    }

    // A task's primary tap target and a private answer must remain independent.
    var additionalReplyURL: URL? {
        guard phase == .ended, toolCard != nil, camera == nil, thought == nil, let replyID else { return nil }
        return URL(string: "maxapp://island-reply/\(replyID.uuidString)")
    }

    func islandURL(stale: Bool) -> URL? {
        guard !stale else { return URL(string: "maxapp://island") }
        if camera != nil { return URL(string: "maxapp://camera") }
        if thought != nil { return URL(string: "maxapp://island") }
        if phase != .interrupted, let card = toolCard {
            if let maps = card.safeMapsURL { return maps }
            if card.kind == .uber { return ToolCard.rideURL }
            if let draft = card.draft, draft.complete {
                return URL(string: "maxapp://email-review/\(draft.id.uuidString)")
            }
            if let id = card.brainID { return URL(string: "maxapp://brain/\(id.uuidString)") }
            if let id = card.callRequestID { return URL(string: "maxapp://call/\(id.uuidString)") }
            if card.recap != nil { return URL(string: "maxapp://day") }
            if card.kind == .reminder && card.reminderStage == .set { return URL(string: "maxapp://reminders") }
        }
        if let id = replyID { return URL(string: "maxapp://island-reply/\(id.uuidString)") }
        if !activeVoice && toolCard == nil && emailAlert != nil { return URL(string: "maxapp://inbox") }
        if showsNudge { return URL(string: "maxapp://commitments") }
        if toolCard != nil || canStopIslandVoice { return URL(string: "maxapp://island") }
        return URL(string: "maxapp://listen?source=island")
    }

    /// Keep recognition verbatim. Only split a trailing time phrase that is
    /// actually in the transcript, never infer a date or confirm an action here.
    var voiceLines: (title: String, detail: String?) {
        let value = snippet.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.isEmpty {
            switch phase {
            case .idle: return ("Tap Max to speak", nil)
            case .listening: return ("I’m listening", nil)
            case .thinking: return ("Preparing your reply", nil)
            case .speaking: return ("Max is speaking", nil)
            case .interrupted: return ("Tap Max to try again", nil)
            case .ended: return (replyID != nil ? "Your reply is ready" : "Conversation ended", nil)
            }
        }
        if phase == .listening, let range = value.range(
            of: #"\s+(?=(?:tomorrow|today|tonight|next (?:week|monday|tuesday|wednesday|thursday|friday|saturday|sunday)|at \d{1,2}|in \d+ (?:minutes?|hours?|days?))\b)"#,
            options: [.regularExpression, .caseInsensitive]) {
            return (String(value[..<range.lowerBound]), String(value[range.upperBound...]))
        }
        return (value, nil)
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
            if card.draft != nil {
                // Draft values live only in the authenticated in-memory mail session.
                copy.snippet = ""
                card.line1 = "Email draft"
                card.line2 = ""
            }
            card.routeInstruction = card.routeInstruction.map { String($0.unicodeScalars.prefix(100)) }
            card.routeSummary = card.routeSummary.map { String($0.unicodeScalars.prefix(64)) }
            card.navigationURL = card.safeMapsURL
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

extension MaxActivityAttributes.ContentState.ToolCard {
    // Only a user tap opens the rider experience. Never pass a pickup,
    // destination, price or payment instruction to a third party.
    static let rideURL = URL(string: "https://m.uber.com/")

    static func requestsRideHandoff(_ input: String) -> Bool {
        input.trimmingCharacters(in: .whitespacesAndNewlines).range(
            of: #"^(?:(?:hey\s+)?max[,! ]+)?(?:(?:can|could|would) you )?(?:please )?(?:(?:open|launch) uber|(?:get|book|request|call)(?: me)? an uber)(?:,? please)?[.!?]*$"#,
            options: [.regularExpression, .caseInsensitive]) != nil
    }

    static var rideHandoff: Self {
        .init(kind: .uber, line1: "Uber", line2: "Choose and confirm your ride", iconName: "car.fill")
    }

    var safeMapsURL: URL? {
        guard kind == .directions, let url = navigationURL,
              let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              parts.scheme == "https", parts.host == "maps.apple.com",
              parts.user == nil, parts.password == nil, parts.port == nil,
              parts.path == "/" || parts.path.isEmpty,
              let items = parts.queryItems, items.contains(where: { $0.name == "daddr" && $0.value?.isEmpty == false })
        else { return nil }
        return url
    }

    var islandStatus: String {
        if awaitingConfirmation == true { return "Confirm" }
        if let draft { return draft.complete ? "Draft ready" : "Drafting" }
        if let stage = reminderStage { return stage == .set ? "Reminder set" : "Setting…" }
        switch kind {
        case .directions: return "Directions"
        case .reminder: return "Reminder"
        case .calendar: return "Calendar"
        case .email: return "Email"
        case .call: return "Call"
        case .alarm: return countdownUntil == nil ? "Alarm" : "Timer"
        case .thought: return "Thought"
        case .memory: return "Saved to memory"
        case .brain: return "Max Brain"
        case .mac: return "MacBook"
        case .device: return "Devices"
        case .recap: return "Daily recap"
        case .weather: return "Weather"
        case .news: return "News"
        case .uber: return "Ride"
        case .flight: return "Flights"
        case .briefing: return "Briefing"
        case .meeting: return "Meeting"
        case .webSearch: return "Search"
        case .agent: return "Task"
        case .completion: return "Complete"
        case .failure: return "Needs attention"
        case .offline: return "Offline"
        }
    }
}
