import AppKit
import SwiftUI

@MainActor
struct MacLiveGuidancePanel: View {
    @Environment(\.openWindow) private var openWindow
    @ObservedObject var guidance: MacLiveGuidance
    @State private var textToInsert = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 6) {
                MacCursorMark(style: guidance.phase.cursorStyle)
                    .accessibilityHidden(true)
                Text("Max").font(.headline)
                Spacer()
                Button("Open Max", systemImage: "macwindow") {
                    openWindow(id: "max-main")
                    NSApp.activate(ignoringOtherApps: true)
                }
                .labelStyle(.iconOnly)
                .help("Open the Max window")
            }

            Picker("Mode", selection: Binding(get: { guidance.mode }, set: { guidance.setMode($0) })) {
                ForEach(MacLiveGuidance.Mode.allCases) { mode in
                    Text(mode.rawValue).tag(mode)
                }
            }
            .pickerStyle(.segmented)

            switch guidance.mode {
            case .guide:
                Button("Point in 3 Seconds", systemImage: "cursorarrow") { guidance.choosePoint() }
                    .disabled(guidance.canStop)
                if !guidance.accessibilityGranted {
                    Button("Allow Control Highlighting") { guidance.requestAccessibility() }
                        .font(.callout)
                }
            case .execute:
                if let approval = guidance.approval {
                    approvalView(title: "Open \(approval.app.rawValue) on this Mac?") { guidance.approveLaunch(approval.id) }
                } else if let approval = guidance.inputApproval {
                    approvalView(title: approval.title) { guidance.approveInput(approval.id) }
                    if case .insertText(let text) = approval.operation {
                        ScrollView { Text(text).textSelection(.enabled) }.frame(maxHeight: 100)
                    }
                } else {
                    ForEach(MacLiveGuidance.BuiltInApp.allCases) { app in
                        Button("Open \(app.rawValue)") { guidance.prepareLaunch(app) }
                            .disabled(guidance.canStop)
                    }
                    Divider()
                    Button("Choose Calculator Digit") { guidance.prepareInput(.calculatorDigit) }
                        .disabled(guidance.canStop)
                    TextField("Text to insert in TextEdit", text: $textToInsert, axis: .vertical)
                        .lineLimit(2...3)
                        .disabled(guidance.canStop)
                    Button("Choose TextEdit Target") { guidance.prepareInput(.insertText(textToInsert)) }
                        .disabled(guidance.canStop || textToInsert.isEmpty || textToInsert.utf16.count > 1000)
                }
            }

            if let status = guidance.status {
                Text(status)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .accessibilityAddTraits(.updatesFrequently)
            }

            Button("Stop", systemImage: "stop.circle") { guidance.stop() }
                .disabled(!guidance.canStop)
                .keyboardShortcut(.escape, modifiers: [])
        }
        .buttonStyle(.bordered)
        .padding(14)
        .frame(width: 290, alignment: .leading)
        .onAppear { guidance.refreshPermissions() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)) { _ in
            guidance.displayConfigurationDidChange()
        }
    }

    private func approvalView(title: String, allow: @escaping () -> Void) -> some View {
        let panel = VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.callout.weight(.semibold))
            HStack {
                Button("Cancel") { guidance.stop() }
                Button("Allow", action: allow)
                    .buttonStyle(.borderedProminent)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)

        return Group {
            if #available(macOS 26.0, *) {
                panel.glassEffect(.regular, in: RoundedRectangle(cornerRadius: 12))
            } else {
                panel.background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
            }
        }
    }
}
