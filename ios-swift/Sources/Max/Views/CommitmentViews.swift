import SwiftUI
import UserNotifications

struct CommitmentReview: Identifiable {
    let id = UUID()
    let draft: Commitment
    let scope: String
    var original: Commitment? = nil
}

struct CommitmentEditor: View {
    let review: CommitmentReview
    let onSave: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var person: String
    @State private var task: String
    @State private var due: Date
    @State private var hasDue: Bool
    @State private var failure: String?

    init(review: CommitmentReview, onSave: @escaping () -> Void) {
        self.review = review
        self.onSave = onSave
        _person = State(initialValue: review.draft.person)
        _task = State(initialValue: review.draft.task)
        _due = State(initialValue: review.draft.dueDay ?? .now)
        _hasDue = State(initialValue: review.draft.dueDay != nil)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Person", text: $person)
                    TextField("What did you promise?", text: $task, axis: .vertical)
                    Toggle("Has a deadline", isOn: $hasDue)
                    if hasDue { DatePicker("Due date", selection: $due, displayedComponents: .date) }
                } header: { Text("Check the details") } footer: {
                    Text("Saved on this iPhone. You can choose a reminder in Your day after saving.")
                }
                if let failure { Text(failure).foregroundStyle(.red) }
            }
            .navigationTitle(review.original == nil ? "Review commitment" : "Edit commitment")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Save", action: save) }
            }
        }.tint(Color(hex: "#315E73"))
    }

    private func save() {
        var entry = review.draft
        entry.person = person
        entry.task = task
        entry.dueDay = hasDue ? Calendar.current.startOfDay(for: due) : nil
        do {
            try CommitmentStore.shared.save(entry, scope: review.scope, replacing: review.original)
            dismiss()
            onSave()
        } catch { failure = error.localizedDescription }
    }
}

struct CommitmentsView: View {
    let scope: String
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @ObservedObject private var auth = AuthService.shared
    @State private var entries: [Commitment] = []
    @State private var pending: Set<String> = []
    @State private var editor: CommitmentReview?
    @State private var reminder: Commitment?
    @State private var removal: Commitment?
    @State private var notice: String?

    var body: some View {
        NavigationStack {
            List {
                if entries.isEmpty && notice == nil {
                    Text("Tell Max “I promised Justin I’d send the pitch deck on Friday,” or add a commitment here.")
                        .foregroundStyle(.secondary)
                }
                ForEach(entries) { entry in
                    VStack(alignment: .leading, spacing: 8) {
                        Text(entry.task).font(.headline)
                        Text("To \(entry.person)").foregroundStyle(.secondary)
                        if let day = entry.dueDay { Text("Due \(day.formatted(date: .abbreviated, time: .omitted))").font(.subheadline) }
                        Text(entry.status(pending: pending)).font(.subheadline.weight(.semibold))
                        if let when = entry.reminderDate, pending.contains(entry.notificationID), when > .now {
                            Text(when.formatted(date: .abbreviated, time: .shortened)).foregroundStyle(.secondary)
                        }
                        Menu("Actions", systemImage: "ellipsis.circle") {
                            if entry.resolution == .open {
                                Button("Edit", systemImage: "pencil") {
                                    editor = CommitmentReview(draft: entry, scope: scope, original: entry)
                                }
                                if let date = entry.reminderDate, date > .now {
                                    Button("Remove reminder", systemImage: "bell.slash") {
                                        mutate { try CommitmentStore.shared.removeReminder(entry, scope: scope) }
                                    }
                                } else {
                                    Button(entry.schedulingFailed ? "Retry reminder" : "Set a reminder", systemImage: "bell") {
                                        reminder = entry
                                    }
                                }
                                Button("Mark complete", systemImage: "checkmark") {
                                    mutate { try CommitmentStore.shared.resolve(entry, as: .completed, scope: scope) }
                                }
                                Button("Cancel commitment", systemImage: "xmark") {
                                    mutate { try CommitmentStore.shared.resolve(entry, as: .cancelled, scope: scope) }
                                }
                            }
                            Button(role: .destructive) { removal = entry } label: { Label("Delete", systemImage: "trash") }
                        }.buttonStyle(.borderless)
                    }.padding(.vertical, 4)
                }
                if let notice { Text(notice).foregroundStyle(.red) }
            }
            .navigationTitle("Commitments")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } }
                ToolbarItem(placement: .primaryAction) {
                    Button("Add commitment", systemImage: "plus") { editor = CommitmentReview(draft: Commitment(), scope: scope) }
                }
            }
            .task { await reload() }
            .onChange(of: scenePhase) { _, phase in if phase == .active { refresh() } }
            .onChange(of: auth.currentUser?.storageScope) { _, current in if current != scope { dismiss() } }
            .sheet(item: $editor) { CommitmentEditor(review: $0, onSave: refresh) }
            .sheet(item: $reminder, onDismiss: refresh) { CommitmentReminderEditor(entry: $0, scope: scope) }
            .alert("Delete this commitment?", isPresented: Binding(get: { removal != nil }, set: { if !$0 { removal = nil } })) {
                Button("Delete", role: .destructive) {
                    if let removal { mutate { try CommitmentStore.shared.delete(removal, scope: scope) } }
                    removal = nil
                }
                Button("Cancel", role: .cancel) { removal = nil }
            } message: { Text("This also removes its reminder.") }
        }.tint(Color(hex: "#315E73"))
    }

    private func mutate(_ work: () throws -> Void) {
        do { try work(); refresh() } catch { notice = error.localizedDescription }
    }

    private func refresh() { Task { await reload() } }

    private func reload() async {
        CommitmentStore.shared.reconcileRequests(scope: scope)
        let requests = await UNUserNotificationCenter.current().pendingNotificationRequests()
        do {
            entries = try CommitmentStore.shared.entries(scope: scope)
            pending = Set(requests.map(\.identifier))
            notice = nil
        } catch {
            entries = []
            pending = []
            notice = error.localizedDescription
        }
    }

}

private struct CommitmentReminderEditor: View {
    let entry: Commitment
    let scope: String
    @Environment(\.dismiss) private var dismiss
    @State private var date: Date
    @State private var saving = false
    @State private var failure: String?

    init(entry: Commitment, scope: String) {
        self.entry = entry
        self.scope = scope
        let suggested = entry.dueDay.flatMap { Calendar.current.date(bySettingHour: 9, minute: 0, second: 0, of: $0) }
        _date = State(initialValue: max(suggested ?? .distantPast, Date().addingTimeInterval(3600)))
    }

    var body: some View {
        NavigationStack {
            Form {
                Text(entry.task)
                DatePicker("Remind me at", selection: $date)
                Text("iPhone will show a private notification without showing the person or task.").font(.caption)
                if let failure { Text(failure).foregroundStyle(.red) }
            }
            .navigationTitle("Review reminder")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() }.disabled(saving) }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Schedule") {
                        saving = true
                        Task {
                            defer { saving = false }
                            do {
                                try await CommitmentStore.shared.confirmReminder(entry, date: date, scope: scope)
                                dismiss()
                            } catch {
                                failure = error.localizedDescription
                            }
                        }
                    }.disabled(saving || failure != nil)
                }
            }
        }
        .interactiveDismissDisabled(saving)
        .tint(Color(hex: "#315E73"))
    }
}
