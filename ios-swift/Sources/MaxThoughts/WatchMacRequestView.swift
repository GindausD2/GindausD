#if os(macOS) || os(watchOS) || os(iOS)
import SwiftUI
import CloudKit
import Combine
#if os(macOS)
import AppKit
#elseif os(watchOS)
import WatchKit
#endif

@MainActor
struct WatchMacRequestView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scene
    @State private var owner: CKRecord.ID?
    @State private var request: WatchMacRequest?
    @State private var operation: Task<Void, Never>?
    @State private var failure: String?
    @State private var draft = ""
    #if DEBUG && os(macOS)
    @State private var showReview = false
    #endif
    #if os(iOS)
    @ObservedObject private var auth = AuthService.shared
    #endif
    #if !os(macOS)
    @State private var action = WatchMacRequest.Action.plan
    #endif

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text("Mac requests").font(.headline)
                Text("One request per private iCloud account. Review it on your Mac within five minutes.").font(.caption)
                if let request {
                    Text(request.action.title).font(.headline)
                    Text("Request \(request.reference)").font(.caption.monospaced())
                    Text(status(request.phase))
                    if request.phase == .waiting {
                        Text(timerInterval: request.issued...request.deadline, countsDown: true).monospacedDigit()
                        if !request.draft.isEmpty {
                            Text(verbatim: request.draft).privacySensitive()
                        }
                        #if os(macOS)
                        Text("Match the request number on the requesting device before approving.").font(.caption)
                        Button(request.action == .codexDraft ? "Accept draft" : "Approve and open") {
                            run { account in try await approve(request, account: account) }
                        }.buttonStyle(.borderedProminent)
                        Button("Decline", role: .destructive) { change(request, to: .declined) }
                        #else
                        Button("Cancel request", role: .destructive) { change(request, to: .cancelled) }
                        #endif
                    }
                } else if owner != nil && failure == nil {
                    Text("No current request.").foregroundStyle(.secondary)
                }
                #if os(macOS)
                if !draft.isEmpty {
                    Divider()
                    Text("Select and copy this draft into your chosen Codex workspace. Review it before sending.").font(.caption)
                    Text(verbatim: draft).textSelection(.enabled).privacySensitive()
                    #if DEBUG
                    Button("Review with local Codex…") { showReview = true }
                        .sheet(isPresented: $showReview) { CodexReviewView(draft: draft) }
                    #endif
                    Button("Dismiss draft") { draft = "" }
                }
                #else
                if owner != nil && request?.pending != true && failure == nil {
                    ForEach(WatchMacRequest.Action.allCases, id: \.self) { item in
                        Button { action = item } label: {
                            Label(item.title, systemImage: action == item ? "checkmark.circle.fill" : "circle")
                                .font(.caption)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .accessibilityValue(action == item ? "Selected" : "")
                    }
                    if action == .codexDraft {
                        TextField("Dictate or type", text: $draft)
                        Text(verbatim: draft).privacySensitive()
                        Text("The draft stays in encrypted iCloud storage until reviewed, cancelled or cleared on the next check after expiry. Nothing is sent to Codex.").font(.caption)
                        if draft.utf8.count > 2000 { Text("Shorten the draft.") }
                    }
                    Button("Request on Mac") {
                        guard let item = makeRequest() else { return }
                        run { account in
                            try await WatchMacMailbox.submit(item, owner: account)
                            request = item
                            draft = ""
                            #if os(watchOS)
                            WKInterfaceDevice.current().play(.success)
                            #elseif os(iOS)
                            showStatus(item)
                            #endif
                        }
                    }.disabled(makeRequest() == nil)
                }
                #endif
                if let failure { Text(failure).font(.caption) }
                if operation != nil { ProgressView() }
                Button("Refresh") { refresh() }
            }
            .disabled(operation != nil)
            .padding()
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        #if os(macOS)
        .frame(minWidth: 380, idealWidth: 420, minHeight: 380, idealHeight: 480)
        #endif
        .toolbar { Button("Close") { reset(); dismiss() } }
        .privacySensitive()
        .task {
            refresh()
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(12)) } catch { return }
                guard scene == .active, failure == nil, owner != nil else { continue }
                #if !os(macOS)
                guard request?.pending == true else { continue }
                #else
                guard draft.isEmpty else { continue }
                #endif
                refresh()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .CKAccountChanged)) { _ in
            reset()
            dismiss()
        }
        #if os(iOS)
        .onChange(of: auth.currentUser?.id) { _, _ in reset(); dismiss() }
        #endif
        .onDisappear { reset() }
    }

    private func status(_ phase: WatchMacRequest.Phase) -> String {
        switch phase {
        case .waiting: "Waiting for Mac approval."
        case .claimed: "Approval recorded. Check the Mac for the result."
        case .cancelled: "Cancelled."
        case .declined: "Declined on Mac."
        case .opened: "The requested apps opened on Mac."
        case .unverified: "Couldn’t verify every app. Check the Mac."
        case .draftReady: "Draft received on Mac. Check the Mac for review status."
        }
    }

    private func reset() {
        operation?.cancel()
        operation = nil
        owner = nil
        request = nil
        draft = ""
        #if DEBUG && os(macOS)
        showReview = false
        #endif
        failure = nil
    }

    private func run(_ body: @escaping @MainActor (CKRecord.ID) async throws -> Void) {
        guard operation == nil else { return }
        operation = Task { @MainActor in
            defer { if !Task.isCancelled { operation = nil } }
            do {
                let account = try await WatchMacMailbox.account()
                try Task.checkCancellation()
                if let owner, owner != account { reset(); dismiss(); return }
                owner = account
                try await body(account)
                try Task.checkCancellation()
                failure = nil
            } catch {
                guard !Task.isCancelled else { return }
                request = nil
                #if os(iOS)
                failure = "Check iCloud and the Max account link in Thoughts, then refresh. Linking also syncs your thoughts."
                #else
                failure = "Couldn’t confirm the latest request. Refresh before retrying. Check iCloud on both devices."
                #endif
            }
        }
    }

    private func refresh() {
        run { account in
            let value = try await WatchMacMailbox.read(owner: account)
            try Task.checkCancellation()
            #if os(watchOS)
            if let previous = request, let value, previous.id == value.id, previous.phase != value.phase {
                WKInterfaceDevice.current().play(.notification)
            }
            #elseif os(iOS)
            if let value, value != request { showStatus(value) }
            #endif
            request = value
        }
    }

    private func change(_ reviewed: WatchMacRequest, to phase: WatchMacRequest.Phase) {
        run { account in
            let changed = try await WatchMacMailbox.update(reviewed, to: phase, owner: account)
            try Task.checkCancellation()
            request = changed
            #if os(iOS)
            showStatus(changed)
            #endif
        }
    }

    #if os(iOS)
    private func showStatus(_ item: WatchMacRequest) {
        LiveActivityService.shared.showReceipt(.init(kind: .device, line1: "Mac request",
            line2: status(item.phase), iconName: "laptopcomputer"))
    }
    #endif

    #if !os(macOS)
    private func makeRequest() -> WatchMacRequest? {
        try? WatchMacRequest(action: action, draft: action == .codexDraft ? draft : "", now: Date())
    }
    #else
    private func approve(_ reviewed: WatchMacRequest, account: CKRecord.ID) async throws {
        let claimed = try await WatchMacMailbox.update(reviewed, to: .claimed, owner: account)
        try Task.checkCancellation()
        guard Date() < claimed.deadline else { throw WatchMacRequest.Change.expired }
        request = claimed
        let result: WatchMacRequest.Phase
        switch reviewed.action {
        case .codexDraft:
            draft = reviewed.draft
            result = .draftReady
        case .plan, .write:
            let ids = reviewed.action == .plan ? ["com.apple.iCal", "com.apple.reminders"] : ["com.apple.TextEdit"]
            var verified = true
            for id in ids {
                try Task.checkCancellation()
                guard Date() < claimed.deadline, await launchAppleApp(id) else { verified = false; break }
            }
            result = verified ? .opened : .unverified
        }
        try Task.checkCancellation()
        let receipt = try await WatchMacMailbox.update(claimed, to: result, owner: account)
        try Task.checkCancellation()
        request = receipt
    }

    private func launchAppleApp(_ id: String) async -> Bool {
        let workspace = NSWorkspace.shared
        guard let url = workspace.urlForApplication(withBundleIdentifier: id)?.resolvingSymlinksInPath(),
              url.path.hasPrefix("/System/Applications/"), Bundle(url: url)?.bundleIdentifier == id else { return false }
        let config = NSWorkspace.OpenConfiguration()
        config.allowsRunningApplicationSubstitution = false
        guard let app = try? await workspace.openApplication(at: url, configuration: config) else { return false }
        return app.bundleIdentifier == id && app.bundleURL?.resolvingSymlinksInPath() == url && !app.isTerminated
    }
    #endif
}
#endif
