import BackgroundTasks
import CloudKit
import Combine
import SwiftUI
import UIKit
import UserNotifications
#if DEBUG && targetEnvironment(simulator)
import ActivityKit
#endif

// ── Required Info.plist keys (add these in Xcode → target → Info) ─────────────
//
//  NSSupportsLiveActivities              → YES
//  NSSupportsLiveActivitiesFrequentUpdates → YES
//
//  BGTaskSchedulerPermittedIdentifiers   → Array
//      Item 0 → com.max.ai.liveactivity.refresh
//
//  UIBackgroundModes                     → Array
//      Item 0 → fetch
//      Item 1 → processing
//
// ─────────────────────────────────────────────────────────────────────────────

private let kLiveActivityRefreshID = "com.max.ai.liveactivity.refresh"
private let kRefreshInterval: TimeInterval = 4 * 3600 // 4 hours

@main
struct MaxApp: App {
    @StateObject private var authService = AuthService.shared
    @AppStorage("max.appearance") private var appearance: String = "system"
    @Environment(\.scenePhase) private var scenePhase
    #if DEBUG && targetEnvironment(simulator)
    @State private var islandFixtureState = "waiting"
    #endif

    init() {
        configureAppearance()
        #if DEBUG && targetEnvironment(simulator)
        if isCapturingDuoScreenshots { return }
        // Let the notification integration test request provisional access on
        // disposable simulators without competing with the launch alert.
        if ProcessInfo.processInfo.environment["SIMULATOR_DEVICE_NAME"]?.hasPrefix("MaxIslandTest-") == true,
           ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil { return }
        #endif
        requestNotificationPermission()
    }

    var body: some Scene {
        WindowGroup {
            contentView
                .environmentObject(authService)
                .background(WindowAppearance(style: interfaceStyle)
                    .allowsHitTesting(false).accessibilityHidden(true))
                .task(id: scenePhase == .active ? authService.currentUser?.id : nil) {
                    guard scenePhase == .active, let user = authService.currentUser, !authService.isDemoExpired else { return }
                    let service = LiveActivityService.shared
                    while !Task.isCancelled, authService.currentUser?.id == user.id {
                        service.refreshFollowUps()
                        await BrainHost.refresh(scope: StorageService.shared.accountScope)
                        await service.refreshMac()
                        do { try await Task.sleep(for: .seconds(90)) } catch { return }
                    }
                }
                .task(id: scenePhase) {
                    if scenePhase == .active { await BrainDeviceSync.retryRemovals() }
                }
                .onReceive(NotificationCenter.default.publisher(for: .CKAccountChanged)) { _ in
                    Task { await BrainDeviceSync.retryRemovals() }
                    LiveActivityService.shared.clearMac()
                }
                // Handle widget deep link: maxapp://listen
                .onOpenURL { url in
                    if url.scheme == "https" {
                        if let destination = LiveActivityService.shared.activeHandoff(matching: url) {
                            UIApplication.shared.open(destination)
                        }
                        return
                    }
                    guard url.scheme == "maxapp" else { return }
                    switch url.host {
                    case "island": MaxShortcutRequest.enqueue(.island)
                    case "listen":
                        MaxShortcutRequest.enqueue(url.query == "source=island" ? .islandTalk : .voice)
                    case "brain":
                        if let id = UUID(uuidString: url.lastPathComponent) { MaxShortcutRequest.enqueue(.brain(id)) }
                    case "island-reply":
                        if let id = UUID(uuidString: url.lastPathComponent) { MaxShortcutRequest.enqueue(.reply(id)) }
                    case "type":
                        MaxShortcutRequest.enqueue(.type)
                    case "inbox": MaxShortcutRequest.enqueue(.inbox)
                    case "email-review":
                        if let id = UUID(uuidString: url.lastPathComponent) { MaxShortcutRequest.enqueue(.email(id)) }
                    case "day": MaxShortcutRequest.enqueue(.day)
                    case "commitments": MaxShortcutRequest.enqueue(.commitments)
                    case "call":
                        if let id = UUID(uuidString: url.lastPathComponent) { MaxShortcutRequest.enqueue(.call(id)) }
                    case "reminders":
                        UserDefaults.standard.set(true, forKey: "max.pendingReminders")
                        NotificationCenter.default.post(name: .maxOpenReminders, object: nil)
                    case "thought":
                        MaxShortcutRequest.enqueue(.saveThought)
                    case "camera":
                        MaxShortcutRequest.enqueue(.camera)
                    case "briefing":
                        UserDefaults.standard.set(true, forKey: "max.pendingBriefing")
                        NotificationCenter.default.post(name: .maxStartBriefing, object: nil)
                    case "quick":
                        UserDefaults.standard.set("Help me plan the next hour.", forKey: "max.pendingQuickReply")
                        NotificationCenter.default.post(name: .maxQuickReply, object: "Help me plan the next hour.")
                    default: break
                    }
                }
                // Start / stop the persistent Dynamic Island session when auth changes
                .onChange(of: authService.currentUser) { _, user in
                    if user != nil && !authService.isDemoExpired {
                        LiveActivityService.shared.startPersistentSession()
                        scheduleBackgroundRefresh()
                        BriefingService.shared.rescheduleIfNeeded()
                    } else {
                        LiveActivityService.shared.stopPersistentSession()
                        BriefingService.shared.cancel()
                    }
                }
                // Re-schedule background refresh whenever the app moves to background
                .onChange(of: scenePhase) { _, phase in
                    if phase == .background && authService.currentUser != nil {
                        scheduleBackgroundRefresh()
                    }
                    // When app becomes active, ensure the session is alive + refresh emails
                    if phase == .active { IslandVoiceTurn.shared.appDidBecomeActive() }
                    if phase == .active && authService.currentUser != nil {
                        authService.expireDemoIfNeeded()
                        Task { await StoreKitService.shared.refreshEntitlements() }
                        if !authService.isDemoExpired {
                            LiveActivityService.shared.startPersistentSession()
                            Task { await EmailMonitorService.shared.checkAndNotify() }
                        }
                    }
                }
        }
        // ── Background task: refresh staleDate + check emails every ~4 hours
        .backgroundTask(.appRefresh(kLiveActivityRefreshID)) {
            await LiveActivityService.shared.refreshStaleDate()
            await BrainHost.refresh(scope: StorageService.shared.accountScope)
            await EmailMonitorService.shared.checkAndNotify()
            scheduleBackgroundRefresh()
        }
    }

    // MARK: - Helpers

    @ViewBuilder
    private var contentView: some View {
        #if DEBUG && targetEnvironment(simulator)
        if isCapturingDuoScreenshots {
            HomeView()
                .overlay(alignment: .bottom) {
                    if ProcessInfo.processInfo.arguments.contains("--island-ui-test") {
                        Text("ActivityKit fixture · " + islandFixtureState)
                            .padding().background(.regularMaterial, in: Capsule())
                            .accessibilityIdentifier("max-island-activity-state")
                    }
                }
                .task(id: scenePhase) {
                    // A cold simulator may deliver onAppear while still inactive.
                    // Wait for the foreground before making an ActivityKit request.
                    guard scenePhase == .active else { return }
                    let activity = LiveActivityService.shared
                    guard ProcessInfo.processInfo.arguments.contains("--duo-island-screenshot") else {
                        activity.stopPersistentSession()
                        return
                    }
                    let marker = URL.cachesDirectory.appendingPathComponent("max-duo-activity-state")
                    let result = activity.startPersistentSession()
                    if activity.hasActiveIsland {
                        await activity.showIslandTurn(.listening, level: 7, clearCard: true)
                    }
                    // Read back the delivered payload. A request alone, a stale activity
                    // or a still-idle activity doesn't prove the listening turn reached iOS.
                    var status = "unconfirmed: " + String(describing: result)
                    for _ in 0..<50 {
                        guard !Task.isCancelled else { return }
                        let delivered = Activity<MaxActivityAttributes>.activities.contains { item in
                            let state = item.content.state
                            return item.activityState == .active && state.phase == .listening
                                && state.audioLevel == 7 && state.isVoiceSession == true
                                && !state.hasSnippet && !state.hasCard
                        }
                        if delivered {
                            status = "active:listening"
                            break
                        }
                        try? await Task.sleep(for: .milliseconds(200))
                    }
                    guard !Task.isCancelled else { return }
                    islandFixtureState = status
                    try? Data(status.utf8).write(to: marker, options: .atomic)
                }
        } else {
            RootView()
        }
        #else
        RootView()
        #endif
    }

    #if DEBUG && targetEnvironment(simulator)
    private var isCapturingDuoScreenshots: Bool {
        let arguments = ProcessInfo.processInfo.arguments
        return arguments.contains("--duo-home-screenshot") || arguments.contains("--duo-island-screenshot")
    }
    #endif

    private var interfaceStyle: UIUserInterfaceStyle {
        switch appearance {
        case "light": return .light
        case "dark":  return .dark
        default:      return .unspecified
        }
    }

    private func configureAppearance() {
        let navAppearance = UINavigationBarAppearance()
        navAppearance.configureWithTransparentBackground()
        navAppearance.shadowColor = .clear
        UINavigationBar.appearance().standardAppearance   = navAppearance
        UINavigationBar.appearance().scrollEdgeAppearance = navAppearance
    }

    private func requestNotificationPermission() {
        let center = UNUserNotificationCenter.current()
        center.delegate = NotificationDelegate.shared
        center.setNotificationCategories([ReminderNotifications.actionCategory])
        center.requestAuthorization(options: [.alert, .sound, .badge]) { _, _ in }
    }
}

// Update the window trait so an already-presented sheet changes along with its parent.
private struct WindowAppearance: UIViewRepresentable {
    var style: UIUserInterfaceStyle

    func makeUIView(context: Context) -> AppearanceView { AppearanceView() }

    func updateUIView(_ view: AppearanceView, context: Context) {
        view.style = style
        view.applyStyle()
    }

    final class AppearanceView: UIView {
        var style: UIUserInterfaceStyle = .unspecified

        override func didMoveToWindow() {
            super.didMoveToWindow()
            applyStyle()
        }

        func applyStyle() {
            guard let window, window.overrideUserInterfaceStyle != style else { return }
            window.overrideUserInterfaceStyle = style
        }
    }
}

// MARK: - Foreground notification display

final class NotificationDelegate: NSObject, UNUserNotificationCenterDelegate {
    static let shared = NotificationDelegate()

    func userNotificationCenter(_ center: UNUserNotificationCenter,
                                willPresent notification: UNNotification,
                                withCompletionHandler handler: @escaping (UNNotificationPresentationOptions) -> Void) {
        handler([.banner, .sound, .badge])
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter,
                                didReceive response: UNNotificationResponse,
                                withCompletionHandler handler: @escaping () -> Void) {
        let request = response.notification.request
        let userInfo = request.content.userInfo
        let action = response.actionIdentifier
        if request.content.categoryIdentifier == ReminderNotifications.category,
           action == ReminderNotifications.done || action == ReminderNotifications.snooze,
           let scope = userInfo[ReminderNotifications.scopeKey] as? String {
            let id = request.identifier
            let scheduledTime = userInfo["max.reminder.time"] as? Double
            Task { @MainActor in
                await ReminderNotifications.handle(action: action, id: id, scope: scope, scheduledTime: scheduledTime)
                handler()
            }
            return
        }
        if userInfo[BriefingService.userInfoTypeKey] as? String == BriefingService.briefingTypeValue {
            // Post to main thread so HomeView's onReceive picks it up
            DispatchQueue.main.async {
                UserDefaults.standard.set(true, forKey: "max.pendingBriefing")
                NotificationCenter.default.post(name: .maxStartBriefing, object: nil)
            }
        }
        handler()
    }
}

// MARK: - Background refresh scheduling

/// Schedules the next BGAppRefreshTask ~4 hours from now.
/// Must be called each time to keep the chain going.
func scheduleBackgroundRefresh() {
    let request = BGAppRefreshTaskRequest(identifier: kLiveActivityRefreshID)
    request.earliestBeginDate = Date(timeIntervalSinceNow: kRefreshInterval)
    try? BGTaskScheduler.shared.submit(request)
}

// MARK: - Root View (Auth + Subscription Gate)

struct RootView: View {
    @EnvironmentObject private var authService: AuthService
    @StateObject private var store = StoreKitService.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var brandNamespace

    private enum Stage: Equatable { case opening, entry, upgrade, home }

    private var stage: Stage {
        if authService.isRestoringSession { return .opening }
        if authService.currentUser?.isDemo == true && (authService.isDemoExpired || authService.isUpgradingDemo) { return .upgrade }
        return showHome ? .home : .entry
    }

    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { _ in
            ZStack {
                switch stage {
                case .opening:
                    MaxBrandOpeningView()
                        .transition(.opacity)
                case .upgrade:
                    DemoUpgradeView()
                        .transition(.opacity)
                case .home:
                    HomeView()
                        .id(authService.currentUser?.storageScope ?? "signed-out")
                        .transition(.opacity)
                case .entry:
                    // Apple sign-in and subscription/demo access remain gated.
                    WelcomeView()
                        .transition(.opacity)
                }
            }
            .environment(\.maxBrandNamespace, brandNamespace)
            .animation(reduceMotion ? .easeOut(duration: 0.15) : .spring(response: 0.72, dampingFraction: 0.9), value: stage)
        }
    }

    private var showHome: Bool {
        !authService.isDemoExpired && authService.currentUser?.allowsAccess(hasSubscription: store.isSubscribed, at: Date()) == true
    }
}

extension Notification.Name {
    static let maxOpenReminders = Notification.Name("max.open.reminders")
}
