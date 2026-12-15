import SwiftUI

@main
struct MaxMacApp: App {
    @StateObject private var thoughts = ThoughtStore()
    @State private var showMeeting = false
    @State private var showWindowText = false

    var body: some Scene {
        WindowGroup("Max") {
            ThoughtsView(store: thoughts, scope: "device")
                .tint(Color(red: 0.23, green: 0.52, blue: 0.68))
                .frame(minWidth: 340, minHeight: 410)
                .onOpenURL { MacRecordingActivity.handle($0) }
                .task { await MacRecordingActivity.dismissOrphanedActivities() }
                .toolbar {
                    Button("Read a window", systemImage: "text.viewfinder") { showWindowText = true }
                    if #available(macOS 26.0, *) {
                        Button("Meeting Notes", systemImage: "waveform") { showMeeting = true }
                    }
                }
                .sheet(isPresented: $showWindowText) { WindowTextView() }
                .sheet(isPresented: $showMeeting) {
                    if #available(macOS 26.0, *) {
                        MeetingCaptureView(store: thoughts, scope: "device")
                    }
                }
        }
    }
}
