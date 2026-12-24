import Foundation

struct BrainBook: Codable, Equatable {
    let owner: UUID
    var revision = UUID()
    var skills: [BrainSkill] = []
    var tombstones: [UUID: Date] = [:]
    var learnPatterns = false
    var proactive = false
    var defaultRetentionDays: Int?
    var patterns: [String: Int] = [:]
    var dismissed: Set<String> = []
    var channel: UUID?
    var channelAccount: String?
    var dirty = false

    func find(_ name: String, now: Date) -> BrainSkill? {
        let key = MemoryIdentity.normalize(name)
        return skills.first { $0.plan.key == key && $0.isActive(now) && tombstones[$0.id] == nil }
    }

    mutating func approve(_ plan: SkillPlan, replacing: UUID? = nil, version: Int? = nil, now: Date) throws {
        try plan.validate()
        guard !skills.contains(where: { $0.plan.key == plan.key && $0.id != replacing }) else { throw BrainError.conflict }
        if let id = replacing {
            guard let i = skills.firstIndex(where: { $0.id == id }), tombstones[id] == nil,
                  skills[i].version == version, skills[i].isActive(now) else { throw BrainError.conflict }
            var skill = skills[i]
            skill.history = Array((skill.history + [skill.current]).suffix(10))
            skill.current = .init(number: skill.version + 1, plan: plan, approvedAt: now)
            // Approval belongs to one exact version. Corrections never inherit automation.
            skill.schedule = nil
            skills[i] = skill
        } else {
            guard skills.count < 100, version == nil else { throw BrainError.invalid }
            let expiry = defaultRetentionDays.map { now.addingTimeInterval(Double($0) * 86400) }
            skills.append(.init(id: UUID(), current: .init(number: 1, plan: plan, approvedAt: now), expires: expiry))
        }
        dirty = true
    }

    mutating func delete(_ id: UUID, now: Date) {
        skills.removeAll { $0.id == id }
        tombstones[id] = now
        dirty = true
    }

    mutating func consolidate(at now: Date) {
        for item in skills where !item.isActive(now) { delete(item.id, now: now) }
        if !learnPatterns { patterns.removeAll(); dismissed.removeAll() }
        if !proactive {
            for i in skills.indices { skills[i].schedule = nil }
        }
    }

    // Only fixed action categories survive. No raw query, draft, result or coordinates.
    mutating func observe(_ step: BrainStep) {
        guard learnPatterns, !dismissed.contains(step.rawValue) else { return }
        patterns[step.rawValue] = min(100, (patterns[step.rawValue] ?? 0) + 1)
    }
    var suggestion: SkillPlan? {
        guard learnPatterns, proactive else { return nil }
        let steps = BrainStep.allCases.filter { !dismissed.contains($0.rawValue) && patterns[$0.rawValue, default: 0] >= 2 }
        guard !steps.isEmpty, !skills.contains(where: { $0.plan.steps == steps || $0.plan.key == "my routine" }) else { return nil }
        return SkillPlan(name: "My routine", steps: steps, origin: .suggested)
    }

    mutating func authorizeWeekly(id: UUID, version: Int, first: Date, now: Date, zone: TimeZone) throws {
        guard proactive, first > now, let i = skills.firstIndex(where: { $0.id == id }),
              skills[i].version == version, skills[i].isActive(first), !skills[i].plan.steps.contains(.comparison)
        else { throw BrainError.blocked }
        skills[i].schedule = .init(version: version, next: first, authorizedAt: now, timeZone: zone.identifier)
    }

    mutating func cancel(_ id: UUID) {
        if let i = skills.firstIndex(where: { $0.id == id }) { skills[i].schedule = nil }
    }

    mutating func execute(id: UUID, version: Int, context: BrainContext, now: Date, occurrence: Date? = nil) throws -> BrainContext.Report {
        guard owner == context.owner else { throw BrainError.access }
        guard let i = skills.firstIndex(where: { $0.id == id }), tombstones[id] == nil else { throw BrainError.missing }
        guard skills[i].version == version else { throw BrainError.conflict }
        guard skills[i].isActive(now) else { throw BrainError.expired }
        if let slot = occurrence {
            guard proactive, var schedule = skills[i].schedule, schedule.version == version, slot == schedule.next, slot <= now,
                  !skills[i].receipts.contains(where: { $0.occurrence == slot }),
                  let zone = TimeZone(identifier: schedule.timeZone) else { throw BrainError.blocked }
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = zone
            repeat {
                guard let next = calendar.date(byAdding: .weekOfYear, value: 1, to: schedule.next), next > schedule.next
                else { throw BrainError.corrupt }
                schedule.next = next
            } while schedule.next <= now
            skills[i].schedule = schedule
        }
        let result = try context.prepare(skills[i])
        skills[i].receipts = Array((skills[i].receipts + [.init(version: version, at: now, count: result.count,
                                                                occurrence: occurrence, successful: true)]).suffix(30))
        return result
    }
}

/// Every mutation reloads under the same lock, validates identity and commits atomically.
/// Owner IDs come from the authenticated host, never from a message or a model.
final class BrainVault {
    private static let lock = NSLock()
    let root: URL
    let owner: UUID
    let wrap: (Data) throws -> Data
    let unwrap: (Data) throws -> Data
    private var file: URL { root.appendingPathComponent(owner.uuidString + ".brain") }

    init(root: URL, owner: UUID, wrap: @escaping (Data) throws -> Data, unwrap: @escaping (Data) throws -> Data) {
        self.root = root; self.owner = owner; self.wrap = wrap; self.unwrap = unwrap
    }

    func read(at now: Date) throws -> BrainBook {
        try transaction(at: now, expected: nil) { _ in () }.1
    }

    @discardableResult
    func edit<T>(at now: Date, expected: UUID? = nil, _ body: (inout BrainBook) throws -> T) throws -> T {
        try transaction(at: now, expected: expected, body).0
    }

    private func transaction<T>(at now: Date, expected: UUID?, _ body: (inout BrainBook) throws -> T) throws -> (T, BrainBook) {
        Self.lock.lock()
        defer { Self.lock.unlock() }
        let existing = FileManager.default.fileExists(atPath: file.path)
        var book = BrainBook(owner: owner)
        if existing {
            do { book = try JSONDecoder().decode(BrainBook.self, from: unwrap(Data(contentsOf: file))) }
            catch { throw BrainError.corrupt }
        }
        guard book.owner == owner else { throw BrainError.access }
        if let expected, expected != book.revision { throw BrainError.conflict }
        let old = book
        book.consolidate(at: now)
        let value = try body(&book)
        guard book.owner == owner else { throw BrainError.access }
        if !existing || old != book {
            if existing { book.revision = UUID() }
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            let bytes = try wrap(JSONEncoder().encode(book))
            #if os(iOS) || os(watchOS)
            try bytes.write(to: file, options: [.atomic, .completeFileProtection])
            #else
            try bytes.write(to: file, options: .atomic)
            #endif
        }
        return (value, book)
    }

    func erase() throws {
        Self.lock.lock()
        defer { Self.lock.unlock() }
        if FileManager.default.fileExists(atPath: file.path) { try FileManager.default.removeItem(at: file) }
    }
}
