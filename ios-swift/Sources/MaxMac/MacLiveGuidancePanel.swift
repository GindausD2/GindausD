import AppKit
import SwiftUI

@MainActor
struct MacLiveGuidancePanel: View {
    @Environment(\.openWindow) private var openWindow
    @ObservedObject var guidance: MacLiveGuidance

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

            Picker("Mode", selection: Binding(get: { guidance.mode }, set: guidance.setMode)) {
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
                    approvalView(approval)
                } else {
                    ForEach(MacLiveGuidance.BuiltInApp.allCases) { app in
                        Button("Open \(app.rawValue)") { guidance.prepareLaunch(app) }
                            .disabled(guidance.canStop)
                    }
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

    private func approvalView(_ approval: MacLiveGuidance.LaunchApproval) -> some View {
        let panel = VStack(alignment: .leading, spacing: 8) {
            Text("Open \(approval.app.rawValue) on this Mac?")
                .font(.callout.weight(.semibold))
            HStack {
                Button("Cancel") { guidance.stop() }
                Button("Allow") { guidance.approveLaunch(approval.id) }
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
