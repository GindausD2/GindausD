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
