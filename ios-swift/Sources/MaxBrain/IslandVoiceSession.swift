import Foundation

/// The intent starts recording. The app owns the bounded conversation after
/// the microphone and its visible Live Activity are both running. Waiting for
/// every follow-up inside perform() can exceed the system's intent deadline.
@MainActor
final class IslandVoiceSession {
    private var task: Task<Void, Error>?
    var isRunning: Bool { task != nil }
    func cancel() { task?.cancel() }

    func run(returnWhenListening: Bool,
             operation: @escaping @MainActor (_ listening: @escaping @MainActor () -> Void) async throws -> Void) async throws {
        try Task.checkCancellation()
        guard task == nil else { throw CancellationError() }
        let (startup, signal) = AsyncThrowingStream<Void, Error>.makeStream()
        let conversation = Task {
            defer { self.task = nil }
            do {
                try Task.checkCancellation()
                try await operation { signal.finish() }
                try Task.checkCancellation()
                signal.finish()
            } catch {
                signal.finish(throwing: error)
                throw error
            }
        }
        task = conversation
        try await withTaskCancellationHandler {
            if returnWhenListening {
                // A setup failure must reach the intent's foreground fallback.
                for try await _ in startup {}
                try Task.checkCancellation()
            } else {
                try await conversation.value
            }
        } onCancel: { conversation.cancel() }
    }
}

/// Request finite time for recognition finalization, reasoning and speech
/// preparation. Release as soon as audio resumes. Never use silent playback.
@MainActor
final class IslandReplyBudget {
    typealias Expiration = @MainActor @Sendable () -> Void
    private var token: UUID?
    private var release: (() -> Void)?

    @discardableResult
    func start(acquire: (@escaping Expiration) -> (() -> Void)?, onExpiry: @escaping @MainActor () -> Void) -> Bool {
        finish()
        let id = UUID()
        token = id
        let end = acquire { [weak self] in
            guard let self, self.token == id else { return }
            self.finish()
            onExpiry()
        }
        guard token == id, let end else {
            token = nil
            end?()
            return false
        }
        release = end
        return true
    }

    func finish() {
        token = nil
        let end = release
        release = nil
        end?()
    }
}

/// A cold launch initially puts storage into a signed-out scope. Only an
/// actual restoration of the last account can retain the existing activity.
enum IslandRestoration {
    static func canResume(restoring: Bool, hadUser: Bool, previousScope: String, userID: String?) -> Bool {
        guard restoring, !hadUser, let userID, UUID(uuidString: userID) != nil else { return false }
        return previousScope == userID
    }
}
