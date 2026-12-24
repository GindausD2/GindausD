import ActivityKit
import AppIntents
import SwiftUI
import UIKit

/// Shortcuts setup and a clearly labelled preview of Max's Live Activity controls.
struct IslandOverviewView: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var island = LiveActivityService.shared
    @State private var showVoiceText = LiveActivityService.showsVoiceText
    @State private var activitiesEnabled = ActivityAuthorizationInfo().areActivitiesEnabled
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        ZStack {
            CompanionCanvas()
            VStack(spacing: 0) {
                CompanionSheetHeader(title: "Dynamic Island", onClose: { dismiss() })
                ScrollView {
                    VStack(spacing: 26) {
                        VStack(spacing: 12) {
                            Text("A little closer to your day.").font(.title2.weight(.semibold))
                                .multilineTextAlignment(.center)
                            Text("Ask a quick question without leaving the app you’re using.")
                                .font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
                        }
                        VStack(spacing: 14) {
                            VStack(alignment: .leading, spacing: 8) {
                                HStack {
                                    MaxLogoView(width: 22)
                                    Spacer()
                                    Text("Ready").font(.caption.weight(.semibold)).foregroundStyle(Color(hex: "#BCEFFF"))
                                }
                                HStack {
                                    Text("Tap Max to speak").font(.headline.bold())
                                    Spacer()
                                    Text("Type").font(.subheadline.weight(.medium)).foregroundStyle(Color(hex: "#BCEFFF"))
                                }
                            }
                            .padding(.horizontal, 21).padding(.vertical, 17).foregroundStyle(.white)
                            .background(Color.black, in: RoundedRectangle(cornerRadius: 31, style: .continuous))
                            .accessibilityElement(children: .ignore)
                            .accessibilityLabel("Example of Max when ready to listen")
                            Text("Preview").font(.caption).foregroundStyle(.secondary)
                        }
                        VStack(alignment: .leading, spacing: 10) {
                            Toggle("Show MacBook connection", isOn: Binding(get: { island.macEnabled },
                                set: { island.setMacEnabled($0) }))
                            Text(island.macStatus).font(.subheadline.weight(.medium))
                            Text("Use Sync with iCloud in Thoughts to link this Max account. On your Mac, open Max and turn on Share Mac activity time with iPhone. The connection label expires three minutes after the last check-in.")
                                .font(.caption).foregroundStyle(.secondary)
                        }.padding(18).glassCard(cornerRadius: 28)
                        shortcutSetup
                        VStack(spacing: 0) {
                            islandRow("Ask Max", icon: "mic", detail: "Hold the Island, tap Max, then speak. Max replies when you finish. Tap the logo again to stop listening.")
                            Toggle("Show voice text on Live Activities", isOn: $showVoiceText)
                                .padding(18)
                                .onChange(of: showVoiceText) { _, value in LiveActivityService.showsVoiceText = value }
                            Text("Show transcripts, replies, reminders and recap titles on the Island and Lock Screen for this account. Email drafts show only field completion. Tap Review to edit and send in Mail.")
                                .font(.caption).foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding([.horizontal, .bottom], 18)
                        }.glassCard(cornerRadius: 28)
                        VStack(spacing: 14) {
                            Label(activitiesEnabled ? "Live Activities are available" : "Live Activities are turned off", systemImage: activitiesEnabled ? "checkmark.circle" : "info.circle")
                                .font(.subheadline.weight(.medium))
                            Button("iPhone settings") {
                                if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
                            }.buttonStyle(GlassPillButtonStyle())
                            Text("iOS controls when a Live Activity ends. Use the shortcut to start again. Tap the compact Island to speak or open the current task. On iPhone Duo, look along the right edge of the outer display. You can also use the Lock Screen or open Max and tap Talk.")
                                .font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
                        }
                    }.padding(.horizontal, 22).padding(.vertical, 24)
                }
            }
        }
        .onChange(of: scenePhase) { _, phase in if phase == .active { activitiesEnabled = ActivityAuthorizationInfo().areActivitiesEnabled } }
        .presentationCornerRadius(34).presentationDragIndicator(.hidden)
    }

    private var shortcutSetup: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("Connect with Shortcuts").font(.headline)
            setupStep("1", title: "Open Shortcuts", detail: "Tap the button below and choose Activate Max. Allow microphone and speech access in Max first.")
            setupStep("2", title: "Set your Action Button", detail: "Return to iPhone Settings, select Action Button, swipe to Shortcut and choose Activate Max. Enable Live Activities and review AI privacy first.")
            setupStep("3", title: "Talk to Max", detail: "Press and hold the Action Button, or hold the Dynamic Island and tap the Max logo. Ask a question or request an action. Unlock if asked.")
            ShortcutsLink()
                .shortcutsLinkStyle(.automaticOutline)
                .frame(maxWidth: .infinity)
            Button {
                if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
            } label: {
                Label("Open Settings", systemImage: "gear")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(GlassPillButtonStyle())
            Text("iOS does not let Max open the Action Button settings page directly. From Settings, return to the main Settings list and select Action Button. On iPhones without one, use Shortcuts or the expanded island.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassCard(cornerRadius: 28)
    }

    private func setupStep(_ number: String, title: String, detail: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Text(number).font(.caption.weight(.semibold))
                .frame(width: 28, height: 28)
                .background(Color(hex: "#BCE8F5").opacity(0.3), in: Circle())
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.subheadline.weight(.medium))
                Text(detail).font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func islandRow(_ title: String, icon: String, detail: String) -> some View {
        HStack(spacing: 16) {
            Image(systemName: icon).font(.title3).frame(width: 24)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.subheadline.weight(.medium))
                Text(detail).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
        }.padding(18)
    }
}
