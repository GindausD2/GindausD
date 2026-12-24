#if os(macOS) || os(iOS)
import CloudKit
import CryptoKit
import Foundation

// A timestamp in the already linked private iCloud database. Neither side
// publishes device identifiers, screen content, commands or task details.
enum MacPresence {
    private static var database: CKDatabase {
        CKContainer(identifier: "iCloud.com.gindausd.max").privateCloudDatabase
    }

    private static func link(in db: CKDatabase) async throws -> String {
        let link = try await db.record(for: .init(recordName: "max-account-link"))
        guard let key = link["scope"] as? String, !key.isEmpty else { throw CancellationError() }
        return key
    }

    private static var recordID: CKRecord.ID { .init(recordName: "max-mac-presence-v1") }

    #if os(macOS)
    static func reportWhileEnabled() async {
        let db = database
        while !Task.isCancelled {
            do {
                let scope = try await link(in: db)
                let record: CKRecord
                do { record = try await db.record(for: recordID) }
                catch let error as CKError where error.code == .unknownItem {
                    record = CKRecord(recordType: "MaxMacPresence", recordID: recordID)
                }
                try Task.checkCancellation()
                record["scope"] = scope as CKRecordValue
                record["seen"] = Date() as CKRecordValue
                _ = try await db.save(record)
            } catch {
                // A missing link, offline Mac or disabled iCloud must age out on iPhone.
            }
            do { try await Task.sleep(for: .seconds(90)) } catch { return }
        }
    }
    #else
    static func linked(scope: String) async throws -> Bool {
        guard UUID(uuidString: scope) != nil else { return false }
        let key = Data(SHA256.hash(data: Data(scope.lowercased().utf8))).base64EncodedString()
        return try await link(in: database) == key
    }

    static func lastSeen(scope: String) async throws -> Date? {
        let db = database
        let key = Data(SHA256.hash(data: Data(scope.lowercased().utf8))).base64EncodedString()
        guard try await link(in: db) == key else { return nil }
        let record = try await db.record(for: recordID)
        guard record["scope"] as? String == key, let server = record.modificationDate,
              let seen = record["seen"] as? Date else { return nil }
        return min(server, seen)
    }
    #endif
}
#endif
