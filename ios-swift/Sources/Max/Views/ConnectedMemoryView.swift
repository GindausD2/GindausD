import SwiftUI

struct ConnectedMemoryRequest: Identifiable {
    let id = UUID()
    let scope: String
    var subject = ""
    var sourceID: String? = nil
    var followUpsOnly = false
}

struct ConnectedMemoryView: View {
    let request: ConnectedMemoryRequest
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @ObservedObject private var auth = AuthService.shared
    @State private var state = ConnectedMemoryState()
    @State private var records: [ConnectedSource] = []
    @State private var query: String
    @State private var matches: [ConnectedMemoryEngine.Match] = []
    @State private var projectID: UUID?
    @State private var sourceID: String?
    @State private var naming: ConnectedProject?
    @State private var projectName = ""
    @State private var showingName = false
    @State private var confirmingDelete = false
    @State private var notice: String?
    @State private var usable = false
    @State private var selectedInitialProject = false

    init(request: ConnectedMemoryRequest) {
        self.request = request
        _query = State(initialValue: request.subject)
        _sourceID = State(initialValue: request.sourceID)
    }

    private var project: ConnectedProject? { state.projects.first { $0.id == projectID } }
    private var scopedRecords: [ConnectedSource] { state.sources(records, project: projectID) }
    private var focused: ConnectedSource? { scopedRecords.first { $0.id == sourceID } }

    var body: some View {
        NavigationStack {
            List {
                if !usable {
                    Text(notice ?? "Turn Saved Memory on to use Connected Memory.")
                        .foregroundStyle(.secondary)
                } else {
                    projectSection
                    if !request.followUpsOnly { searchSection }
                    if let focused { sourceSection(focused) }
                    if query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        followUpSection
                        if !request.followUpsOnly { themeSection }
                    }
                    if !request.followUpsOnly { resultSection }
                    preferenceSection
                    if let notice { Text(notice).foregroundStyle(.secondary) }
                }
            }
            .navigationTitle("Connected Memory")
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .onAppear(perform: reload)
            .onChange(of: scenePhase) { _, phase in if phase == .active { reload() } }
            .onChange(of: auth.currentUser?.storageScope) { _, scope in
                if scope != request.scope { records = []; matches = []; dismiss() }
            }
            .onChange(of: projectID) { _, _ in sourceID = nil; search() }
            .alert(naming == nil ? "New project" : "Rename project", isPresented: $showingName) {
                TextField("Project name", text: $projectName)
                Button("Save", action: saveProject)
                Button("Cancel", role: .cancel) {}
            }
            .confirmationDialog("Delete this project?", isPresented: $confirmingDelete) {
                Button("Delete project", role: .destructive) {
                    guard let projectID else { return }
                    if persist({ $0.removeProject(projectID) }) { self.projectID = nil }
                }
            } message: {
                Text("The original thoughts, notes, and commitments will stay saved.")
            }
        }.tint(Color(hex: "#315E73"))
    }

    private var projectSection: some View {
        Section("Projects") {
            Picker("Search in", selection: $projectID) {
                Text("All memory").tag(Optional<UUID>.none)
                ForEach(state.projects) { item in
                    Text(item.name + (item.archived ? " (Archived)" : "")).tag(Optional(item.id))
                }
            }
            if let project {
                Menu("Manage project") {
                    Button("Rename") { beginNaming(project) }
                    Button(project.archived ? "Unarchive" : "Archive") {
                        _ = persist { value in
                            if let index = value.projects.firstIndex(where: { $0.id == project.id }) {
                                value.projects[index].archived.toggle()
                            }
                        }
                    }
                    Button("Delete", role: .destructive) { confirmingDelete = true }
                }
            }
            Button("New project", systemImage: "plus") { beginNaming(nil) }
            if projectID != nil {
                Text("Only memories you link to this project appear here. Open a source under All memory to link it.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private var searchSection: some View {
        Section("Find a connection") {
            TextField("Topic, idea, or person", text: $query)
                .onSubmit { sourceID = nil; search() }
            Button("Search saved memory", systemImage: "magnifyingglass") { sourceID = nil; search() }
        }
    }

    @ViewBuilder private var followUpSection: some View {
        let open = scopedRecords.filter(\.openCommitment)
        if !open.isEmpty || request.followUpsOnly {
            Section("Unfinished commitments") {
                if open.isEmpty { Text("No unfinished commitments here.").foregroundStyle(.secondary) }
                ForEach(Array(open.prefix(8))) { source in
                    Button(source.title) { sourceID = source.id }
                }
            }
        }
    }

    @ViewBuilder private var themeSection: some View {
        let themes = ConnectedMemoryEngine.recurringThemes(scopedRecords).prefix(3)
        if !themes.isEmpty {
            Section {
                ForEach(Array(themes)) { theme in
                    VStack(alignment: .leading, spacing: 5) {
                        Text(theme.term.capitalized).font(.headline)
                        ForEach(theme.sourceIDs, id: \.self) { id in
                            if let source = scopedRecords.first(where: { $0.id == id }) {
                                Button(source.title) { sourceID = id }
                            }
                        }
                    }
                }
            } header: { Text("Topics you’ve returned to") } footer: {
                Text("These links show words repeated in saved entries on different days. They don’t establish a new fact or decision.")
            }
        }
    }

    private var resultSection: some View {
        Section(query.isEmpty ? "Saved sources" : "Search results") {
            if !query.isEmpty {
                if matches.isEmpty { Text("No matching sources. Try another topic.").foregroundStyle(.secondary) }
                ForEach(Array(matches.prefix(20))) { match in
                    Button { sourceID = match.id } label: { sourceLabel(match.source, reason: match.reason) }
                }
            } else {
                if scopedRecords.isEmpty { Text("No sources here yet.").foregroundStyle(.secondary) }
                ForEach(Array(scopedRecords.sorted { $0.date > $1.date }.prefix(30))) { source in
                    Button { sourceID = source.id } label: { sourceLabel(source) }
                }
            }
        }
    }

    private func sourceLabel(_ source: ConnectedSource, reason: String? = nil) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(source.title).foregroundStyle(.primary)
            Text(source.kind.rawValue + (reason.map { " · " + $0 } ?? ""))
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private func sourceSection(_ source: ConnectedSource) -> some View {
        Section("Original source") {
            Text(source.title).font(.headline)
            Text(source.kind.rawValue)
            if source.date != .distantPast {
                if source.kind == .commitment { Text("Due \(source.date.formatted(date: .abbreviated, time: .omitted))") }
                else { Text(source.date.formatted(date: .abbreviated, time: .omitted)) }
            }
            if let person = source.person, !person.isEmpty { Text(person) }
            if let legacy = source.legacyProject { Text("Original memory label: \(legacy)").foregroundStyle(.secondary) }
            if !source.text.isEmpty { Text(source.text).textSelection(.enabled) }
            if let reason = matches.first(where: { $0.id == source.id })?.reason { Text(reason).font(.caption) }
            Picker("Linked project", selection: Binding(
                get: { state.links[source.id] },
                set: { id in
                    _ = persist {
                        if let id, !$0.projects.contains(where: { $0.id == id }) { return }
                        $0.links[source.id] = id
                    }
                }
            )) {
                Text("None").tag(Optional<UUID>.none)
                ForEach(state.projects) { project in Text(project.name).tag(Optional(project.id)) }
            }
            Toggle("Mark as useful", isOn: Binding(get: { state.important.contains(source.id) }, set: { useful in
                _ = persist {
                    if useful { $0.important.insert(source.id) }
                    else { $0.important.remove(source.id) }
                }
            }))
        }
    }

    private var preferenceSection: some View {
        Section {
            Toggle("Suggest related memories in chats", isOn: Binding(get: { state.suggestionsEnabled }, set: { enabled in
                _ = persist { $0.suggestionsEnabled = enabled }
            }))
            if !state.dismissed.isEmpty {
                Button("Reset dismissed suggestions") { _ = persist { $0.dismissed.removeAll() } }
            }
        } footer: {
            Text("Suggestions are optional and appear in Max while you use it. Source text and project links stay on this device.")
        }
    }

    private func beginNaming(_ item: ConnectedProject?) {
        naming = item
        projectName = item?.name ?? ""
        showingName = true
    }

    private func saveProject() {
        let name = projectName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name.count <= 80 else { notice = "Use a project name between 1 and 80 characters."; return }
        let previous = naming
        guard !state.projects.contains(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame && $0.id != previous?.id }) else {
            notice = "A project already has that name."
            return
        }
        var item = previous ?? ConnectedProject(name: name)
        item.name = name
        if persist({ value in
            if let index = value.projects.firstIndex(where: { $0.id == item.id }) { value.projects[index] = item }
            else { value.projects.append(item) }
        }) { projectID = item.id }
    }

    private func persist(_ edit: (inout ConnectedMemoryState) -> Void) -> Bool {
        let store = StorageService.shared
        guard store.usesSavedMemory, store.updateConnectedMemory(scope: request.scope, edit) else {
            notice = "Max couldn’t save this change."
            return false
        }
        reload()
        return true
    }

    private func reload() {
        let store = StorageService.shared
        guard store.accountScope == request.scope, store.usesSavedMemory,
              let updated = store.connectedMemoryState(scope: request.scope) else {
            usable = false; records = []; matches = []; return
        }
        state = updated
        if !selectedInitialProject {
            selectedInitialProject = true
            if !request.subject.isEmpty,
               let project = state.projects.first(where: { !$0.archived && $0.name.caseInsensitiveCompare(request.subject) == .orderedSame }) {
                projectID = project.id
                query = ""
            }
        }
        records = ConnectedMemoryIndex.records(scope: request.scope)
        usable = true
        notice = nil
        search()
    }

    private func search() {
        guard !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { matches = []; return }
        matches = ConnectedMemoryIndex.matches(query, records: records, state: state, project: projectID)
    }
}
