import CloudKit
import Combine
import CryptoKit
import Foundation

struct MaxThought: Codable, Identifiable {
    var id = UUID()
    var title: String
    var createdAt = Date()
    var source: String
    var audio: Data?
    var transcript: String? = nil
    var localOnly: Bool? = nil
}

@MainActor
final class ThoughtStore: ObservableObject {
    static let shared = ThoughtStore()
    @Published private(set) var thoughts: [MaxThought] = []
    @Published private var alerts: [ScheduledThoughtAlert] = []
    @Published private(set) var syncing = false
    @Published var status: String?
    private var local: [MaxThought] = []
    private var remote: [MaxThought] = []
    private var generation = UUID()
    private var scope: String?
    private var accountChanged: NSObjectProtocol?
    private let directory: URL
    private let scheduleSystemAlert: @MainActor (ScheduledThoughtAlert) async throws -> Void
    private let cancelSystemAlert: @MainActor (ScheduledThoughtAlert) throws -> Void

    init(directory: URL = URL.applicationSupportDirectory.appendingPathComponent("MaxThoughts", isDirectory: true),
         scheduleAlert: @escaping @MainActor (ScheduledThoughtAlert) async throws -> Void = { try await ThoughtAlertScheduler.schedule($0) },
         cancelAlert: @escaping @MainActor (ScheduledThoughtAlert) throws -> Void = { try ThoughtAlertScheduler.cancel($0) }) {
        self.directory = directory
        scheduleSystemAlert = scheduleAlert
        cancelSystemAlert = cancelAlert
        accountChanged = NotificationCenter.default.addObserver(
            forName: .CKAccountChanged, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.discardRemote() }
        }
    }

    deinit {
        if let accountChanged { NotificationCenter.default.removeObserver(accountChanged) }
    }

    private var file: URL? {
        guard let scope else { return nil }
        return directory.appendingPathComponent(scope + ".json")
    }

    func removeLocal(scope: String) throws {
        try cancelAlerts(scope: scope)
        if self.scope == scope { open(scope: nil) }
        for ext in ["json", "icloud", "sync", "alerts", "draft"] {
            let url = directory.appendingPathComponent(scope).appendingPathExtension(ext)
            if FileManager.default.fileExists(atPath: url.path) {
                try FileManager.default.removeItem(at: url)
            }
        }
    }

    func open(scope: String?) {
        guard self.scope != scope else { return }
        self.scope = scope
        alerts = scope.flatMap { try? readAlerts(scope: $0) } ?? []
        if scope != nil {
            let abandoned = alerts.filter { !$0.confirmed }
            for alert in abandoned { try? cancelAlert(alert) }
        }
        local = []
        discardRemote()
        if let file, let data = try? Data(contentsOf: file) {
            do { local = try JSONDecoder().decode([MaxThought].self, from: data) }
            catch { status = "Saved thoughts could not be read." }
        }
        publish()
    }

    func save(_ thought: MaxThought, expectedScope: String) throws {
        guard expectedScope == scope, let file else { throw CocoaError(.fileWriteNoPermission) }
        if local.isEmpty && FileManager.default.fileExists(atPath: file.path) {
            local = try JSONDecoder().decode([MaxThought].self, from: Data(contentsOf: file))
        }
        let updated = [thought] + local.filter { $0.id != thought.id }
        try write(updated, to: file)
        local = updated
        publish()
    }

    func localThoughts(expectedScope: String) -> [MaxThought] {
        scope == expectedScope ? local : []
    }

    func recoveryDraft(expectedScope: String) throws -> MaxThought? {
        let url = try recoveryURL(expectedScope: expectedScope)
        do {
            let draft = try JSONDecoder().decode(MaxThought.self, from: Data(contentsOf: url))
            return local.contains { $0.id == draft.id } ? nil : draft
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile { return nil }
    }

    func checkpoint(_ draft: MaxThought, expectedScope: String) throws {
        let url = try recoveryURL(expectedScope: expectedScope)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        #if os(iOS)
        try JSONEncoder().encode(draft).write(to: url, options: [.atomic, .completeFileProtection])
        #else
        try JSONEncoder().encode(draft).write(to: url, options: .atomic)
        #endif
    }

    func clearRecoveryDraft(expectedScope: String) throws {
        let url = try recoveryURL(expectedScope: expectedScope)
        do { try FileManager.default.removeItem(at: url) }
        catch let error as CocoaError where error.code == .fileNoSuchFile || error.code == .fileReadNoSuchFile {}
    }

    private func recoveryURL(expectedScope: String) throws -> URL {
        guard scope == expectedScope, let file else { throw CocoaError(.fileWriteNoPermission) }
        return file.deletingPathExtension().appendingPathExtension("draft")
    }

    func alert(for thoughtID: UUID, kind: ThoughtAlertKind, now: Date = .now) -> ScheduledThoughtAlert? {
        alerts.first { $0.confirmed && $0.thoughtID == thoughtID && $0.kind == kind && $0.date > now }
    }

    var standaloneAlarms: [ScheduledThoughtAlert] {
        alerts.filter { $0.confirmed && $0.kind == .alarm && $0.label != nil && $0.date > .now }
            .sorted { $0.date < $1.date }
    }

    func scheduleAlert(for thoughtID: UUID, kind: ThoughtAlertKind, date: Date, scope: String, label: String? = nil) async throws {
        guard self.scope == scope, !alerts.contains(where: {
            $0.thoughtID == thoughtID && $0.kind == kind && $0.date > .now
        }) else {
            throw CocoaError(.fileWriteNoPermission)
        }
        guard date > .now else { throw ThoughtAlertError.timePassed }
        let alert = ScheduledThoughtAlert(id: UUID(), thoughtID: thoughtID, kind: kind, date: date, label: label)
        // Persist the ID before scheduling so an interrupted request can be cleaned up.
        try writeAlerts(alerts + [alert], scope: scope)
        do {
            try await scheduleSystemAlert(alert)
            guard self.scope == scope, let index = alerts.firstIndex(of: alert) else { throw CancellationError() }
            var confirmed = alerts
            confirmed[index].confirmed = true
            try writeAlerts(confirmed, scope: scope)
        } catch {
            // Keep an unconfirmed record if cleanup fails, so reopening can retry.
            if (try? cancelSystemAlert(alert)) != nil, self.scope == scope {
                try? writeAlerts(alerts.filter { $0 != alert }, scope: scope)
            }
            throw error
        }
    }

    func cancelAlert(_ alert: ScheduledThoughtAlert) throws {
        guard let scope, alerts.contains(alert) else { throw CocoaError(.fileWriteNoPermission) }
        try cancelSystemAlert(alert)
        try writeAlerts(alerts.filter { $0 != alert }, scope: scope)
    }

    func cancelAlerts(scope: String) throws {
        let records = try readAlerts(scope: scope)
        for alert in records { try cancelSystemAlert(alert) }
        if !records.isEmpty { try writeAlerts([], scope: scope) }
    }

    private func readAlerts(scope: String) throws -> [ScheduledThoughtAlert] {
        let url = directory.appendingPathComponent(scope).appendingPathExtension("alerts")
        guard FileManager.default.fileExists(atPath: url.path) else { return [] }
        return try JSONDecoder().decode([ScheduledThoughtAlert].self, from: Data(contentsOf: url))
    }

    private func writeAlerts(_ values: [ScheduledThoughtAlert], scope: String) throws {
        let url = directory.appendingPathComponent(scope).appendingPathExtension("alerts")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try JSONEncoder().encode(values).write(to: url, options: .atomic)
        if self.scope == scope { alerts = values }
    }

    private func write(_ values: [MaxThought], to file: URL) throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(values).write(to: file, options: .atomic)
    }

    private func discardRemote() {
        generation = UUID()
        syncing = false
        status = nil
        remote = []
        publish()
    }

    private func publish() {
        let localIDs = Set(local.map(\.id))
        thoughts = (local + remote.filter { !localIDs.contains($0.id) }).sorted { $0.createdAt > $1.createdAt }
    }

    var syncEnabled: Bool {
        guard let file else { return false }
        return FileManager.default.fileExists(atPath: file.deletingPathExtension().appendingPathExtension("sync").path)
    }

    func enableSync() -> Bool {
        guard let file else { return false }
        let marker = file.deletingPathExtension().appendingPathExtension("sync")
        do {
            try FileManager.default.createDirectory(at: marker.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data().write(to: marker, options: .atomic)
            return true
        } catch {
            status = "Max couldn’t save your sync preference."
            return false
        }
    }

    // Sync is an explicit action because iCloud is a separate account from Max sign-in.
    // Bind each local store to the first iCloud account used for sync.
    func sync() async {
        guard let file, let scope, syncEnabled, !syncing else { return }
        syncing = true
        status = nil
        let attempt = generation
        let container = CKContainer(identifier: "iCloud.com.gindausd.max")
        defer { if generation == attempt { syncing = false } }
        do {
            let owner = try await container.userRecordID().recordName
            guard generation == attempt else { return }
            let ownerFile = file.deletingPathExtension().appendingPathExtension("icloud")
            if FileManager.default.fileExists(atPath: ownerFile.path) {
                guard try String(contentsOf: ownerFile, encoding: .utf8) == owner else {
                    remote = []
                    publish()
                    status = "This device’s thoughts are linked to a different iCloud account."
                    return
                }
            } else {
                try FileManager.default.createDirectory(at: ownerFile.deletingLastPathComponent(), withIntermediateDirectories: true)
                try owner.write(to: ownerFile, atomically: true, encoding: .utf8)
            }
            let database = container.privateCloudDatabase
            if scope != "device" {
                let linkID = CKRecord.ID(recordName: "max-account-link")
                let link = CKRecord(recordType: "MaxThoughtAccount", recordID: linkID)
                let fingerprint = Data(SHA256.hash(data: Data(scope.utf8))).base64EncodedString()
                link["scope"] = fingerprint as CKRecordValue
                let existing: CKRecord
                do { existing = try await database.save(link) }
                catch let error as CKError where error.code == .serverRecordChanged {
                    existing = try await database.record(for: linkID)
                }
                guard generation == attempt else { return }
                guard existing["scope"] as? String == fingerprint else {
                    status = "This iCloud inbox is already linked to another Max account."
                    return
                }
            }
            let snapshot = local.filter { $0.localOnly != true }
            for thought in snapshot {
                guard generation == attempt else { return }
                let record = CKRecord(recordType: "MaxThought", recordID: .init(recordName: thought.id.uuidString))
                record["payload"] = try JSONEncoder().encode(thought) as CKRecordValue
                do { _ = try await database.save(record) }
                catch let error as CKError where error.code == .serverRecordChanged { continue }
            }
            let query = CKQuery(recordType: "MaxThought", predicate: NSPredicate(value: true))
            var page = try await database.records(matching: query)
            var fetched: [MaxThought] = []
            while true {
                for (_, result) in page.matchResults {
                    let record = try result.get()
                    guard let data = record["payload"] as? Data else { continue }
                    fetched.append(try JSONDecoder().decode(MaxThought.self, from: data))
                }
                guard let cursor = page.queryCursor else { break }
                guard generation == attempt else { return }
                page = try await database.records(continuingMatchFrom: cursor)
            }
            guard generation == attempt else { return }
            remote = fetched
            publish()
            if Set(local.map(\.id)) == Set(snapshot.map(\.id)) {
                status = "Synced with iCloud"
            } else {
                syncing = false
                await sync()
            }
        } catch {
            guard generation == attempt else { return }
            status = "Couldn’t sync. Thoughts recorded on this device are still saved."
        }
    }
}

#if os(macOS) || os(watchOS)
extension ThoughtStore {
    /// The companion has no phone session. Only its own local thought titles
    /// can be selected, never the phone's facts, reminders or meeting transcripts.
    @MainActor func brainInputs(owner: UUID) throws -> BrainContext {
        guard scope == "device" else { throw BrainError.access }
        let items = localThoughts(expectedScope: "device").map {
            ConnectedSource(id: "thought:" + $0.id.uuidString, kind: .thought, title: $0.title,
                            text: "", date: $0.createdAt)
        }
        return BrainContext(owner: owner, sources: items, permitted: [.ideas])
    }
}
#endif
