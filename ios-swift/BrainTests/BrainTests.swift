import Foundation
import XCTest
@testable import MaxBrain

final class BrainTests: XCTestCase {
    let owner = UUID()
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    override func tearDown() { try? FileManager.default.removeItem(at: root) }
    // File IO and production serialization, with identity adapters for synthetic Linux fixtures.
    func reopen(_ other: UUID? = nil) -> BrainVault {
        BrainVault(root: root, owner: other ?? owner, wrap: { $0 }, unwrap: { $0 })
    }
    func teach(_ steps: [BrainStep] = [.open,.completed]) throws -> BrainSkill {
        try reopen().edit(at: now) { try $0.approve(SkillPlan(name: "Weekly report", steps: steps), now: now) }
        return try XCTUnwrap(reopen().read(at: now).skills.first)
    }

    func testAOnceReloadAndPrepare() throws {
        guard case .teach(let plan, false) = BrainCommand.parse("Max, teach my weekly report: open tasks and completed tasks.") else { return XCTFail() }
        XCTAssertEqual(BrainCommand.parse("Teach Max how to prepare my weekly report with open tasks and completed tasks."), .teach(plan, replacing: false))
        try reopen().edit(at: now) { try $0.approve(plan, now: now) }
        guard case .perform(let key) = BrainCommand.parse("Max, prepare my weekly report.") else { return XCTFail() }
        let later = now.addingTimeInterval(7 * 86400)
        let report = try reopen().edit(at: later) { book in
            let item = try XCTUnwrap(book.find(key, now: later))
            return try book.execute(id: item.id, version: 1, context: BrainContext(owner: owner, open: ["Email"], done: ["Budget"]), now: later)
        }
        XCTAssertEqual(report.sections.map(\.lines), [["Email"],["Budget"]])
        XCTAssertEqual(try reopen().read(at: later).skills.first?.receipts.count, 1)
    }

    func testBCorrectionAndStaleVersion() throws {
        let skill = try teach()
        guard case .teach(let correction, true) = BrainCommand.parse("Correct my weekly report: completed tasks, then priorities.") else { return XCTFail() }
        try reopen().edit(at: now) {
            $0.proactive = true
            try $0.authorizeWeekly(id: skill.id, version: 1, first: now.addingTimeInterval(30), now: now, zone: .current)
            try $0.approve(correction, replacing: skill.id, version: 1, now: now)
        }
        var book = try reopen().read(at: now)
        let fixed = try XCTUnwrap(book.find("weekly report", now: now))
        XCTAssertEqual(fixed.history.first?.number, 1)
        XCTAssertNil(fixed.schedule)
        XCTAssertEqual(fixed.plan.steps, [.completed,.priorities])
        XCTAssertThrowsError(try book.execute(id: skill.id, version: 1, context: .init(owner: owner), now: now))
        XCTAssertEqual(try book.execute(id: skill.id, version: 2, context: .init(owner: owner, priorities: ["Check"]), now: now).sections.last?.lines, ["Check"])
    }

    func testCLongTermRecallUsingExistingLedgerAndProject() throws {
        let project = ConnectedProject(name: "Max")
        let memory = UserMemory(key: "work schedule", value: "morning hours", updatedAt: now, recordID: "f1")
        let archive = root.appendingPathComponent("ledger")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try JSONEncoder().encode(FactLedger(facts: [memory])).write(to: archive)
        let recovered = try JSONDecoder().decode(FactLedger.self, from: Data(contentsOf: archive)).facts[0]
        let source = ConnectedSource(id: recovered.id, kind: .fact, title: recovered.key, text: recovered.value, date: recovered.updatedAt)
        var state = ConnectedMemoryState()
        state.projects = [project]; state.links[source.id] = project.id
        let matches = ConnectedMemoryEngine.search("morning", sources: [source], state: state, project: project.id, now: now.addingTimeInterval(86400 * 730))
        XCTAssertEqual(matches.first?.source.text, "morning hours")
        XCTAssertEqual(MemoryIdentity.key("Working hours"), memory.key)
        state.removeProject(project.id)
        XCTAssertTrue(ConnectedMemoryEngine.search("morning", sources: [source], state: state, project: project.id).isEmpty)
    }

    func testProjectNamesRespectWordBoundariesAndDistinctMentions() {
        let projects = ["Max", "Max AI", "Max AI Mobile", "Café", "Cafe"]
        XCTAssertEqual(MemoryIdentity.matchingProjects(projects, in: "Hey Max, resume Max AI."), ["Max AI"])
        XCTAssertEqual(MemoryIdentity.matchingProjects(projects, in: "Max AI Mobile and Max"), ["Max", "Max AI Mobile"])
        XCTAssertEqual(MemoryIdentity.matchingProjects(projects, in: "What is the database for CAFE?"), ["Café"])
        XCTAssertEqual(MemoryIdentity.matchingProjects(projects, in: "Max", exact: true), ["Max"])
        XCTAssertTrue(MemoryIdentity.matchingProjects(projects, in: "Max, recall my job.").isEmpty)
        XCTAssertTrue(MemoryIdentity.matchingProjects(projects, in: "Maximum speed").isEmpty)
        XCTAssertTrue(MemoryIdentity.matchingProjects(projects, in: "resume Max", exact: true).isEmpty)
    }

    func testShortFactCueRequiresTheWholeKey() {
        XCTAssertEqual(MemoryIdentity.cue("Hey Max, recall my working hours."), "work schedule")
        XCTAssertEqual(MemoryIdentity.cue("Café?"), "cafe")
        XCTAssertNil(MemoryIdentity.cue("Hey Max!"))
        XCTAssertNil(MemoryIdentity.cue("..."))
        XCTAssertNotEqual(MemoryIdentity.cue("Change my working hours tomorrow"), "work schedule")
    }

    func testDCurrentInputsAndSafeStop() throws {
        let skill = try teach()
        var context = BrainContext(owner: owner, open: ["First"])
        XCTAssertTrue(try context.prepare(skill).text.contains("First"))
        context.open = ["Second"]
        XCTAssertFalse(try context.prepare(skill).text.contains("First"))
        context.permitted.remove(.open)
        XCTAssertThrowsError(try context.prepare(skill))
        XCTAssertEqual(BrainCommand.parse("Teach my report: open tasks and send my email"), .clarify)
        XCTAssertEqual(BrainCommand.parse("Teach my report: transfer money"), .clarify)
        XCTAssertEqual(BrainCommand.parse("Teach my report: notes and notes"), .clarify)
    }

    func testETwoClientsExchangeAndConflictingProposal() throws {
        _ = try teach()
        let code = UUID()
        var book = try reopen().read(at: now)
        book.channel = code
        let ownerPacket = try SkillExchange(book: book, now: now)
        var peer = try JSONDecoder().decode(SkillExchange.self, from: JSONEncoder().encode(ownerPacket))
        XCTAssertEqual(try peer.read(code: code, owner: owner, now: now).first?.plan.steps, [.open,.completed])
        let entry = try XCTUnwrap(peer.catalog.first)
        let local = BrainContext(owner: owner, open: ["New local task"])
        XCTAssertTrue(try peer.preview(entry, code: code, context: local, now: now).text.contains("New local task"))
        XCTAssertThrowsError(try peer.preview(entry, code: code, context: .init(owner: UUID()), now: now))
        XCTAssertThrowsError(try peer.preview(entry, code: code, context: local, now: now.addingTimeInterval(910)))
        let plan = SkillPlan(name: "Agenda", steps: [.meetings,.ideas])
        try peer.propose(plan, code: code, expected: ownerPacket.revision, at: now)
        XCTAssertThrowsError(try peer.propose(plan, code: code, expected: ownerPacket.revision, at: now))
        let proposal = try peer.proposed(for: book, now: now)
        XCTAssertNil(book.find("Agenda", now: now))
        try book.approve(proposal, now: now)
        XCTAssertNil(book.find("Agenda", now: now)?.schedule)
        book.channel = nil
        XCTAssertThrowsError(try peer.proposed(for: book, now: now))
    }

    func testFWeeklyRunAuthorizationDedupCancellationAndRestart() throws {
        let item = try teach()
        let first = now.addingTimeInterval(10)
        let vault = reopen()
        XCTAssertThrowsError(try vault.edit(at: now) {
            try $0.authorizeWeekly(id: item.id, version: 1, first: first, now: now, zone: .current)
        })
        try vault.edit(at: now) {
            $0.proactive = true
            try $0.authorizeWeekly(id: item.id, version: 1, first: first, now: now, zone: .current)
        }
        var notifications = [UUID]()
        func wake(_ due: Date) throws {
            let result = try reopen().edit(at: due) {
                try $0.execute(id: item.id, version: 1, context: BrainContext(owner: owner, done: ["Report"]), now: due, occurrence: due)
            }
            notifications.append(result.skill)
        }
        try wake(first)
        XCTAssertThrowsError(try wake(first))
        let second = try XCTUnwrap(reopen().read(at: first).skills.first?.schedule?.next)
        XCTAssertGreaterThan(second, first)
        try wake(second)
        try reopen().edit(at: second) { $0.cancel(item.id) }
        XCTAssertThrowsError(try wake(second.addingTimeInterval(604800)))
        XCTAssertEqual(notifications, [item.id,item.id])
        XCTAssertEqual(try reopen().read(at: second).skills.first?.receipts.count, 2)
    }

    func testGDeletionAndDerivedContent() throws {
        let skill = try teach([.notes])
        let source = ConnectedSource(id: "n1", kind: .note, title: "Private note", text: "", date: now)
        var context = BrainContext(owner: owner, sources: [source])
        XCTAssertTrue(try context.prepare(skill).text.contains(source.title))
        context.sources = []
        XCTAssertFalse(try context.prepare(skill).text.contains(source.title))
        let snapshot = try reopen().read(at: now)
        try reopen().edit(at: now) { $0.delete(skill.id, now: now) }
        XCTAssertThrowsError(try reopen().edit(at: now, expected: snapshot.revision) { $0 = snapshot })
        var current = try reopen().read(at: now)
        XCTAssertNil(current.find("Weekly report", now: now))
        XCTAssertThrowsError(try current.execute(id: skill.id, version: 1, context: context, now: now))
        XCTAssertFalse(String(decoding: try JSONEncoder().encode(current), as: UTF8.self).contains("Weekly report"))
    }

    func testHSyntheticPricesSameBasisOnly() throws {
        let item = try teach([.comparison])
        var ctx = BrainContext(owner: owner)
        XCTAssertThrowsError(try ctx.prepare(item))
        ctx.prices = .init(currency: "USD", currentMonthlyMinor: 2499, alternativeMonthlyMinor: 1499, sameTerms: true)
        XCTAssertTrue(try ctx.prepare(item).text.contains("USD 10.00"))
        ctx.prices = .init(currency: "USD", currentMonthlyMinor: 2499, alternativeMonthlyMinor: 1499, sameTerms: false)
        XCTAssertThrowsError(try ctx.prepare(item))
    }

    func testIAccountScopeForeignDeviceAndCorruptStore() throws {
        let item = try teach()
        let foreign = UUID()
        XCTAssertTrue(try reopen(foreign).read(at: now).skills.isEmpty)
        var book = try reopen().read(at: now)
        XCTAssertThrowsError(try book.execute(id: item.id, version: 1, context: BrainContext(owner: foreign), now: now))
        let code = UUID()
        book.channel = code
        let packet = try SkillExchange(book: book, now: now)
        XCTAssertThrowsError(try packet.read(code: UUID(), now: now))
        XCTAssertThrowsError(try packet.read(code: code, owner: foreign, now: now))
        XCTAssertThrowsError(try packet.read(code: code, now: now.addingTimeInterval(901)))
        let file = root.appendingPathComponent(foreign.uuidString + ".brain")
        try JSONEncoder().encode(book).write(to: file)
        XCTAssertThrowsError(try reopen(foreign).read(at: now))
        try Data([1,2]).write(to: file)
        XCTAssertThrowsError(try reopen(foreign).read(at: now))
        XCTAssertEqual(try Data(contentsOf: file), Data([1,2]))
    }

    func testLearningIsOptInAndDoesNotAuthorize() {
        var book = BrainBook(owner: owner)
        book.observe(.open)
        XCTAssertTrue(book.patterns.isEmpty)
        book.learnPatterns = true; book.proactive = true
        book.observe(.open)
        XCTAssertNil(book.suggestion)
        book.observe(.open)
        XCTAssertEqual(book.suggestion?.steps, [.open])
        XCTAssertTrue(book.skills.isEmpty)
        book.learnPatterns = false
        book.consolidate(at: now)
        XCTAssertTrue(book.patterns.isEmpty)
    }

    func testTeachingPauseNoUnrelatedOrSensitiveObservation() throws {
        var demo = BrainDemonstration()
        demo.observe(.ideas, authorized: true, sensitive: false)
        demo.start()
        demo.observe(.open, authorized: false, sensitive: false)
        demo.observe(.completed, authorized: true, sensitive: true)
        demo.observe(.notes, authorized: true, sensitive: false)
        demo.pause()
        demo.observe(.priorities, authorized: true, sensitive: false)
        demo.resume()
        demo.observe(.meetings, authorized: true, sensitive: false)
        XCTAssertEqual(try demo.finish(name: "Meeting report").steps, [.notes,.meetings])
        XCTAssertTrue(demo.steps.isEmpty)
    }

    func testGraphDeduplicatesAndFlagsContradictions() throws {
        let item = try teach([.decisions])
        let source = ConnectedSource(id: "a", kind: .fact, title: "Work hours", text: "am", date: now)
        let conflict = ConnectedSource(id: "b", kind: .fact, title: "Working hours", text: "pm", date: now)
        var ctx = BrainContext(owner: owner, sources: [source, source, conflict])
        XCTAssertEqual(ctx.consolidate(skills: [item]).records.count, 2)
        XCTAssertThrowsError(try ctx.prepare(item))
        ctx.sources.removeLast()
        XCTAssertEqual(try ctx.prepare(item).count, 1)
    }

    func testExpiryAndNoSkippedWeekReplay() throws {
        try reopen().edit(at: now) { $0.defaultRetentionDays = 30 }
        let item = try teach()
        let later = now.addingTimeInterval(31 * 86400)
        XCTAssertTrue(try reopen().read(at: later).skills.isEmpty)
        XCTAssertNotNil(try reopen().read(at: later).tombstones[item.id])
        XCTAssertTrue(try reopen().read(at: now).skills.isEmpty)
    }

    func testSpeechFallbackWaitsWhenTranscriptionStalls() {
        var gate = IslandQuestionEndpoint()
        XCTAssertFalse(gate.finished(text: "Email", elapsed: .zero, inputLevel: 0.8))
        XCTAssertFalse(gate.finished(text: "Email", elapsed: .seconds(2), inputLevel: 0.75))
        XCTAssertFalse(gate.finished(text: "Email", elapsed: .milliseconds(2700), inputLevel: 0.03))
        XCTAssertTrue(gate.finished(text: "Email", elapsed: .milliseconds(3300), inputLevel: 0.03))
        XCTAssertTrue(SpeechQuietWindow.ready(stable: .milliseconds(1300), sinceSound: .milliseconds(1300), level: 0.02))
        XCTAssertTrue(SpeechQuietWindow.ready(stable: .seconds(2), sinceSound: nil, level: nil))
    }

    func testSyncDivergenceDeletedRemoteAndEmptyFirstPull() {
        let first = Data([1]), second = Data([2]), third = Data([3])
        XCTAssertEqual(BrainSyncDecision.decide(local: second, remote: third, base: first, empty: false), .conflict)
        XCTAssertEqual(BrainSyncDecision.decide(local: second, remote: nil, base: first, empty: false), .conflict)
        XCTAssertEqual(BrainSyncDecision.decide(local: second, remote: first, base: nil, empty: false), .conflict)
        XCTAssertEqual(BrainSyncDecision.decide(local: second, remote: first, base: nil, empty: true), .receive)
        XCTAssertEqual(BrainSyncDecision.decide(local: first, remote: second, base: first, empty: false), .receive)
        XCTAssertEqual(BrainSyncDecision.decide(local: second, remote: first, base: first, empty: false), .upload)
    }

    func testRevocationSurvivesRestartAndAccountChange() throws {
        let suite = "MaxBrainTests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let first = String(repeating: "a", count: 64)
        let second = String(repeating: "b", count: 64)
        let skill = BrainRemoval(account: first, record: "max-skill-" + second)
        let pad = BrainRemoval(account: second, record: "max-pad-v2-" + first)
        let journal = BrainRemovalJournal(defaults: defaults)
        journal.enqueue(skill)
        journal.enqueue(skill)
        journal.enqueue(pad)
        journal.enqueue(.init(account: first, record: "max-skill-" + UUID().uuidString))
        journal.enqueue(.init(account: first, record: "document-" + first))
        let later = BrainRemovalJournal(defaults: try XCTUnwrap(UserDefaults(suiteName: suite)))
        XCTAssertEqual(later.pending, [skill, pad])
        XCTAssertEqual(later.entries(account: second), [pad])
        later.confirm(skill, account: second)
        XCTAssertTrue(later.pending.contains(skill))
        let whileProcessing = BrainRemoval(account: first, record: "max-skill-" + first)
        journal.enqueue(whileProcessing)
        later.confirm(skill, account: first)
        XCTAssertEqual(journal.pending, [pad, whileProcessing])
        journal.confirm(whileProcessing, account: first)
        journal.confirm(pad, account: second)
        XCTAssertTrue(journal.pending.isEmpty)
    }
}

extension BrainTests {
    func testAndroidCompatibilityVectors() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let path = root.appendingPathComponent("android-kotlin/app/src/test/resources/skill-templates.tsv")
        let vectors = try String(contentsOf: path, encoding: .utf8).split(separator: "\n")
        let formats: [String: SkillPlan.Format] = ["REPORT": .report, "CHECKLIST": .checklist, "EMAIL_DRAFT": .emailDraft]
        let sections: [String: BrainStep] = [
            "OPEN": .open, "COMPLETED": .completed, "PRIORITIES": .priorities, "NOTES": .notes,
            "FACTS": .decisions, "IDEAS": .ideas, "COMPARISON": .comparison
        ]
        XCTAssertEqual(vectors.count, 42)
        for line in vectors {
            let fields = line.split(separator: "\t").map(String.init)
            guard fields.count == 3 else { return XCTFail("Invalid vector") }
            let steps = try fields[2].split(separator: ",").map { try XCTUnwrap(sections[String($0)]) }
            let plan = SkillPlan(name: "", steps: steps, format: try XCTUnwrap(formats[fields[1]]))
            XCTAssertEqual(try SkillTemplate.decode(fields[0]), plan)
            XCTAssertEqual(try SkillTemplate.encode(plan), fields[0])
        }
    }

    func testSkillOutlineRequiresNewApprovalAndLocalInputs() throws {
        let source = try teach()
        let code = try SkillTemplate.encode(source.plan)
        XCTAssertEqual(code, "MAX1-R-OC")
        XCTAssertEqual(BrainCommand.parse("Max, " + code), .clarify)
        var proposal = try SkillTemplate.decode(" \n" + code + "\t")
        let receiver = UUID()
        var fresh = BrainBook(owner: receiver)
        XCTAssertThrowsError(try fresh.approve(proposal, now: now))
        XCTAssertTrue(fresh.skills.isEmpty)
        proposal.name = "Local review"
        try fresh.approve(proposal, now: now)
        XCTAssertThrowsError(try fresh.approve(proposal, now: now))
        let local = try XCTUnwrap(fresh.skills.first)
        XCTAssertNotEqual(local.id, source.id)
        XCTAssertNil(local.schedule)
        XCTAssertTrue(local.history.isEmpty && local.receipts.isEmpty)
        let text = try fresh.execute(id: local.id, version: 1,
            context: BrainContext(owner: receiver, open: ["Receiver task"]), now: now).text
        XCTAssertTrue(text.contains("Receiver task"))
        XCTAssertFalse(text.contains(source.plan.name))
    }

    func testSkillOutlineNeverBroadensFiltersOrAcceptsActions() {
        for plan in [
            SkillPlan(name: "Filtered", steps: [.notes], project: UUID()),
            SkillPlan(name: "Cards", steps: [.preferences]),
            SkillPlan(name: "Meetings", steps: [.open, .meetings]),
            SkillPlan(name: "Repeat", steps: [.ideas, .ideas])
        ] { XCTAssertThrowsError(try SkillTemplate.encode(plan)) }
        for code in ["MAX1-R-OX", "MAX1-R-OO", "MAX1-R-", "MAX1-X-C", "max1-r-o", "MAX1-R-Ｏ",
                     "MAX2-R-O", "MAX1-R-OP\nSEND", "MAX1-R-OC\u{200b}", "MAX1-C-FIFO", "MAX1-R-OP:send"] {
            XCTAssertThrowsError(try SkillTemplate.decode(code))
        }
    }
}
