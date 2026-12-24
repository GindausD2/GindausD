import SwiftUI
import UserNotifications

struct BrainView: View {
    let visit: BrainVisit
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scene
    @ObservedObject private var auth = AuthService.shared
    @State private var book: BrainBook?
    @State private var draft = SkillPlan(name: "", steps: [])
    @State private var editing: BrainSkill?
    @State private var start = Date().addingTimeInterval(3600)
    @State private var output: String?
    @State private var notice: String?
    @State private var confirmDelete: BrainSkill?
    @State private var scheduleItem: BrainSkill?
    @State private var projects: [ConnectedProject] = []
    @State private var price = ""
    @State private var offer = ""
    @State private var currency = "NGN"
    @State private var showPeer = false
    @State private var showingCode = false
    @State private var templateText = ""
    @State private var templateError = false
    @State private var templateShown: UUID?
    @State private var export: String?
    @State private var graphInfo = ""

    private var scope: String { visit.scope }
    private var enabled: Bool { StorageService.shared.usesSavedMemory }
    private var authorized: Bool { auth.currentUser?.id == scope && !auth.isDemoExpired }

    var body: some View {
        NavigationStack {
            Form {
                if authorized, let book {
                    if let notice { Section { Text(notice).foregroundStyle(.secondary) } }
                    if let output { Section("Current result") { Text(output).textSelection(.enabled).privacySensitive() } }
                    if !enabled { Text("Memory is paused. You can still review, export or delete skills.") }
                    if enabled {
                        portableTemplate
                        editor
                    }
                    Section("Learned skills") {
                        if book.skills.isEmpty { Text("No skills yet. Try a weekly report with open and completed tasks.") }
                        ForEach(book.skills) { item in skillRow(item) }
                    }
                    if enabled, let suggested = book.suggestion {
                        Section("Suggested from repeated requests") {
                            Text(suggested.steps.map(\.label).joined(separator: ", "))
                            Button("Review steps") { edit(suggested) }
                            Button("Dismiss") {
                                change { data in
                                    for step in suggested.steps { data.dismissed.insert(step.rawValue) }
                                }
                            }
                        }
                    }
                    controls(book)
                    if enabled { sharing(book) }
                } else { Text(notice ?? "Checking account…") }
            }
            .navigationTitle("Max Brain")
            .toolbar { Button("Done") { dismiss() } }
            .task { load(initial: true) }
            .onChange(of: auth.currentUser?.id) { _, value in if value != scope { dismiss() } }
            .onChange(of: scene) { _, phase in
                if phase != .active {
                    output = nil; export = nil; showingCode = false
                    templateShown = nil; templateText = ""; templateError = false
                }
                else { load() }
            }
             .sheet(isPresented: $showPeer) {
                BrainPeerView(expectedOwner: UUID(uuidString: scope), localInputs: { owner in
                    let context = try BrainHost.context(scope)
                    guard context.owner == owner else { throw BrainError.access }
                    return context
                })
            }
            .alert("Delete this skill, all versions and its schedule?", isPresented: presented($confirmDelete), presenting: confirmDelete) { item in
                Button("Delete", role: .destructive) {
                    change { $0.delete(item.id, now: Date()) }
                    BrainHost.clearNotification(item.id)
                    clearForm()
                }
                Button("Keep", role: .cancel) {}
            }
            .alert("Allow this exact version to run weekly on this device?", isPresented: presented($scheduleItem), presenting: scheduleItem) { item in
                Button("Allow weekly") {
                    change { try $0.authorizeWeekly(id: item.id, version: item.version, first: start, now: Date(), zone: .current) }
                    Task {
                        let allowed = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
                        if allowed != true { notice = "Notifications are off. Check run history here." }
                    }
                }
                Button("Cancel", role: .cancel) {}
            } message: { item in
                Text("\(item.plan.name) · \(item.plan.steps.map(\.label).joined(separator: ", "))\nFirst due \(start.formatted()). Max checks when iOS lets it run. No message will be sent.")
            }
        }
    }

    private func presented(_ value: Binding<BrainSkill?>) -> Binding<Bool> {
        Binding(get: { value.wrappedValue != nil }, set: { if !$0 { value.wrappedValue = nil } })
    }

    private var portableTemplate: some View {
        Section {
            DisclosureGroup("Use a skill code") {
                Text("Copy a format and ordered steps from Max on Android, iPhone or iPad. Changes and deletions stay on each device. No records, names or schedules are copied.")
                    .font(.footnote)
                if editing != nil || !draft.name.isEmpty || !draft.steps.isEmpty || draft.project != nil {
                    Text("Save or clear your current draft before using a code.").font(.footnote)
                } else {
                    TextField("Skill code", text: $templateText)
                        .textInputAutocapitalization(.characters).autocorrectionDisabled()
                        .privacySensitive()
                        .onChange(of: templateText) { _, _ in templateError = false }
                    Button("Review steps") {
                        guard authorized, enabled, editing == nil, draft.name.isEmpty,
                              draft.steps.isEmpty, draft.project == nil else { return }
                        guard let plan = try? SkillTemplate.decode(templateText) else {
                            templateError = true
                            return
                        }
                        price = ""; offer = ""; sameTerms = false
                        edit(plan)
                        templateText = ""
                        notice = "Name this copy and review each step before saving. Nothing has run."
                    }.disabled(templateText.isEmpty)
                    if templateError {
                        Text("Check the code and use uppercase letters.").font(.footnote)
                    }
                }
            }
        }
    }

    @ViewBuilder private var editor: some View {
        Section(editing == nil ? "Teach a skill" : "Correct this skill") {
            TextField("Weekly report", text: $draft.name)
            Picker("Prepare", selection: $draft.format) {
                Text("Report").tag(SkillPlan.Format.report)
                Text("Checklist").tag(SkillPlan.Format.checklist)
                Text("Email draft").tag(SkillPlan.Format.emailDraft)
            }
            Picker("Sources", selection: $draft.project) {
                Text("All current records").tag(UUID?.none)
                ForEach(projects) { project in Text(project.name).tag(Optional(project.id)) }
            }
            Text("Choose steps in order. Select one again to remove it. Project filters apply to saved facts, meetings, notes and ideas.")
                .font(.footnote)
            ForEach(BrainStep.allCases) { step in
                Button {
                    if draft.steps.contains(step) { draft.steps.removeAll { $0 == step } }
                    else { draft.steps.append(step) }
                } label: {
                    HStack {
                        Text(step.label)
                        Spacer()
                        if let index = draft.steps.firstIndex(of: step) { Text("Step \(index + 1)") }
                    }
                }
            }
            if !draft.steps.isEmpty {
                Text(draft.requiredInputs.joined(separator: " → ")).font(.caption)
                Text(draft.outcome).font(.footnote)
            }
            Button(editing == nil ? "Approve and save skill" : "Save correction and stop old schedule") {
                let old = editing
                let saved = change { try $0.approve(draft, replacing: old?.id, version: old?.version, now: Date()) }
                if saved {
                    if let old { BrainHost.clearNotification(old.id) }
                    clearForm()
                    notice = "Saved on this device. Ask Max to prepare it by name."
                }
            }.disabled(draft.name.isEmpty || draft.steps.isEmpty)
            Button("Clear draft") { clearForm() }
        }
        if draft.steps.contains(.comparison) || book?.skills.contains(where: { $0.plan.steps.contains(.comparison) }) == true {
            Section("Optional price inputs") {
                Text("Enter monthly prices in minor units, such as kobo or cents. Only compare matching terms. Values stay out of the skill.")
                Picker("Currency", selection: $currency) {
                    ForEach(["NGN","USD","GBP","EUR","CAD"], id: \.self) { Text($0) }
                }
                TextField("Current price", text: $price).keyboardType(.numberPad)
                TextField("Alternative price", text: $offer).keyboardType(.numberPad)
                Toggle("I verified equivalent monthly terms", isOn: $sameTerms)
            }
        }
    }

    @State private var sameTerms = false
    @ViewBuilder private func skillRow(_ item: BrainSkill) -> some View {
        DisclosureGroup(item.plan.name) {
            Text("Version \(item.version) · \(item.confidence) · \(item.plan.origin.rawValue)")
            Text(item.plan.steps.map(\.label).joined(separator: " → "))
            Text(item.plan.verification).font(.caption)
            if let expires = item.expires { Text("Expires \(expires.formatted())") }
            if enabled {
                Button("Prepare now") { perform(item) }
                Button("Edit steps") { edit(item.plan, item) }
                if item.isActive(Date()), let code = try? SkillTemplate.encode(item.plan) {
                    Button(templateShown == item.id ? "Hide skill code" : "Show skill code") {
                        templateShown = templateShown == item.id ? nil : item.id
                    }
                    if templateShown == item.id {
                        Text(code).font(.body.monospaced()).textSelection(.enabled)
                            .accessibilityLabel(Text(code.map { String($0) }.joined(separator: " ")))
                            .privacySensitive()
                        Text("Anyone with the code can see the section types and format. Use it in Max Brain on another phone to review an independent copy. No automatic updates or deletions.")
                            .font(.footnote)
                    }
                } else {
                    Text("Skill codes require shared steps and no project filter.").font(.footnote)
                }
            }
            if let schedule = item.schedule {
                Text("Next due \(schedule.next.formatted())")
                Button("Stop weekly runs") {
                    change { $0.cancel(item.id) }
                    BrainHost.clearNotification(item.id)
                }
            } else if enabled, book?.proactive == true, !item.plan.steps.contains(.comparison) {
                DatePicker("First run", selection: $start, in: Date()...)
                Button("Review weekly schedule") { scheduleItem = item }
            }
            ForEach(item.history.reversed(), id: \.number) { version in
                Text("v\(version.number) · \(version.plan.steps.map(\.label).joined(separator: ", "))").font(.caption)
            }
            ForEach(item.receipts.indices.reversed(), id: \.self) { i in
                let receipt = item.receipts[i]
                Text("\(receipt.at.formatted()) · v\(receipt.version) · \(receipt.count) entries · \(receipt.successful ? "Verified" : "Needs review")").font(.caption)
            }
            Button("Delete skill", role: .destructive) { confirmDelete = item }
        }
    }

    @ViewBuilder private func controls(_ value: BrainBook) -> some View {
        Section("Learning and privacy") {
            Toggle("Suggest repeated steps", isOn: Binding(get: { value.learnPatterns }, set: { enabled in
                change { $0.learnPatterns = enabled; $0.consolidate(at: Date()) }
            }))
            Toggle("Allow skill suggestions and schedules", isOn: Binding(get: { value.proactive }, set: { enabled in
                change { $0.proactive = enabled; $0.consolidate(at: Date()) }
                if !enabled { for item in value.skills { BrainHost.clearNotification(item.id) } }
            }))
            Text("Suggestions use task categories only. Turning off schedules cancels all future runs. Connected Memory has its own suggestion setting.").font(.footnote)
            Picker("Keep new skills", selection: Binding(get: { value.defaultRetentionDays ?? 0 }, set: { days in
                change { $0.defaultRetentionDays = days == 0 ? nil : days }
            })) {
                Text("Until deleted").tag(0)
                Text("30 days").tag(30)
                Text("One year").tag(365)
            }
            if !graphInfo.isEmpty { Text(graphInfo).font(.caption) }
            Button("Prepare private export") {
                do { export = try BrainHost.export(scope: scope) }
                catch { notice = error.localizedDescription }
            }
            if let export { ShareLink("Share private JSON", item: export) }
        }
    }

    @ViewBuilder private func sharing(_ value: BrainBook) -> some View {
        Section("Private device exchange") {
            Text("Share skill names and steps for 15 minutes with a device on your Apple Account. No reports, project skills, history or schedules. Keep the pairing code private.").font(.footnote)
            if let code = value.channel {
                if showingCode {
                    Text(code.uuidString).textSelection(.enabled).privacySensitive()
                }
                Button("Check for a suggested skill") { exchange(code: code, receive: true) }
                Button("Revoke access") { exchange(code: code, receive: false) }
            } else {
                Button("Start sharing with a code") { exchange(code: nil, receive: false) }
            }
            Button("Use a code from another device") { showPeer = true }
        }
    }

    private func load(initial: Bool = false) {
        do {
            let value = try BrainHost.vault(scope, management: true).read(at: Date())
            book = value
            if enabled, let context = try? BrainHost.context(scope) {
                projects = context.state.projects.filter { !$0.archived }
                let graph = context.consolidate(skills: value.skills)
                graphInfo = "\(graph.records.count) current sources · \(graph.edges.count) connections · \(graph.conflicts.count) conflicts"
            }
            guard initial else { return }
            guard visit.expires > Date() else { throw BrainError.expired }
            if let id = visit.skillID {
                guard let skill = value.skills.first(where: { $0.id == id && $0.version == visit.version }) else { throw BrainError.missing }
                output = try BrainHost.context(scope).prepare(skill).text
            }
            switch visit.command {
            case .teach(let plan, let correction):
                let old = value.find(plan.name, now: Date())
                guard correction == (old != nil) else { throw BrainError.conflict }
                var next = plan
                if let old { next.project = old.plan.project; next.format = old.plan.format }
                edit(next, old)
            case .perform(let key):
                guard let skill = value.find(key, now: Date()) else { throw BrainError.missing }
                perform(skill)
            case .clarify: notice = BrainError.clarify.localizedDescription
            default: break
            }
        } catch { notice = error.localizedDescription }
    }

    private func perform(_ item: BrainSkill) {
        output = nil
        do {
            var prices: BrainContext.PricePair?
            if let a = Int(price), let b = Int(offer) {
                prices = .init(currency: currency, currentMonthlyMinor: a, alternativeMonthlyMinor: b, sameTerms: sameTerms)
            }
            let report = try BrainHost.run(item, scope: scope, prices: prices)
            output = report.text
            LiveActivityService.shared.showReceipt(.init(kind: .agent, line1: "Max Brain",
                line2: "\(report.sections.count) sections ready", iconName: "checklist"))
            price = ""; offer = ""; sameTerms = false
            notice = nil
            load()
        } catch { notice = error.localizedDescription }
    }

    private func edit(_ plan: SkillPlan, _ old: BrainSkill? = nil) {
        draft = plan; editing = old
        if old != nil { draft.origin = .corrected }
        output = nil
    }
    private func clearForm() { edit(SkillPlan(name: "", steps: [])) }

    @discardableResult private func change(_ body: (inout BrainBook) throws -> Void) -> Bool {
        do {
            guard authorized, let book else { return false }
            templateShown = nil
            try BrainHost.vault(scope, management: true).edit(at: Date(), expected: book.revision, body)
            load()
            notice = nil; export = nil; output = nil
            if self.book?.dirty == true && self.book?.channel != nil {
                showingCode = false
                Task { await BrainHost.refresh(scope: scope); load() }
            }
            return true
        } catch { notice = error.localizedDescription; load(); return false }
    }

    private func exchange(code: UUID?, receive: Bool) {
        Task { @MainActor in
            do {
                let store = try BrainHost.vault(scope)
                let snapshot = try store.read(at: Date())
                if let code {
                    guard code == snapshot.channel, let account = snapshot.channelAccount else { throw BrainError.revoked }
                    if receive {
                        guard try await BrainDeviceSync.accountToken() == account else { throw BrainError.revoked }
                        let packet = try await BrainCloud.fetch(code)
                        let latest = try BrainHost.vault(scope).read(at: Date())
                        edit(try packet.proposed(for: latest, now: Date()))
                        notice = "Review the proposed steps before saving."
                    } else {
                        BrainDeviceSync.queueRevoke(code, account: account)
                        try store.edit(at: Date()) {
                            if $0.channel == code { $0.channel = nil; $0.channelAccount = nil }
                        }
                        showingCode = false
                        notice = "Revocation requested. Remote access may last until iCloud reconnects or the code expires."
                    }
                } else {
                    guard snapshot.channel == nil else { throw BrainError.conflict }
                    var candidate = snapshot
                    let code = UUID()
                    candidate.channel = code
                    let account = try await BrainDeviceSync.accountToken()
                    guard try BrainHost.vault(scope).read(at: Date()).revision == snapshot.revision else {
                        throw BrainError.conflict
                    }
                    do {
                        try await BrainCloud.publish(SkillExchange(book: candidate, now: Date()))
                        guard try await BrainDeviceSync.accountToken() == account else { throw BrainError.revoked }
                        try BrainHost.vault(scope).edit(at: Date(), expected: snapshot.revision) {
                            $0.channel = code; $0.channelAccount = account; $0.dirty = false
                        }
                    } catch { BrainDeviceSync.queueRevoke(code, account: account); throw error }
                    showingCode = true
                }
                load()
            } catch { notice = "Couldn’t complete exchange. Check iCloud, refresh or revoke the old code." }
        }
    }
}
