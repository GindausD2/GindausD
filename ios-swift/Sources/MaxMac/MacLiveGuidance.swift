import AppKit
import ApplicationServices
import SwiftUI

@MainActor
final class MacLiveGuidance: ObservableObject {
    enum Mode: String, CaseIterable, Identifiable {
        case guide = "Guide"
        case execute = "Execute"
        var id: Self { self }
    }

    enum BuiltInApp: String, CaseIterable, Identifiable {
        case calculator = "Calculator"
        case textEdit = "TextEdit"
        var id: Self { self }
        var bundleID: String {
            switch self {
            case .calculator: "com.apple.calculator"
            case .textEdit: "com.apple.TextEdit"
            }
        }
    }

    struct LaunchApproval: Identifiable {
        let id = UUID()
        let app: BuiltInApp
        let url: URL
    }

    enum Phase: Equatable {
        case idle
        case choosingPoint
        case pointing
        case awaitingApproval
        case launching
        case complete
        case failed

        var cursorStyle: MacCursorMark.Style {
            switch self {
            case .choosingPoint, .launching: .selecting
            case .pointing, .awaitingApproval: .pointing
            case .complete: .completed
            case .idle, .failed: .idle
            }
        }
    }

    @Published private(set) var mode = Mode.guide
    @Published private(set) var phase = Phase.idle
    @Published private(set) var status: String?
    @Published private(set) var approval: LaunchApproval?
    @Published private(set) var inputApproval: MacApprovedInput?
    @Published private(set) var accessibilityGranted = AXIsProcessTrusted()

    private let overlay = MacCursorOverlay()
    private var task: Task<Void, Never>?
    private var activity = UUID()

    var canStop: Bool {
        phase == .choosingPoint || phase == .pointing || phase == .awaitingApproval || phase == .launching
    }

    func setMode(_ selectedMode: Mode) {
        guard mode != selectedMode else { return }
        stop(showStatus: false)
        mode = selectedMode
    }

    func refreshPermissions() {
        accessibilityGranted = AXIsProcessTrusted()
    }

    func requestAccessibility() {
        let prompt = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        AXIsProcessTrustedWithOptions([prompt: true] as CFDictionary)
        refreshPermissions()
        if !accessibilityGranted {
            status = "Allow Max in System Settings → Privacy & Security → Accessibility to highlight controls."
        }
    }

    func choosePoint() {
        guard mode == .guide, !canStop else { return }
        stop(showStatus: false)
        refreshPermissions()
        let id = activity
        phase = .choosingPoint
        status = "Move your mouse over the target. Max will point there in 3 seconds."

        task = Task { [weak self] in
            guard let self else { return }
            do {
                try await Task.sleep(for: .seconds(3))
                guard self.activity == id, let primary = NSScreen.screens.first else { return }
                let point = NSEvent.mouseLocation
                let primaryTop = primary.frame.maxY
                let control: CGRect?
                if self.accessibilityGranted {
                    control = await Task.detached(priority: .userInitiated) {
                        MacAccessibilityBounds.control(at: point, primaryTop: primaryTop)
                    }.value
                } else {
                    control = nil
                }
                guard self.activity == id, !Task.isCancelled else { return }
                let screen = NSScreen.screens.first { $0.frame.contains(point) }
                guard let screen else {
                    self.finish(.failed, "Max couldn’t find the selected display.")
                    return
                }
                let outline = control?.intersection(screen.frame)
                let target = outline.flatMap { $0.contains(point) ? $0 : nil }
                let start = CGPoint(x: point.x + (point.x + 45 < screen.frame.maxX ? 32 : -32),
                                    y: point.y + (point.y + 38 < screen.frame.maxY ? 24 : -24))
                self.overlay.show(at: point, from: start, control: target, style: .pointing)
                self.phase = .pointing
                self.status = target == nil ? "Pointing at the selected spot." : "Pointing at the highlighted control."
                try await Task.sleep(for: .seconds(6))
                guard self.activity == id else { return }
                self.finish(.idle, nil)
            } catch {
                // Stop and mode changes own cancellation and clear the overlay.
            }
        }
    }

    func prepareLaunch(_ app: BuiltInApp) {
        guard mode == .execute, !canStop else { return }
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: app.bundleID),
              Bundle(url: url)?.bundleIdentifier == app.bundleID else {
            finish(.failed, "\(app.rawValue) is unavailable on this Mac.")
            return
        }
        approval = LaunchApproval(app: app, url: url)
        phase = .awaitingApproval
        status = nil
    }

    func approveLaunch(_ id: UUID) {
        guard mode == .execute, phase == .awaitingApproval, let approval, approval.id == id else { return }
        self.approval = nil
        let activityID = activity
        phase = .launching
        status = "Opening \(approval.app.rawValue)…"
        task = Task { [weak self] in
            guard let self else { return }
            do {
                try Task.checkCancellation()
                guard Bundle(url: approval.url)?.bundleIdentifier == approval.app.bundleID else {
                    self.finish(.failed, "The selected application changed. Choose it again.")
                    return
                }
                let configuration = NSWorkspace.OpenConfiguration()
                configuration.activates = true
                let running = try await NSWorkspace.shared.openApplication(at: approval.url, configuration: configuration)
                guard self.activity == activityID, !Task.isCancelled else { return }

                let deadline = ContinuousClock.now + .seconds(4)
                while !running.isFinishedLaunching, !running.isTerminated, ContinuousClock.now < deadline {
                    try await Task.sleep(for: .milliseconds(100))
                }
                guard self.activity == activityID, !Task.isCancelled else { return }
                if running.bundleIdentifier == approval.app.bundleID, running.isFinishedLaunching, !running.isTerminated {
                    self.finish(.complete, "\(approval.app.rawValue) is running.")
                } else {
                    self.finish(.failed, "Max couldn’t verify that \(approval.app.rawValue) launched.")
                }
            } catch {
                guard self.activity == activityID, !Task.isCancelled else { return }
                self.finish(.failed, "macOS couldn’t open \(approval.app.rawValue).")
            }
        }
    }

    func prepareInput(_ operation: MacApprovedInput.Operation) {
        guard mode == .execute, !canStop else { return }
        refreshPermissions()
        if !accessibilityGranted { requestAccessibility() }
        guard accessibilityGranted else { return }
        let id = activity
        phase = .choosingPoint
        status = "Move your pointer over the target in the next 3 seconds."
        task = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(3)) } catch { return }
            guard let self, self.activity == id, let primary = NSScreen.screens.first else { return }
            let point = NSEvent.mouseLocation
            guard let input = MacApprovedInput.select(operation, at: point, primaryTop: primary.frame.maxY) else {
                self.finish(.failed, operation.selectionError)
                return
            }
            self.inputApproval = input
            self.phase = .awaitingApproval
            self.status = nil
            self.overlay.show(at: point, from: point, control: nil, style: .pointing)
        }
    }

    func approveInput(_ id: UUID) {
        guard mode == .execute, phase == .awaitingApproval,
              let inputApproval, inputApproval.id == id else { return }
        self.inputApproval = nil
        let result = inputApproval.perform()
        finish(result.verified ? .complete : .failed, result.message)
    }

    func stop(showStatus: Bool = true) {
        let handedOff = phase == .launching
        activity = UUID()
        task?.cancel()
        let feedback = handedOff ? "Max stopped tracking the launch. macOS may still open the app." : "Stopped."
        finish(.idle, showStatus ? feedback : nil)
    }

    func displayConfigurationDidChange() {
        if phase == .choosingPoint || phase == .pointing || inputApproval != nil {
            stop(showStatus: false)
        }
    }

    private func finish(_ phase: Phase, _ status: String?) {
        task = nil
        approval = nil
        inputApproval = nil
        overlay.hide()
        self.phase = phase
        self.status = status
    }
}

enum MacAccessibilityBounds {
    // The AX role is a string. Some SDKs expose link elements without a kAXLinkRole constant.
    private static let linkRole = "AXLink"

    static func hit(at point: CGPoint, primaryTop: CGFloat) -> AXUIElement? {
        let system = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(system, 0.2)
        var hit: AXUIElement?
        let result = AXUIElementCopyElementAtPosition(system, Float(point.x), Float(primaryTop - point.y), &hit)
        guard result == .success, let hit else { return nil }
        AXUIElementSetMessagingTimeout(hit, 0.2)
        return hit
    }

    static func control(at point: CGPoint, primaryTop: CGFloat) -> CGRect? {
        guard let hit = hit(at: point, primaryTop: primaryTop) else { return nil }
        var pid: pid_t = 0
        guard AXUIElementGetPid(hit, &pid) == .success,
              pid != ProcessInfo.processInfo.processIdentifier,
              let role = value(hit, kAXRoleAttribute) as? String,
              [kAXButtonRole, kAXCheckBoxRole, kAXRadioButtonRole, kAXTextFieldRole,
               kAXPopUpButtonRole, kAXMenuItemRole, kAXSliderRole, linkRole].contains(role),
              let position = axValue(hit, kAXPositionAttribute, type: .cgPoint),
              let size = axValue(hit, kAXSizeAttribute, type: .cgSize) else { return nil }

        var topLeft = CGPoint.zero
        var dimensions = CGSize.zero
        guard AXValueGetValue(position, .cgPoint, &topLeft), AXValueGetValue(size, .cgSize, &dimensions),
              topLeft.x.isFinite, topLeft.y.isFinite, dimensions.width.isFinite, dimensions.height.isFinite,
              dimensions.width > 0, dimensions.height > 0 else { return nil }
        return CursorGeometry.appKitRect(accessibility: CGRect(origin: topLeft, size: dimensions),
                                         primaryDisplayTop: primaryTop)
    }

    static func value(_ element: AXUIElement, _ attribute: String) -> CFTypeRef? {
        var result: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &result) == .success else { return nil }
        return result
    }

    static func axValue(_ element: AXUIElement, _ attribute: String, type: AXValueType) -> AXValue? {
        guard let result = value(element, attribute), CFGetTypeID(result) == AXValueGetTypeID() else { return nil }
        let native = result as! AXValue
        return AXValueGetType(native) == type ? native : nil
    }
}
