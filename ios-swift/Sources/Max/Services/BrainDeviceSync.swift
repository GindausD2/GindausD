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
            let messages = store.loadMessages().filter {
                !$0.isStreaming && $0.isPrivateRecall != true && $0.memoryReferences == nil &&
                $0.lifeMemoryReference == nil && $0.followUpMeetingReferences == nil && $0.peopleRecallChoices == nil
            }
            return .init(owner: owner, appearance: store.loadSettings().colorScheme,
                         cards: store.loadMemoryCards(), messages: messages)
        }
    }

    private static func hash(_ bytes: Data) -> Data { Data(SHA256.hash(data: bytes)) }
    private static func recordID(_ owner: UUID) -> CKRecord.ID {
        let token = hash(Data(owner.uuidString.utf8)).map { String(format: "%02x", $0) }.joined()
        return .init(recordName: "max-pad-v2-" + token)
    }
    private static func state(_ owner: UUID) -> String { "max.account." + owner.uuidString + ".padDigest" }

    static func sync(_ scope: String) async throws -> String {
        let owner = try BrainHost.vault(scope).owner
        let container = CKContainer(identifier: "iCloud.com.gindausd.max")
        let database = container.privateCloudDatabase
        let account = try await container.userRecordID()
        let id = recordID(owner)
        let record: CKRecord
        let existing: Data?
        do {
            record = try await database.record(for: id)
            guard let data = record.encryptedValues["snapshot"] as? Data else { throw BrainError.corrupt }
            existing = data
        } catch let error as CKError where error.code == .unknownItem {
            record = CKRecord(recordType: "MaxPadSnapshot", recordID: id)
            existing = nil
        }
        try Task.checkCancellation()
        guard try await container.userRecordID() == account,
              try BrainHost.vault(scope).owner == owner else { throw BrainError.access }
        let base = UserDefaults.standard.data(forKey: state(owner))
        let payload = Payload.current(owner: owner)
        let bytes = try payload.encoded()
        let local = hash(bytes)
        let previousLocal = UserDefaults.standard.data(forKey: state(owner) + ".received")
        let comparable = previousLocal == local ? base ?? local : local
        let decision = BrainSyncDecision.decide(local: comparable, remote: existing.map(hash), base: base,
                                               empty: payload.cards.isEmpty && payload.messages.isEmpty)
        switch decision {
        case .conflict: throw BrainError.conflict
        case .identical:
            UserDefaults.standard.set(comparable, forKey: state(owner))
            return "The reviewed versions are up to date."
        case .upload:
            record.encryptedValues["snapshot"] = bytes as CKRecordValue
            _ = try await database.save(record)
            guard try BrainHost.vault(scope).owner == owner else { throw BrainError.access }
        case .receive:
            guard let existing else { throw BrainError.corrupt }
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            let value = try decoder.decode(Payload.self, from: existing)
            guard value.owner == owner, ["system","light","dark"].contains(value.appearance),
                  value.messages.allSatisfy({ ["user","assistant"].contains($0.role) && $0.isPrivateRecall != true && !$0.isStreaming }) else {
                throw BrainError.access
            }
            let store = StorageService.shared
            var settings = store.loadSettings()
            settings.colorScheme = value.appearance
            store.saveSettings(settings)
            store.saveMemoryCards(value.cards)
            if !value.messages.isEmpty {
                // Import into History instead of replacing an active conversation or feeding it to a model.
                var history = value.messages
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
        do { _ = try await BrainCloud.database.deleteRecord(withID: recordID(owner)) }
        catch let error as CKError where error.code == .unknownItem {}
        UserDefaults.standard.removeObject(forKey: state(owner))
        UserDefaults.standard.removeObject(forKey: state(owner) + ".received")
    }
}
