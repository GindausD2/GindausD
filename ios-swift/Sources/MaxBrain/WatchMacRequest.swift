import Foundation

/// One request at a time per private Apple account. No executable strings,
/// file paths, remote app identifiers or unattended approvals.
struct WatchMacRequest: Codable, Equatable {
    enum Action: String, Codable, CaseIterable {
        case plan, write, codexDraft
        var title: String {
            switch self {
            case .plan: "Open Calendar and Reminders"
            case .write: "Open TextEdit"
            case .codexDraft: "Prepare a Codex draft"
            }
        }
    }
    enum Phase: String, Codable {
        case waiting, claimed, cancelled, declined, opened, unverified, draftReady
    }
    enum Change: Error { case invalid, expired, conflict }
    static let lifetime: TimeInterval = 300
    let id: UUID
    let issued: Date
    let action: Action
    private(set) var draft: String
    private(set) var phase: Phase

    init(action: Action, draft: String = "", now: Date) throws {
        id = UUID()
        issued = now
        self.action = action
        self.draft = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        phase = .waiting
        try validate()
    }

    var deadline: Date { issued.addingTimeInterval(Self.lifetime) }
    var pending: Bool { phase == .waiting || phase == .claimed }
    var reference: String { String(id.uuidString.prefix(6)) }

    func validate() throws {
        guard issued.timeIntervalSinceReferenceDate.isFinite,
              !(phase == .opened && action == .codexDraft),
              !(phase == .draftReady && action != .codexDraft) else { throw Change.invalid }
        if action == .codexDraft && phase == .waiting {
            guard !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  draft.utf8.count <= 2000,
                  draft.unicodeScalars.allSatisfy({
                      !CharacterSet.controlCharacters.contains($0) || $0 == "\n"
                  }) else { throw Change.invalid }
        } else if !draft.isEmpty { throw Change.invalid }
    }

    func canReplace(at now: Date) -> Bool { !pending || now >= deadline }

    func redactedAfterExpiry(now: Date) throws -> Self {
        guard now >= deadline, phase == .waiting else { throw Change.conflict }
        var value = self
        value.draft = ""
        value.phase = .cancelled
        return value
    }

    func changing(_ next: Phase, expected: Self, now: Date) throws -> Self {
        try validate()
        guard self == expected else { throw Change.conflict }
        guard now >= issued.addingTimeInterval(-30), now < deadline else { throw Change.expired }
        switch (phase, next) {
        case (.waiting, .claimed), (.waiting, .declined), (.waiting, .cancelled),
             (.claimed, .opened), (.claimed, .unverified), (.claimed, .draftReady):
            break
        default:
            throw Change.conflict
        }
        var value = self
        value.phase = next
        // Keep the draft in the receiving Mac's review window only.
        value.draft = ""
        try value.validate()
        return value
    }
}
