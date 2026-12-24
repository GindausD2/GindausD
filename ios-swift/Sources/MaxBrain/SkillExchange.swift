import Foundation

/// A short-lived private exchange. A peer can suggest a procedure but cannot
/// authorize a run, copy the owner's results or schedule it. The owner reviews
/// each new plan. Only the owner can refresh the published catalog.
struct SkillExchange: Codable, Equatable {
    struct Entry: Codable, Equatable, Identifiable {
        let id: UUID
        let version: Int
        let plan: SkillPlan
        let expires: Date?
    }
    let owner: UUID
    let channel: UUID
    var revision = UUID()
    var until: Date
    var catalog: [Entry]
    var proposal: SkillPlan?

    init(book: BrainBook, now: Date) throws {
        guard let code = book.channel else { throw BrainError.revoked }
        owner = book.owner
        channel = code
        until = now.addingTimeInterval(900)
        catalog = book.skills.filter {
            book.tombstones[$0.id] == nil && $0.isActive(now) && $0.plan.project == nil
        }.map { Entry(id: $0.id, version: $0.version, plan: $0.plan, expires: $0.expires) }
    }

    func read(code: UUID, owner expected: UUID? = nil, now: Date) throws -> [Entry] {
        guard code == channel, expected == nil || expected == owner, now < until,
              until.timeIntervalSince(now) <= 901, catalog.count <= 100 else { throw BrainError.revoked }
        return try catalog.filter { $0.expires.map { $0 > now } ?? true }.map {
            try $0.plan.validate()
            guard $0.plan.project == nil else { throw BrainError.blocked }
            return $0
        }
    }

    // The peer must explicitly run the current, reviewed version against its
    // own permitted inputs. Never copy a schedule, remote report or receipt.
    func preview(_ selected: Entry, code: UUID, context: BrainContext, now: Date) throws -> BrainContext.Report {
        let active = try read(code: code, owner: context.owner, now: now)
        guard active.contains(selected) else { throw BrainError.conflict }
        let item = BrainSkill(id: selected.id, current: .init(number: selected.version,
                              plan: selected.plan, approvedAt: now), expires: selected.expires)
        return try context.prepare(item)
    }

    mutating func propose(_ plan: SkillPlan, code: UUID, expected: UUID, at now: Date) throws {
        _ = try read(code: code, now: now)
        guard expected == revision, proposal == nil, plan.project == nil else { throw BrainError.conflict }
        try plan.validate()
        proposal = plan
        revision = UUID()
    }

    func proposed(for book: BrainBook, now: Date) throws -> SkillPlan {
        guard let code = book.channel, let proposal, proposal.project == nil else { throw BrainError.revoked }
        _ = try read(code: code, owner: book.owner, now: now)
        try proposal.validate()
        guard !book.skills.contains(where: { $0.plan.key == proposal.key }) else { throw BrainError.conflict }
        return proposal
    }
}

#if canImport(CloudKit) && canImport(CryptoKit)
import CloudKit
import CryptoKit

/// CKRecord system fields perform compare-and-swap on save. An unavailable
/// private account or conflict never falls back to public storage or blind overwrite.
enum BrainCloud {
    static var database: CKDatabase { CKContainer(identifier: "iCloud.com.gindausd.max").privateCloudDatabase }
    static func key(_ code: UUID) -> SymmetricKey {
        SymmetricKey(data: Data(SHA256.hash(data: Data(("MaxBrain/v1/" + code.uuidString).utf8))))
    }
    static func id(_ code: UUID) -> CKRecord.ID {
        let bytes = SHA256.hash(data: Data(("channel/" + code.uuidString).utf8))
        return CKRecord.ID(recordName: "max-skill-" + bytes.map { String(format: "%02x", $0) }.joined())
    }
    static func encode(_ packet: SkillExchange) throws -> Data {
        guard let data = try AES.GCM.seal(JSONEncoder().encode(packet), using: key(packet.channel)).combined,
              data.count <= 256_000 else { throw BrainError.invalid }
        return data
    }
    static func decode(_ record: CKRecord, code: UUID) throws -> SkillExchange {
        guard record.recordID == id(code), let data = record["payload"] as? Data, data.count <= 256_000 else {
            throw BrainError.revoked
        }
        let bytes = try AES.GCM.open(AES.GCM.SealedBox(combined: data), using: key(code))
        let packet = try JSONDecoder().decode(SkillExchange.self, from: bytes)
        _ = try packet.read(code: code, now: Date())
        return packet
    }
    static func publish(_ packet: SkillExchange) async throws {
        let record = CKRecord(recordType: "MaxSkillExchange", recordID: id(packet.channel))
        record["payload"] = try encode(packet) as CKRecordValue
        try Task.checkCancellation()
        _ = try await database.save(record)
    }
    static func fetch(_ code: UUID) async throws -> SkillExchange {
        let record = try await database.record(for: id(code))
        return try decode(record, code: code)
    }
    static func propose(_ plan: SkillPlan, code: UUID, revision: UUID) async throws {
        let record = try await database.record(for: id(code))
        var packet = try decode(record, code: code)
        try packet.propose(plan, code: code, expected: revision, at: Date())
        record["payload"] = try encode(packet) as CKRecordValue
        try Task.checkCancellation()
        _ = try await database.save(record)
    }
    static func revoke(_ code: UUID) async throws {
        do { _ = try await database.deleteRecord(withID: id(code)) }
        catch let error as CKError where error.code == .unknownItem { return }
    }
}
#endif
