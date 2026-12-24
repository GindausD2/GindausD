import Foundation

/// Rebuilt from the live index each time. Never persist derived titles, snippets or report bodies.
struct BrainContext {
    let owner: UUID
    var sources: [ConnectedSource] = []
    var state = ConnectedMemoryState()
    var open: [String] = []
    var done: [String] = []
    var priorities: [String] = []
    var prices: PricePair?
    var permitted = Set(BrainStep.allCases)
    var current = true

    struct PricePair {
        let currency: String
        let currentMonthlyMinor: Int
        let alternativeMonthlyMinor: Int
        let sameTerms: Bool
        var opportunity: Int? {
            guard sameTerms, ["USD","EUR","GBP","NGN","CAD"].contains(currency),
                  (0...1_000_000_000).contains(currentMonthlyMinor),
                  (0...1_000_000_000).contains(alternativeMonthlyMinor) else { return nil }
            return max(0, currentMonthlyMinor - alternativeMonthlyMinor)
        }
    }
    struct Edge: Hashable {
        let from: String
        let relation: String
        let to: String
    }
    struct Summary {
        var records: [ConnectedSource] = []
        var edges = Set<Edge>()
        var conflicts = Set<String>()
        var themes: [ConnectedMemoryEngine.Theme] = []
    }

    func consolidate(skills: [BrainSkill]) -> Summary {
        var result = Summary()
        var seen = Set<String>()
        var values = [String: String]()
        let projects = Set(state.projects.filter { !$0.archived }.map(\.id))
        let ordered = sources.sorted {
            ($0.modifiedAt ?? $0.date) > ($1.modifiedAt ?? $1.date)
        }
        for item in ordered where seen.insert(item.id).inserted {
            let project = state.links[item.id]
            if let id = project {
                guard projects.contains(id) else { continue }
                result.edges.insert(.init(from: item.id, relation: "in", to: "project:" + id.uuidString))
            }
            if let person = item.person, !person.isEmpty {
                result.edges.insert(.init(from: item.id, relation: "with", to: "person:" + MemoryIdentity.normalize(person)))
            }
            if item.kind == .fact {
                let group = project?.uuidString ?? MemoryIdentity.normalize(item.legacyProject ?? "")
                let key = group + "|" + MemoryIdentity.key(item.title)
                if let old = values[key], old != item.text { result.conflicts.insert(key) }
                values[key] = item.text
            }
            result.records.append(item)
        }
        for skill in skills {
            let id = "skill:" + skill.id.uuidString
            if let project = skill.plan.project, projects.contains(project) {
                result.edges.insert(.init(from: id, relation: "for", to: "project:" + project.uuidString))
            }
            for step in skill.plan.steps {
                result.edges.insert(.init(from: id, relation: "reads", to: step.rawValue))
            }
        }
        result.themes = ConnectedMemoryEngine.recurringThemes(result.records)
        return result
    }

    struct Section: Equatable {
        let step: BrainStep
        let lines: [String]
        let evidence: [String]
    }
    struct Report: Equatable {
        let skill: UUID
        let version: Int
        let sections: [Section]
        let text: String
        var count: Int { sections.reduce(0) { $0 + $1.lines.count } }
    }

    func prepare(_ skill: BrainSkill) throws -> Report {
        let plan = skill.plan
        try plan.validate()
        guard current, Set(plan.steps).isSubset(of: permitted) else { throw BrainError.blocked }
        if let project = plan.project, !state.projects.contains(where: { $0.id == project && !$0.archived }) {
            throw BrainError.clarify
        }
        let chosen = state.sources(sources, project: plan.project)
        var selected = self
        selected.sources = chosen
        let graph = selected.consolidate(skills: [skill])
        func from(_ kind: ConnectedSource.Kind, _ step: BrainStep) -> Section {
            let items = graph.records.filter { $0.kind == kind }
            return Section(step: step, lines: items.map { item in
                let detail = kind == .fact || kind == .preference ? " — " + item.text : ""
                return String((item.title + detail).prefix(350))
            }, evidence: items.map(\.id))
        }
        var parts = [Section]()
        for step in plan.steps {
            switch step {
            case .open: parts.append(.init(step: step, lines: open, evidence: ["current-open"]))
            case .completed: parts.append(.init(step: step, lines: done, evidence: ["current-completed"]))
            case .priorities: parts.append(.init(step: step, lines: priorities, evidence: ["priorities-today"]))
            case .decisions:
                guard graph.conflicts.isEmpty else { throw BrainError.clarify }
                parts.append(from(.fact, step))
            case .preferences: parts.append(from(.preference, step))
            case .meetings: parts.append(from(.meeting, step))
            case .notes: parts.append(from(.note, step))
            case .ideas: parts.append(from(.thought, step))
            case .comparison:
                guard let p = prices, let amount = p.opportunity else { throw BrainError.clarify }
                let formatted = String(format: "%d.%02d", amount / 100, amount % 100)
                let line = amount == 0 ? "No lower price in this comparison." :
                    "Potential monthly difference \(p.currency) \(formatted). No purchase or cancellation made."
                parts.append(.init(step: step, lines: [line], evidence: ["user-quoted-prices"]))
            }
        }
        guard parts.map(\.step) == plan.steps,
              parts.allSatisfy({ $0.lines.isEmpty || !$0.evidence.isEmpty }) else { throw BrainError.blocked }
        let prefix = plan.format == .checklist ? "☐ " : "• "
        let heading = plan.format == .emailDraft ? "Subject: \(plan.name)\n\nDraft for review" : plan.name
        let text = ([heading] + parts.map { part in
            let values = part.lines.prefix(40).map { prefix + String($0.prefix(350)) }
            let remaining = part.lines.count > 40 ? "\n\(part.lines.count - 40) more in Max" : ""
            return part.step.label + "\n" + (values.isEmpty ? "No current entries" : values.joined(separator: "\n")) + remaining
        }).joined(separator: "\n\n")
        return Report(skill: skill.id, version: skill.version, sections: parts, text: text)
    }
}
