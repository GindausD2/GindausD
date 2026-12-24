import Foundation

// Session-only. Field values never enter ContentState, a URL, defaults or model history.
struct IslandMail: Identifiable, Equatable {
    let id = UUID()
    let scope: String
    let expires: Date
    var recipient = ""
    var subject = ""
    var body = ""

    var progress: ToolCard.DraftProgress {
        .init(id: id, recipient: !recipient.isEmpty, subject: !subject.isEmpty, body: !body.isEmpty)
    }

    var prompt: String {
        if recipient.isEmpty { return "What’s the recipient’s email address?" }
        if subject.isEmpty { return "What’s the subject?" }
        if body.isEmpty { return "What should the email say?" }
        return "Your draft is ready. Tap Review to check it and choose Send in Mail."
    }

    var card: ToolCard {
        var result = ToolCard(kind: .email, line1: "Email draft", line2: "", iconName: "envelope")
        result.draft = progress
        return result
    }

    static func address(_ input: String) -> String? {
        let value = input.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: " at ", with: "@", options: .caseInsensitive)
            .replacingOccurrences(of: " dot ", with: ".", options: .caseInsensitive)
            .replacingOccurrences(of: #"\s*([@.])\s*"#, with: "$1", options: .regularExpression)
            .replacingOccurrences(of: #"[.,!?]$"#, with: "", options: .regularExpression)
        guard value.count <= 254, !value.contains(".."),
              value.range(of: #"^[A-Za-z0-9_+%-][A-Za-z0-9._+%-]*@[A-Za-z0-9-]+(?:\.[A-Za-z0-9-]+)+$"#,
                          options: .regularExpression) != nil else { return nil }
        return value
    }

    mutating func receive(_ text: String) {
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        if recipient.isEmpty { recipient = Self.address(clean) ?? ""; return }
        if subject.isEmpty {
            guard clean.count <= 180, clean.rangeOfCharacter(from: .controlCharacters) == nil else { return }
            subject = clean
        } else if body.isEmpty, clean.count <= 4000 {
            body = clean
        }
    }
}

@MainActor
final class IslandMailSession {
    static let shared = IslandMailSession()
    private var draft: IslandMail?
    var collecting: Bool { draft?.progress.complete == false }
    private var expiry: Task<Void, Never>?

    func canReceiveField(scope: String, now: Date = .now) -> Bool {
        guard let draft else { return false }
        return draft.scope == scope && now < draft.expires && !draft.progress.complete
    }

    func reset() {
        expiry?.cancel()
        expiry = nil
        draft = nil
    }

    private func current(scope: String, now: Date) -> IslandMail? {
        guard let draft, draft.scope == scope, now < draft.expires else { reset(); return nil }
        return draft
    }

    func review(_ id: UUID, scope: String, now: Date = .now) -> IslandMail? {
        guard let item = current(scope: scope, now: now), item.id == id, item.progress.complete else { return nil }
        reset()
        return item
    }

    func respond(_ question: String, scope: String, now: Date = .now) -> (ToolCard?, String)? {
        let raw = question.trimmingCharacters(in: .whitespacesAndNewlines)
        let phrase = raw.lowercased().trimmingCharacters(in: .punctuationCharacters)
        let current = self.current(scope: scope, now: now)
        if current != nil && ["discard email", "discard draft", "cancel email", "cancel draft", "cancel"].contains(phrase) {
            reset()
            return (nil, "Email draft discarded.")
        }
        if let current, ["review email", "review draft", "show my draft", "send it", "send email"].contains(phrase) {
            return (current.card, current.prompt)
        }
        let start = #"^(?:hey\s+)?(?:max[, ]+)?(?:please\s+)?(?:write|draft|compose|send)\s+(?:(?:an?|the)\s+)?e-?mail(?:\s+to\b|[.!?]*$)"#
        var next: IslandMail
        if let range = raw.range(of: start, options: [.regularExpression, .caseInsensitive]) {
            next = IslandMail(scope: scope, expires: now.addingTimeInterval(300))
            // Allow one turn with named fields, or ask separately for each.
            let remainder = String(raw[range.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
            let sections = remainder.replacingOccurrences(of: #"[,.]?\s+(?:with\s+(?:the\s+)?)?subject[: ,]+"#,
                with: "\n", options: [.regularExpression, .caseInsensitive])
                .replacingOccurrences(of: #"[,.]?\s+(?:and\s+)?body[: ,]+"#, with: "\n", options: [.regularExpression, .caseInsensitive])
                .components(separatedBy: "\n")
            if let address = IslandMail.address(sections[0]) { next.recipient = address }
            if sections.count == 3, !next.recipient.isEmpty {
                next.receive(sections[1])
                if !next.subject.isEmpty { next.receive(sections[2]) }
            }
        } else if let item = current, !item.progress.complete {
            next = item
            next.receive(raw)
        } else { return nil }

        remember(next, now: now)
        return (next.card, next.prompt)
    }

    // The in-app tool uses the same validation and explicit Mail review as voice.
    // A failed field never falls through to the next field or a mailto: URL.
    func prepare(to: String, subject: String, body: String, scope: String, now: Date = .now) -> ToolCard? {
        var next = IslandMail(scope: scope, expires: now.addingTimeInterval(300))
        next.receive(to)
        guard next.progress.recipient else { return nil }
        next.receive(subject)
        guard next.progress.subject else { return nil }
        next.receive(body)
        guard next.progress.complete else { return nil }
        remember(next, now: now)
        return next.card
    }

    func expiration(_ id: UUID) -> Date? { draft?.id == id ? draft?.expires : nil }

    private func remember(_ next: IslandMail, now: Date) {
        draft = next
        expiry?.cancel()
        let id = next.id
        let wait = max(0, next.expires.timeIntervalSince(now))
        expiry = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(wait)) } catch { return }
            guard self?.draft?.id == id else { return }
            self?.reset()
            LiveActivityService.shared.clearDraft(id)
        }
    }

    func hidesInput(_ text: String) -> Bool {
        draft?.progress.complete == false ||
            text.range(of: #"\be-?mail\b|@"#, options: [.caseInsensitive, .regularExpression]) != nil
    }

    func endTurn() {
        if let draft, !draft.progress.complete {
            LiveActivityService.shared.clearDraft(draft.id)
            reset()
        }
    }
}
