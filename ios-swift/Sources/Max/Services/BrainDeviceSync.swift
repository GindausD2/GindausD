import Foundation
import CloudKit
import CryptoKit

/// Only explicit sync requests read/write the existing iPad categories.
/// Legacy unscoped iCloud keys are never imported or deleted.
@MainActor
enum BrainDeviceSync {
    struct Payload: Codable {
        let owner: UUID
        let appearance: String
        let cards: [MemoryCard]
        let messages: [Message]

        func encoded() throws -> Data {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            encoder.dateEncodingStrategy = .iso8601
            let data = try encoder.encode(self)
            guard data.count <= 450_000 else { throw BrainError.invalid }
            return data
        }

        @MainActor static func current(owner: UUID) -> Self {
            let store = StorageService.shared
            let messages = Message.nonprivateHistory(store.loadMessages()).filter(BrainDeviceSync.eligible)
            return .init(owner: owner, appearance: store.loadSettings().colorScheme,
                         cards: store.loadMemoryCards(), messages: messages)
        }
    }

    private nonisolated static func eligible(_ message: Message) -> Bool {
        ["user", "assistant"].contains(message.role) && !message.isStreaming && message.isPrivateRecall != true &&
        message.memoryReferences == nil && message.lifeMemoryReference == nil &&
        message.followUpMeetingReferences == nil && message.peopleRecallChoices == nil
    }

    private static func hash(_ bytes: Data) -> Data { Data(SHA256.hash(data: bytes)) }
    private static func recordID(_ owner: UUID) -> CKRecord.ID {
        let token = hash(Data(owner.uuidString.utf8)).map { String(format: "%02x", $0) }.joined()
        return .init(recordName: "max-pad-v2-" + token)
    }
    private static func state(_ owner: UUID) -> String { "max.account." + owner.uuidString + ".padDigest" }

    private static let journal = BrainRemovalJournal(defaults: .standard)
    private static var draining = false
    private static var container: CKContainer { CKContainer(identifier: "iCloud.com.gindausd.max") }
    static func accountToken() async throws -> String {
        let id = try await container.userRecordID()
        return hash(Data(("MaxBrain/account/" + id.recordName).utf8)).map { String(format: "%02x", $0) }.joined()
    }

    static func queueRevoke(_ code: UUID, account: String) {
        journal.enqueue(.init(account: account, record: BrainCloud.id(code).recordName))
        Task { await retryRemovals() }
    }

    // Only after the server has confirmed account deletion. Signing out leaves
    // the user's persistent handoff snapshot intact.
    static func deletedAccount(_ owner: UUID) {
        guard let token = UserDefaults.standard.string(forKey: state(owner) + ".apple") else { return }
        journal.enqueue(.init(account: token, record: recordID(owner).recordName))
        Task { await retryRemovals() }
    }

    static func retryRemovals() async {
        guard !draining, !journal.pending.isEmpty else { return }
        draining = true
        defer { draining = false }
        guard let token = try? await accountToken() else { return }
        for ticket in journal.entries(account: token) {
            guard !Task.isCancelled, (try? await accountToken()) == token else { return }
            do {
                _ = try await BrainCloud.database.deleteRecord(withID: CKRecord.ID(recordName: ticket.record))
            } catch let error as CKError where error.code == .unknownItem {
                // A previous deletion can succeed even if the response is lost.
            } catch { continue }
            guard (try? await accountToken()) == token else { return }
            journal.confirm(ticket, account: token)
        }
    }

    static func sync(_ scope: String) async throws -> String {
        let owner = try BrainHost.vault(scope).owner
        let database = container.privateCloudDatabase
        let account = try await accountToken()
        let accountKey = state(owner) + ".apple"
        if let previous = UserDefaults.standard.string(forKey: accountKey), previous != account {
            throw BrainError.access
        }
        let id = recordID(owner)
        let record: CKRecord
        let existing: Data?
        do {
            let fetched = try await database.record(for: id)
            guard let data = fetched.encryptedValues["snapshot"] as? Data else { throw BrainError.corrupt }
            record = fetched
            existing = data
        } catch let error as CKError where error.code == .unknownItem {
            record = CKRecord(recordType: "MaxPadSnapshot", recordID: id)
            existing = nil
        }
        try Task.checkCancellation()
        guard try await accountToken() == account,
              try BrainHost.vault(scope).owner == owner else { throw BrainError.access }
        let base = UserDefaults.standard.data(forKey: state(owner))
        let payload = Payload.current(owner: owner)
        let bytes = try payload.encoded()
        let local = hash(bytes)
        let previousLocal = UserDefaults.standard.data(forKey: state(owner) + ".received")
        let comparable = previousLocal == local ? base ?? local : local
        let decision = BrainSyncDecision.decide(local: comparable, remote: existing.map(hash), base: base,
                                               empty: payload.cards.isEmpty && payload.messages.isEmpty)
        guard decision != .conflict, !AuthService.shared.isLoading else { throw BrainError.conflict }
        UserDefaults.standard.set(account, forKey: accountKey)
        switch decision {
        case .conflict: throw BrainError.conflict
        case .identical:
            UserDefaults.standard.set(comparable, forKey: state(owner))
            return "The reviewed versions are up to date."
        case .upload:
            record.encryptedValues["snapshot"] = bytes as CKRecordValue
            _ = try await database.save(record)
            guard try await accountToken() == account, try BrainHost.vault(scope).owner == owner else { throw BrainError.access }
        case .receive:
            guard let existing, existing.count <= 450_000 else { throw BrainError.corrupt }
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            let value = try decoder.decode(Payload.self, from: existing)
            guard value.owner == owner, ["system","light","dark"].contains(value.appearance),
                  Set(value.cards.map(\.id)).count == value.cards.count,
                  Set(value.messages.map(\.id)).count == value.messages.count,
                  value.messages.allSatisfy(Self.eligible) else {
                throw BrainError.access
            }
            let store = StorageService.shared
            var settings = store.loadSettings()
            settings.colorScheme = value.appearance
            store.saveSettings(settings)
            let removed = Set(payload.cards.map(\.id)).subtracting(value.cards.map(\.id))
            store.saveMemoryCards(value.cards)
            if !removed.isEmpty {
                _ = store.updateConnectedMemory(scope: scope) { graph in
                    for id in removed { graph.removeReferences(to: "card:" + id) }
                }
            }
            var history = Message.nonprivateHistory(value.messages)
            if !history.isEmpty {
                // Import into History instead of replacing an active conversation or feeding it to a model.
                for i in history.indices { history[i].isPrivateRecall = true }
                store.saveConversation(Conversation(id: "ipad-" + hash(existing).prefix(12).map { String(format: "%02x", $0) }.joined(),
                    title: "Reviewed device handoff", messages: history, startedAt: history.first?.timestamp ?? Date(), updatedAt: Date()))
            }
            let received = try Payload.current(owner: owner).encoded()
            UserDefaults.standard.set(hash(received), forKey: state(owner) + ".received")
            UserDefaults.standard.set(hash(existing), forKey: state(owner))
            return "Received cards and appearance. Any imported chat is in History."
        }
        UserDefaults.standard.removeObject(forKey: state(owner) + ".received")
        UserDefaults.standard.set(local, forKey: state(owner))
        return "Saved this version in your private iCloud account."
    }

    static func remove(_ scope: String) async throws {
        let owner = try BrainHost.vault(scope, management: true).owner
        let account = try await accountToken()
        let previous = UserDefaults.standard.string(forKey: state(owner) + ".apple")
        guard previous == nil || previous == account, try BrainHost.vault(scope, management: true).owner == owner else {
            throw BrainError.access
        }
        do { _ = try await BrainCloud.database.deleteRecord(withID: recordID(owner)) }
        catch let error as CKError where error.code == .unknownItem {}
        guard try await accountToken() == account else { throw BrainError.access }
        UserDefaults.standard.removeObject(forKey: state(owner) + ".apple")
        UserDefaults.standard.removeObject(forKey: state(owner))
        UserDefaults.standard.removeObject(forKey: state(owner) + ".received")
    }
}
