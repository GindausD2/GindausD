import SwiftUI

enum SavedMemoryTarget: Identifiable {
    case note(Note), fact(UserMemory), card(MemoryCard)
    var id: String {
        switch self {
        case .note(let note): return "note:" + note.id
        case .fact(let fact): return "fact:" + fact.id
        case .card(let card): return "card:" + card.id
        }
    }
}

struct SavedMemoryEditor: View {
    let target: SavedMemoryTarget
    let accountScope: String
    let onSave: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var title: String
    @State private var content: String
    @State private var category: MemoryCategory
    @State private var error: String?
    @State private var confirmForget = false

    init(target: SavedMemoryTarget, accountScope: String, onSave: @escaping () -> Void) {
        self.target = target; self.accountScope = accountScope; self.onSave = onSave
        switch target {
        case .note(let note):
            _title = State(initialValue: note.title); _content = State(initialValue: note.content); _category = State(initialValue: .other)
        case .fact(let fact):
            _title = State(initialValue: fact.key); _content = State(initialValue: fact.value); _category = State(initialValue: .other)
        case .card(let card):
            _title = State(initialValue: "Memory"); _content = State(initialValue: card.content); _category = State(initialValue: card.category)
        }
    }
    var body: some View {
        NavigationStack {
            Form {
                Section("Saved detail") {
                    if case .note = target { TextField("Title", text: $title) }
                    else if case .fact(let fact) = target {
                        LabeledContent("Fact", value: title)
                        LabeledContent("Scope", value: fact.scopeLabel)
                        LabeledContent("Updated", value: fact.updatedAt.formatted(date: .abbreviated, time: .shortened))
                        if let source = fact.source { LabeledContent("Source", value: source) }
                    }
                    else {
                        Picker("Category", selection: $category) {
                            ForEach(MemoryCategory.allCases, id: \.self) { Text($0.label).tag($0) }
                        }
                    }
                    TextEditor(text: $content).frame(minHeight: 140).accessibilityLabel("Saved memory contents")
                }
                if case .fact(let fact) = target, let revisions = fact.revisions, !revisions.isEmpty {
                    Section("Previous versions · no longer current") {
                        ForEach(Array(revisions.reversed().enumerated()), id: \.offset) { item in
                            VStack(alignment: .leading, spacing: 4) {
                                Text(item.element.value)
                                Text(item.element.supersededAt, style: .date).font(.caption).foregroundStyle(.secondary)
                                if let source = item.element.source { Text(source).font(.caption).foregroundStyle(.secondary) }
                            }
                        }
                    }
                }
                Section {
                    Button("Forget this saved item", role: .destructive) { confirmForget = true }
                } footer: {
                    Text("Changes apply to future messages. Original conversations remain. Manage them from + → Conversation history.")
                }
                if let error { Section { Text(error).foregroundStyle(.red) } }
            }
            .tint(Color(hex: "#315E73"))
            .navigationTitle("Edit saved memory")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { save() }
                        .disabled(content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .alert("Forget this saved item?", isPresented: $confirmForget) {
                Button("Cancel", role: .cancel) {}
                Button("Forget", role: .destructive) { forget() }
            } message: { Text("This removes the saved item and its versions from memory lookup. Manage original conversations separately in + → Conversation history.") }
        }
    }
    private func save() {
        let storage = StorageService.shared
        let saved: Bool
        switch target {
        case .note(let note): saved = storage.updateNote(id: note.id, title: title, content: content, accountScope: accountScope)
        case .fact(let fact): saved = storage.updateFact(id: fact.id, value: content, accountScope: accountScope)
        case .card(let card): saved = storage.updateMemoryCard(id: card.id, content: content, category: category, accountScope: accountScope)
        }
        if saved {
            LiveActivityService.shared.showReceipt(.init(kind: .memory, line1: "Memory updated",
                line2: "Saved just now", iconName: "bookmark.fill"))
        }
        finish(saved)
    }
    private func forget() {
        let storage = StorageService.shared
        let forgotten: Bool
        switch target {
        case .note(let note): forgotten = storage.deleteNote(id: note.id, accountScope: accountScope)
        case .fact(let fact): forgotten = storage.forgetFact(id: fact.id, accountScope: accountScope)
        case .card(let card): forgotten = storage.deleteMemoryCard(id: card.id, accountScope: accountScope)
        }
        finish(forgotten)
    }
    private func finish(_ success: Bool) {
        if success { onSave(); dismiss() }
        else { error = "This saved item is no longer available in this account. Reopen it and try again." }
    }
}
