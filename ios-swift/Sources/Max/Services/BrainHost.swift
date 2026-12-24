import Foundation
import CryptoKit
import Security
import UserNotifications

private enum BrainProtection {
    static let root = URL.applicationSupportDirectory.appendingPathComponent("MaxBrain", isDirectory: true)
    static func query(_ owner: UUID) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "com.gindausd.max.brain.v1",
         kSecAttrAccount as String: owner.uuidString]
    }
    static func key(_ owner: UUID, create: Bool) throws -> SymmetricKey {
        var search = query(owner)
        search[kSecReturnData as String] = true
        var result: CFTypeRef?
        let status = SecItemCopyMatching(search as CFDictionary, &result)
        if status == errSecSuccess, let data = result as? Data, data.count == 32 { return SymmetricKey(data: data) }
        guard create, status == errSecItemNotFound else { throw BrainError.access }
        var entry = query(owner)
        let key = SymmetricKey(size: .bits256)
        entry[kSecValueData as String] = key.withUnsafeBytes { Data($0) }
        entry[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        guard SecItemAdd(entry as CFDictionary, nil) == errSecSuccess else { throw BrainError.access }
        return key
    }
    static func vault(_ owner: UUID) -> BrainVault {
        BrainVault(root: root, owner: owner, wrap: { data in
            let box = try AES.GCM.seal(data, using: key(owner, create: true), authenticating: Data(owner.uuidString.utf8))
            guard let result = box.combined else { throw BrainError.corrupt }
            return result
        }, unwrap: { data in
            try AES.GCM.open(AES.GCM.SealedBox(combined: data), using: key(owner, create: false),
                             authenticating: Data(owner.uuidString.utf8))
        })
    }
}

struct BrainVisit: Identifiable {
    let id = UUID()
    let scope: String
    var command: BrainCommand?
    var skillID: UUID?
    var version: Int?
    var expires = Date().addingTimeInterval(180)
}

@MainActor
enum BrainHost {
    static var pending: BrainVisit?

    static func vault(_ scope: String, management: Bool = false) throws -> BrainVault {
        let auth = AuthService.shared
        guard !auth.isRestoringSession, !auth.isUpgradingDemo, !auth.isDemoExpired,
              auth.currentUser?.id == scope, let owner = UUID(uuidString: scope),
              auth.currentUser?.allowsAccess(hasSubscription: StoreKitService.shared.isSubscribed, at: Date()) == true,
              StorageService.shared.accountScope == scope,
              management || StorageService.shared.usesSavedMemory else { throw BrainError.access }
        return BrainProtection.vault(owner)
    }

    static func resolve(_ text: String, scope: String) -> BrainCommand? {
        guard let command = BrainCommand.parse(text) else { return nil }
        if case .perform(let key) = command {
            let book = try? vault(scope, management: true).read(at: Date())
            if book?.find(key, now: Date()) == nil {
                let words = MemoryIdentity.normalize(text)
                if words.contains("run skill") || words.contains("run my skill") || key.hasSuffix("report") || key.hasSuffix("routine") { return .clarify }
                return nil
            }
        }
        return command
    }

    static func context(_ scope: String, prices: BrainContext.PricePair? = nil) throws -> BrainContext {
        let owner = try vault(scope).owner
        let store = StorageService.shared
        guard let connected = store.connectedMemoryState(scope: scope) else { throw BrainError.corrupt }
        let day = try IslandDay.load(scope: scope)
        return BrainContext(owner: owner, sources: ConnectedMemoryIndex.records(scope: scope),
                            state: connected, open: day.outstanding, done: day.done,
                            priorities: store.loadPriorities().map(\.title), prices: prices)
    }

    static func run(_ skill: BrainSkill, scope: String, prices: BrainContext.PricePair? = nil,
                    slot: Date? = nil) throws -> BrainContext.Report {
        let store = try vault(scope)
        let inputs = try context(scope, prices: prices)
        let now = Date()
        return try store.edit(at: now) { book in
            try book.execute(id: skill.id, version: skill.version, context: inputs, now: now, occurrence: slot)
        }
    }

    static func observe(_ step: BrainStep, scope: String) {
        guard let store = try? vault(scope) else { return }
        try? store.edit(at: Date()) { $0.observe(step) }
    }

    static func offer(_ command: BrainCommand, scope: String) throws -> String {
        let store = try vault(scope)
        var visit = BrainVisit(scope: scope, command: command)
        var line = "Review in Max"
        var reply = "Open Max Brain to review this request."
        if case .perform(let name) = command {
            guard let item = try store.read(at: Date()).find(name, now: Date()) else { throw BrainError.missing }
            if !item.plan.steps.contains(.comparison) {
                let report = try run(item, scope: scope)
                visit.skillID = item.id
                visit.version = item.version
                visit.command = nil
                line = "\(report.sections.count) sections ready"
                reply = "I prepared \(report.sections.count) sections. Tap Review to read them in Max."
            }
        } else if case .teach = command {
            line = "Review skill"
            reply = "Tap Review to check and save the steps. Nothing is scheduled."
        }
        pending = visit
        var card = ToolCard(kind: .brain, line1: "Max Brain", line2: line, iconName: "list.bullet.clipboard")
        card.brainID = visit.id
        LiveActivityService.shared.showToolCard(card)
        return reply
    }

    static func take(_ id: UUID, scope: String) -> BrainVisit? {
        guard let visit = pending, visit.id == id, visit.scope == scope, visit.expires > Date(),
              (try? vault(scope)) != nil else { return nil }
        pending = nil
        return visit
    }

    static func notifyID(_ id: UUID) -> String { "max.brain." + id.uuidString }
    static func clearNotification(_ id: UUID) {
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: [notifyID(id)])
        center.removeDeliveredNotifications(withIdentifiers: [notifyID(id)])
    }

    /// Persist the slot before a notification. Wakeups are best effort. Never
    /// replay every skipped week or send a report outside the current device.
    static func refresh(scope: String) async {
        guard let store = try? vault(scope), let book = try? store.read(at: Date()) else { return }
        if book.dirty, let code = book.channel {
            if let account = book.channelAccount {
                BrainDeviceSync.queueRevoke(code, account: account)
                try? store.edit(at: Date()) {
                    if $0.channel == code { $0.channel = nil; $0.channelAccount = nil; $0.dirty = false }
                }
            }
        }
        guard book.proactive else { return }
        for item in book.skills {
            guard let slot = item.schedule?.next, slot <= Date(), !Task.isCancelled else { continue }
            do {
                _ = try run(item, scope: scope, slot: slot)
                let content = UNMutableNotificationContent()
                content.title = "Max Brain"
                content.body = "A scheduled report was checked. Open Max Brain to review current results."
                try await UNUserNotificationCenter.current().add(.init(identifier: notifyID(item.id), content: content, trigger: nil))
            } catch {
                // Permissions, availability or verification failed. An uncommitted slot remains due.
                continue
            }
        }
    }

    static func export(scope: String) throws -> String {
        let store = StorageService.shared
        var book = try vault(scope, management: true).read(at: Date())
        book.channel = nil
        book.channelAccount = nil
        struct Export: Encodable {
            let skills: BrainBook
            let facts: [UserMemory]
            let cards: [MemoryCard]
            let events: [LifeEvent]
            let graph: ConnectedMemoryState
            let commitments: [Commitment]
        }
        guard let state = store.connectedMemoryState(scope: scope) else { throw BrainError.corrupt }
        let archive = try Export(skills: book, facts: store.recallFacts(), cards: store.loadMemoryCards(),
                                 events: store.loadLifeEvents(), graph: state,
                                 commitments: CommitmentStore.shared.entries(scope: scope))
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return String(decoding: try encoder.encode(archive), as: UTF8.self)
    }

    static func clearSession(scope: String) {
        pending = nil
        guard let owner = UUID(uuidString: scope) else { return }
        let store = BrainProtection.vault(owner)
        if let book = try? store.read(at: Date()) {
            for skill in book.skills { clearNotification(skill.id) }
            if let code = book.channel, let account = book.channelAccount {
                BrainDeviceSync.queueRevoke(code, account: account)
                try? store.edit(at: Date()) { $0.channel = nil; $0.channelAccount = nil }
            }
        }
    }

    static func erase(scope: String) {
        clearSession(scope: scope)
        guard let owner = UUID(uuidString: scope) else { return }
        try? BrainProtection.vault(owner).erase()
        SecItemDelete(BrainProtection.query(owner) as CFDictionary)
    }
}
