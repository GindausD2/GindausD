import Foundation

/// Three-way detection for the explicit iPad snapshot. A device which has not
/// seen the remote version can receive into an empty store, never overwrite it.
enum BrainSyncDecision: Equatable {
    case upload, receive, identical, conflict
    static func decide(local: Data, remote: Data?, base: Data?, empty: Bool) -> Self {
        guard let remote else { return base == nil ? .upload : .conflict }
        if local == remote { return .identical }
        guard let base else { return empty ? .receive : .conflict }
        if remote == base { return .upload }
        if local == base { return .receive }
        return .conflict
    }
}


/// A deletion ticket contains only opaque digests. Never persist an exchange code,
/// skill content or raw Apple account identifier in the retry journal.
struct BrainRemoval: Codable, Hashable {
    let account: String
    let record: String

    var valid: Bool {
        func digest(_ part: String) -> Bool {
            part.utf8.count == 64 && part.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
        }
        return digest(account) && ["max-skill-", "max-pad-v2-"].contains { prefix in
            record.hasPrefix(prefix) && digest(String(record.dropFirst(prefix.count)))
        }
    }
}

/// Serialized by the main actor in the host. Persist before removing a local key.
/// Reread at acknowledgement so that concurrent additions cannot be lost.
struct BrainRemovalJournal {
    let defaults: UserDefaults
    private let key = "max.privateCloud.pendingRemoval.v1"
    var pending: Set<BrainRemoval> {
        guard let data = defaults.data(forKey: key),
              let entries = try? JSONDecoder().decode(Set<BrainRemoval>.self, from: data) else { return [] }
        return entries.filter(\.valid)
    }
    func entries(account: String) -> Set<BrainRemoval> {
        pending.filter { $0.account == account }
    }
    func enqueue(_ ticket: BrainRemoval) {
        guard ticket.valid else { return }
        save(pending.union([ticket]))
    }
    func confirm(_ ticket: BrainRemoval, account: String) {
        guard ticket.account == account else { return }
        save(pending.subtracting([ticket]))
    }
    private func save(_ items: Set<BrainRemoval>) {
        if items.isEmpty { defaults.removeObject(forKey: key) }
        else if let bytes = try? JSONEncoder().encode(items) { defaults.set(bytes, forKey: key) }
    }
}
