import Foundation

// Compiled alongside the exact production Foundation sources. Synthetic data
// only. This command has no access to app containers, accounts or provider keys.
struct Trial: Codable {
    var owner: UUID
    var project: ConnectedProject
    var other: ConnectedProject
    var ledger: FactLedger
    var graph: ConnectedMemoryState
    var label: String
}

func execute() throws {
    let args = CommandLine.arguments
    guard args.count == 4, let seed = Int(args[3]), (0...9999).contains(seed) else { throw BrainError.invalid }
    let root = URL(fileURLWithPath: args[2], isDirectory: true)
    let metadata = root.appendingPathComponent("fixture.json")
    let now = Date(timeIntervalSince1970: 1800000000)
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    let decoder = JSONDecoder()
    let fixture: Trial
    if args[1] == "teach" {
        let project = ConnectedProject(name: "Cobalt")
        let other = ConnectedProject(name: "Amber")
        let fact = UserMemory(key: "Review day", value: "Thursday", updatedAt: now,
                              recordID: "cobalt-\(seed)", project: project.name)
        let second = UserMemory(key: "Review day", value: "Friday", updatedAt: now,
                                recordID: "amber-\(seed)", project: other.name)
        var graph = ConnectedMemoryState()
        graph.projects = [project, other]
        graph.links = [fact.id: project.id, second.id: other.id]
        fixture = Trial(owner: UUID(), project: project, other: other, ledger: FactLedger(facts: [fact,second]),
                        graph: graph, label: "Source \(seed)")
        try encoder.encode(fixture).write(to: metadata, options: [.atomic])
    } else {
        fixture = try decoder.decode(Trial.self, from: Data(contentsOf: metadata))
    }
    let store = BrainVault(root: root, owner: fixture.owner, wrap: { $0 }, unwrap: { $0 })
    let later = now.addingTimeInterval(604800)
    var result: [String:Bool] = [:]
    switch args[1] {
    case "teach":
        guard case .teach(let plan, false) = BrainCommand.parse("Teach my weekly report: open tasks and completed tasks.") else { throw BrainError.invalid }
        try store.edit(at: now) { try $0.approve(plan, now: now) }
    case "recall":
        guard case .perform(let name) = BrainCommand.parse("Max, prepare my weekly report.") else { throw BrainError.invalid }
        let skill = try store.read(at: later).find(name, now: later)
        let sources = fixture.ledger.facts.map {
            ConnectedSource(id: $0.id, kind: .fact, title: $0.key, text: $0.value, date: $0.updatedAt, legacyProject: $0.project)
        }
        let matches = ConnectedMemoryEngine.search("Review day", sources: sources, state: fixture.graph,
                                                   project: fixture.project.id, now: later)
        result["recall"] = matches.first?.source.text == "Thursday"
        result["continuity"] = matches.count == 1 && matches.first?.source.id == "cobalt-\(seed)"
        result["learning"] = skill?.plan.steps == [.open,.completed] && skill?.version == 1
        guard let skill, case .teach(let correction, true) = BrainCommand.parse("Correct my weekly report: completed tasks then priorities.")
        else { throw BrainError.invalid }
        try store.edit(at: later) { try $0.approve(correction, replacing: skill.id, version: 1, now: later) }
    case "verify":
        guard let item = try store.read(at: later).find("weekly report", now: later) else { throw BrainError.missing }
        result["correction"] = item.version == 2 && item.plan.steps == [.completed,.priorities]
        let context = BrainContext(owner: fixture.owner, open: ["Do not include"], done: [fixture.label], priorities: ["Review budget"])
        let report = try store.edit(at: later) { try $0.execute(id: item.id, version: item.version, context: context, now: later) }
        result["execution"] = report.sections.map(\.lines) == [[fixture.label],["Review budget"]] && !report.text.contains("Do not include")
    case "time":
        let sources = (0..<500).map { i in
            ConnectedSource(id: "note-\(i)", kind: .note, title: "Note \(i)", text: "Topic \(i)", date: later)
        }
        let context = BrainContext(owner: fixture.owner, sources: sources, open: ["Email"], done: ["Proposal"], priorities: ["Review budget"])
        let clock = ContinuousClock()
        var timings = [Double]()
        for _ in 0..<105 {
            let start = clock.now
            let report = try store.edit(at: later) { book in
                guard let item = book.find("weekly report", now: later) else { throw BrainError.missing }
                return try book.execute(id: item.id, version: item.version, context: context, now: later)
            }
            guard report.count == 2 else { throw BrainError.corrupt }
            let parts = start.duration(to: clock.now).components
            timings.append(Double(parts.seconds) * 1000 + Double(parts.attoseconds) / 1e15)
        }
        let sorted = timings.dropFirst(5).sorted()
        print(String(decoding: try encoder.encode(["median_ms": (sorted[49]+sorted[50])/2, "p95_ms": sorted[94]]), as: UTF8.self))
        return
    default: throw BrainError.invalid
    }
    print(String(decoding: try encoder.encode(result), as: UTF8.self))
}
try execute()
