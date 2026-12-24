import Foundation
import Combine

@MainActor
final class FactApproval: ObservableObject {
    static let shared = FactApproval()
    @Published private(set) var pending: FactProposal?
    private var waiter: CheckedContinuation<String?, Never>?

    func request(_ proposal: FactProposal) async -> String? {
        guard pending == nil, StorageService.shared.accountScope == proposal.account else { return nil }
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                guard !Task.isCancelled else { continuation.resume(returning: nil); return }
                waiter = continuation
                pending = proposal
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.finish(id: proposal.id, value: nil) }
        }
    }

    func finish(id: UUID, value: String?) {
        guard let proposal = pending, proposal.id == id else { return }
        let result = value.flatMap { StorageService.shared.saveApprovedFact(proposal, value: $0) }
        pending = nil
        let continuation = waiter
        waiter = nil
        continuation?.resume(returning: result)
    }

    func cancel() {
        if let pending { finish(id: pending.id, value: nil) }
    }
}
