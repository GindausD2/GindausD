import SwiftUI
import CloudKit
import Combine

@main
@MainActor
struct MaxMacApp: App {
    @StateObject private var guidance = MacLiveGuidance()
    @StateObject private var thoughts = ThoughtStore()
    @AppStorage("max.shareMacPresence") private var shareMacStatus = false
    @State private var showRequests = false
    @State private var showBrain = false
    @State private var showMeeting = false
    @State private var showWindowText = false

    var body: some Scene {
        WindowGroup("Max", id: "max-main") {
            ThoughtsView(store: thoughts, scope: "device")
                .tint(Color(red: 0.23, green: 0.52, blue: 0.68))
                .frame(minWidth: 340, minHeight: 410)
                .onOpenURL { MacRecordingActivity.handle($0) }
                .task { await MacRecordingActivity.dismissOrphanedActivities() }
                .task(id: shareMacStatus) {
                    guard shareMacStatus else { return }
                    await MacPresence.reportWhileEnabled()
                }
                .onReceive(NotificationCenter.default.publisher(for: .CKAccountChanged)) { _ in
                    shareMacStatus = false
                }
                .toolbar {
                    Toggle("Share Mac activity time with iPhone",
                           isOn: $shareMacStatus)
                        .help("Share only the time Max was active via your linked private iCloud account while this window is open.")
                    Button("Device requests", systemImage: "laptopcomputer.and.iphone") { showRequests = true }
                    Button("Max Brain", systemImage: "brain") { showBrain = true }
                    Button("Read a window", systemImage: "text.viewfinder") { showWindowText = true }
                    if #available(macOS 26.0, *) {
                        Button("Meeting Notes", systemImage: "waveform") { showMeeting = true }
                    }
                }
                .sheet(isPresented: $showRequests) { WatchMacRequestView() }
                .sheet(isPresented: $showBrain) { BrainPeerView(localInputs: { try thoughts.brainInputs(owner: $0) }) }
                .sheet(isPresented: $showWindowText) { WindowTextView(guidance: guidance) }
                .sheet(isPresented: $showMeeting) {
                    if #available(macOS 26.0, *) {
                        MeetingCaptureView(store: thoughts, scope: "device")
                    }
                }
        }

        MenuBarExtra("Max", systemImage: "cursorarrow.rays") {
            MacLiveGuidancePanel(guidance: guidance)
        }
        .menuBarExtraStyle(.window)
    }
}
