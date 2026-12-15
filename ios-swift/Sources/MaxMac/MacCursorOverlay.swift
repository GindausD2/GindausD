import AppKit
import SwiftUI

@MainActor
final class MacCursorOverlay {
    private let marker = MacCursorOverlay.makePanel()
    private let outline = MacCursorOverlay.makePanel()

    private static func makePanel() -> NSPanel {
        let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.isExcludedFromWindowsMenu = true
        panel.animationBehavior = .none
        return panel
    }

    func show(at target: CGPoint, from start: CGPoint, control: CGRect?, style: MacCursorMark.Style) {
        let frame = CursorGeometry.cursorFrame(aimingAt: target)
        marker.contentView = NSHostingView(rootView: MacCursorMark(style: style).accessibilityHidden(true))

        if let control {
            outline.contentView = NSHostingView(rootView:
                RoundedRectangle(cornerRadius: 6)
                    .strokeBorder(MacCursorMark.glacier, lineWidth: 2)
                    .accessibilityHidden(true)
            )
            outline.setFrame(control.insetBy(dx: -3, dy: -3), display: true)
            outline.orderFrontRegardless()
        } else {
            outline.orderOut(nil)
        }

        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion || start == target {
            marker.setFrame(frame, display: true)
            marker.orderFrontRegardless()
        } else {
            marker.setFrame(CursorGeometry.cursorFrame(aimingAt: start), display: true)
            marker.orderFrontRegardless()
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.28
                marker.animator().setFrame(frame, display: true)
            }
        }
    }

    func hide() {
        marker.orderOut(nil)
        outline.orderOut(nil)
    }
}

struct MacCursorMark: View {
    enum Style {
        case idle, selecting, pointing, completed
    }

    static let glacier = Color(red: 0.41, green: 0.79, blue: 0.94)
    let style: Style
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 24, paused: reduceMotion || style == .pointing || style == .completed)) { context in
            let pulse = reduceMotion ? 0.5 : (sin(context.date.timeIntervalSinceReferenceDate * 4) + 1) / 2
            ZStack {
                if style == .selecting || style == .completed {
                    Circle()
                        .strokeBorder(Self.glacier.opacity(style == .completed ? 0.85 : 0.22 + pulse * 0.45), lineWidth: 1.2)
                        .frame(width: 26, height: 26)
                }
                MaxLogoView(width: 38)
                    .scaleEffect(style == .idle ? 0.95 + pulse * 0.05 : 1)
                // Draw the arrow into the ring. Its tip is the exact frame center.
                CursorPointer()
                    .fill(.white)
                    .overlay { CursorPointer().stroke(.black.opacity(0.85), lineWidth: 0.5) }
            }
        }
        .frame(width: CursorGeometry.size.width, height: CursorGeometry.size.height)
        .allowsHitTesting(false)
    }
}

private struct CursorPointer: Shape {
    func path(in rect: CGRect) -> Path {
        let pointer = Path { path in
            path.move(to: .zero)
            path.addLine(to: CGPoint(x: 8.5, y: 4))
            path.addLine(to: CGPoint(x: 4.7, y: 4.8))
            path.addLine(to: CGPoint(x: 6.2, y: 8.1))
            path.addLine(to: CGPoint(x: 4.6, y: 8.7))
            path.addLine(to: CGPoint(x: 3.1, y: 5.4))
            path.addLine(to: CGPoint(x: 0.9, y: 7.8))
            path.closeSubpath()
        }
        // Scale around the tip, then align it with the center of the glacier-blue ring.
        let placement = CGAffineTransform(translationX: rect.midX, y: rect.midY)
            .scaledBy(x: 0.55, y: 0.55)
        return pointer.applying(placement)
    }
}
