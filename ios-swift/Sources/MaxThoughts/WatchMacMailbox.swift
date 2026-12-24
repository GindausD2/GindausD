#if os(macOS) || os(watchOS) || os(iOS)
import CloudKit
import Foundation

/// An independent, same-Apple-account inbox. Never reuse a Max Brain code,
/// grant access to thoughts, or pass commands to an executable.
@MainActor
enum WatchMacMailbox {
    private static let container = CKContainer(identifier: "iCloud.com.gindausd.max")
    private static let recordID = CKRecord.ID(recordName: "max-watch-request-v1")
    private static let type = "MaxWatchRequest"
    private static var database: CKDatabase { container.privateCloudDatabase }

    static func account() async throws -> CKRecord.ID {
        #if os(iOS)
        let scope = StorageService.shared.accountScope
        guard AuthService.shared.currentUser?.id == scope, !AuthService.shared.isDemoExpired,
              try await MacPresence.linked(scope: scope) else { throw CancellationError() }
        #endif
        let id = try await container.userRecordID()
        try Task.checkCancellation()
        #if os(iOS)
        guard StorageService.shared.accountScope == scope, AuthService.shared.currentUser?.id == scope else {
            throw CancellationError()
        }
        #endif
        return id
    }

    private static func load() async throws -> (CKRecord, WatchMacRequest?) {
        let record: CKRecord
        do {
            record = try await database.record(for: recordID)
        } catch let error as CKError where error.code == .unknownItem {
            return (CKRecord(recordType: type, recordID: recordID), nil)
        }
        guard record.recordType == type, record.recordChangeTag != nil,
              let data = record.encryptedValues["payload"] as? Data,
              data.count <= 16_384 else { throw WatchMacRequest.Change.invalid }
        let request = try JSONDecoder().decode(WatchMacRequest.self, from: data)
        try request.validate()
        return (record, request)
    }

    // save(_:) checks the fetched change tag. Never retry a conflict by
    // replaying against the newer request or executing an unconfirmed claim.
    private static func save(_ request: WatchMacRequest, in record: CKRecord,
                             owner: CKRecord.ID) async throws {
        try request.validate()
        record.encryptedValues["payload"] = try JSONEncoder().encode(request) as NSData
        guard try await account() == owner else { throw CancellationError() }
        try Task.checkCancellation()
        _ = try await database.save(record)
        try Task.checkCancellation()
        guard try await account() == owner else { throw CancellationError() }
    }

    static func read(owner: CKRecord.ID) async throws -> WatchMacRequest? {
        let (record, value) = try await load()
        guard try await account() == owner else { throw CancellationError() }
        guard let value else { return nil }
        if Date() >= value.deadline {
            if !value.draft.isEmpty {
                try await save(value.redactedAfterExpiry(now: Date()), in: record, owner: owner)
            }
            return nil
        }
        return value
    }

    #if os(watchOS) || os(iOS)
    static func submit(_ request: WatchMacRequest, owner: CKRecord.ID) async throws {
        let (record, value) = try await load()
        guard request.phase == .waiting, Date() < request.deadline,
              value?.canReplace(at: Date()) != false else { throw WatchMacRequest.Change.conflict }
        try await save(request, in: record, owner: owner)
    }
    #endif

    static func update(_ expected: WatchMacRequest, to phase: WatchMacRequest.Phase,
                       owner: CKRecord.ID) async throws -> WatchMacRequest {
        let (record, current) = try await load()
        guard let current else { throw WatchMacRequest.Change.conflict }
        let changed = try current.changing(phase, expected: expected, now: Date())
        try await save(changed, in: record, owner: owner)
        return changed
    }
}
#endif
