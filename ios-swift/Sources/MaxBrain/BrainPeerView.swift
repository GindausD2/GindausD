#if canImport(SwiftUI) && canImport(CloudKit)
import SwiftUI
import CloudKit
import Combine
#if os(macOS)
import AppKit
#endif

/// No persistent peer cache and no executable import. Only the authenticated
/// owner can approve a proposed workflow against their live Connected Memory.
struct BrainPeerView: View {
    var expectedOwner: UUID? = nil
    var localInputs: ((UUID) throws -> BrainContext)? = nil
    @State private var previewText: String?
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dismiss) private var dismiss
    @State private var code = ""
    @State private var packet: SkillExchange?
    @State private var available: [SkillExchange.Entry] = []
    @State private var message = ""
    @State private var demonstration = BrainDemonstration()
    @State private var name = ""
    @State private var permittedApps = Set<String>()
    @State private var generation = UUID()
    @State private var proposed: SkillPlan?
    #if os(macOS)
    @State private var indicator: NSStatusItem?
    private let mappings: [String: BrainStep] = ["com.apple.Notes": .notes, "com.apple.reminders": .open, "com.apple.iCal": .meetings]
    #endif

    var body: some View {
        NavigationStack {
            List {
                Section("Same Apple Account") {
                    SecureField("Private pairing code", text: $code)
                        .onChange(of: code) { _, _ in reset() }
                    Button("Refresh shared skills") { refresh() }
                    if !message.isEmpty { Text(message).font(.caption) }
                }
                if packet != nil {
                    if let previewText {
                        Section("Current local preview") { Text(previewText).privacySensitive() }
                    }
                    Section("Shared instructions") {
                        ForEach(available) { item in
                            VStack(alignment: .leading) {
                                Text(item.plan.name).font(.headline)
                                Text(item.plan.steps.map(\.label).joined(separator: " → "))
                                Text("v\(item.version) · \(item.plan.format.rawValue)").font(.caption)
                                if localInputs != nil {
                                    Button("Preview with local data") { preview(item) }
                                }
                            }.privacySensitive()
                        }
                    }
                    teaching
                }
            }
            .navigationTitle("Max Brain")
            .toolbar { Button("Close") { reset(); dismiss() } }
            .onDisappear { reset() }
            .onChange(of: scenePhase) { _, phase in
                if phase == .background { previewText = nil }
            }
            .onReceive(NotificationCenter.default.publisher(for: .CKAccountChanged)) { _ in reset(); code = "" }
            .task(id: packet?.revision) {
                while let current = packet, let key = UUID(uuidString: code), !Task.isCancelled {
                    do {
                        available = try current.read(code: key, owner: expectedOwner, now: Date())
                        try await Task.sleep(for: .seconds(10))
                        try Task.checkCancellation()
                        let fresh = try await BrainCloud.fetch(key)
                        guard !Task.isCancelled, current.revision == packet?.revision else { return }
                        guard fresh.revision == current.revision else { reset(); message = "Refresh to see changes."; return }
                    } catch {
                        if !Task.isCancelled { reset(); message = "Refresh to reconnect." }
                        return
                    }
                }
            }
            #if os(macOS)
            .onChange(of: demonstration.phase) { _, phase in
                if phase == .teaching {
                    let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
                    item.button?.title = "● Max teaching"
                    item.button?.toolTip = "Selected app activations only. Return to Max to pause or stop."
                    indicator = item
                } else { removeIndicator() }
            }
            .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didActivateApplicationNotification)) { event in
                guard demonstration.phase == .teaching, let app = event.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                      let id = app.bundleIdentifier, permittedApps.contains(id), let step = mappings[id] else { return }
                demonstration.observe(step, authorized: true, sensitive: false)
            }
            #endif
        }
        #if os(macOS)
        .frame(minWidth: 420, minHeight: 500)
        #endif
    }

    @ViewBuilder private var teaching: some View {
        Section("Teach by example") {
            Text("Record only selected steps. The iPhone owner must review your suggestion before it becomes a skill.").font(.caption)
            TextField("Skill name", text: $name)
            #if os(macOS)
            Text("Optionally map a switch to a chosen app to a report section. This reads only the selected app’s activation. No window text, documents, screenshots, keys or clicks.").font(.caption)
            ForEach(mappings.keys.sorted(), id: \.self) { id in
                Toggle(id.replacingOccurrences(of: "com.apple.", with: "") + " → " + (mappings[id]?.label ?? ""), isOn: Binding(get: {
                    permittedApps.contains(id)
                }, set: { allowed in
                    if allowed { permittedApps.insert(id) } else { permittedApps.remove(id) }
                })).disabled(demonstration.phase != .off)
            }
            #endif
            if demonstration.phase == .off {
                Button("Start teaching") { proposed = nil; demonstration.start() }
            } else {
                Label(demonstration.phase == .teaching ? "Teaching active" : "Teaching paused", systemImage: "record.circle")
                    .foregroundStyle(.red)
                Button(demonstration.phase == .teaching ? "Pause" : "Resume") {
                    if demonstration.phase == .teaching { demonstration.pause() } else { demonstration.resume() }
                }
                ForEach(BrainStep.allCases) { step in
                    Button(step.label) { demonstration.observe(step, authorized: true, sensitive: false) }
                        .disabled(demonstration.phase == .paused)
                }
                Text(demonstration.steps.map(\.label).joined(separator: " → "))
                Button("Review example") {
                    do { proposed = try demonstration.finish(name: name) }
                    catch { message = error.localizedDescription }
                }
                Button("Discard example", role: .destructive) { demonstration.cancel(); proposed = nil }
            }
            if let proposed {
                Text(proposed.name + " · " + proposed.steps.map(\.label).joined(separator: " → "))
                Button("Offer to owner for review") {
                    guard let code = UUID(uuidString: code), let packet else { return }
                    Task {
                        do {
                            try await BrainCloud.propose(proposed, code: code, revision: packet.revision)
                            reset(); message = "The owner can now review your suggestion."
                        } catch { message = "The library changed or expired. Refresh and try again." }
                    }
                }
            }
        }
    }

    #if os(macOS)
    private func removeIndicator() {
        if let indicator { NSStatusBar.system.removeStatusItem(indicator) }
        indicator = nil
    }
    #endif

    private func preview(_ item: SkillExchange.Entry) {
        guard let code = UUID(uuidString: code), let localInputs else { return }
        let token = generation
        previewText = nil
        Task {
            do {
                let fresh = try await BrainCloud.fetch(code)
                guard token == generation, fresh.revision == packet?.revision, scenePhase == .active else { return }
                let inputs = try localInputs(fresh.owner)
                let result = try fresh.preview(item, code: code, context: inputs, now: Date())
                previewText = result.text
            } catch { message = "These steps require different permissions or the shared version changed." }
        }
    }

    private func reset() {
        #if os(macOS)
        removeIndicator()
        #endif
        previewText = nil
        generation = UUID()
        demonstration.cancel()
        proposed = nil; name = ""; packet = nil; available = []
        permittedApps.removeAll()
    }
    private func refresh() {
        reset()
        let attempt = generation
        guard let code = UUID(uuidString: code) else { message = "Enter the full code."; return }
        Task {
            do {
                let value = try await BrainCloud.fetch(code)
                guard generation == attempt else { return }
                available = try value.read(code: code, owner: expectedOwner, now: Date())
                packet = value
                message = "View only. No access to the owner’s data or schedules."
            } catch { message = "Pairing failed or the code expired." }
        }
    }
}
#endif
