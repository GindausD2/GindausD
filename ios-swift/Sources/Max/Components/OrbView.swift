import SwiftUI

enum OrbState { case idle, listening, thinking, speaking }

enum MascotMood: String, CaseIterable, Sendable {
    case calm, warm, listening, curious, thinking, unsure, delighted, startled, sad, detached, angry

    // Conservative, local expression cues. Never treat this as a diagnosis of the user.
    static func reaction(to reply: String) -> Self {
        let text = reply.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("i'm sorry for your loss") || text.hasPrefix("i’m sorry for your loss") { return .sad }
        if text.hasPrefix("i'm not sure") || text.hasPrefix("i’m not sure") || text.hasPrefix("i don't know") { return .unsure }
        if text.hasPrefix("congratulations") || text.hasPrefix("that's wonderful") || text.hasPrefix("that’s wonderful") { return .delighted }
        if text.hasPrefix("that's unfair") || text.hasPrefix("that’s unfair") || text.hasPrefix("that's unacceptable") { return .angry }
        if text.hasPrefix("what a surprise") { return .startled }
        if text.hasPrefix("hello") || text.hasPrefix("good morning") || text.hasPrefix("hi!") { return .warm }
        if text.hasSuffix("?") { return .curious }
        return .calm
    }
}

/// Replaces the plain orb while retaining its existing API and touch footprint.
struct OrbView: View {
    var state: OrbState = .idle
    var size: CGFloat = 128
    var reaction: MascotMood? = nil
    var audioLevel: CGFloat = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase

    private var mood: MascotMood {
        switch state {
        case .idle: return reaction == .detached ? .detached : .calm
        case .listening: return .listening
        case .thinking: return .thinking
        case .speaking: return reaction ?? .warm
        }
    }

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: reduceMotion || scenePhase != .active || mood == .detached)) { context in
            MascotFrame(mood: mood, speaking: state == .speaking, audioLevel: audioLevel, size: size,
                        time: reduceMotion || scenePhase != .active ? 0 : context.date.timeIntervalSinceReferenceDate,
                        reduceMotion: reduceMotion || scenePhase != .active)
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.3), value: mood)
        .accessibilityHidden(true)
    }
}

private struct MascotFrame: View {
    let mood: MascotMood
    let speaking: Bool
    let audioLevel: CGFloat
    let size: CGFloat
    let time: TimeInterval
    let reduceMotion: Bool

    private func wave(_ speed: Double) -> CGFloat {
        reduceMotion ? 0 : CGFloat(sin(time * speed))
    }

    private var yaw: CGFloat {
        switch mood {
        case .curious: return 19 + wave(1.2) * 5
        case .thinking: return 14 + wave(0.8) * 9
        case .unsure: return wave(2) * 16
        case .listening: return wave(1.2) * 7
        default: return wave(0.65) * 4
        }
    }

    private var pitch: CGFloat {
        switch mood {
        case .thinking: return -15
        case .sad, .detached: return 13
        case .warm: return 5
        default: return 0
        }
    }

    private var tilt: CGFloat {
        switch mood {
        case .curious: return 10
        case .unsure: return wave(2) * 6
        case .angry: return wave(38) * 1.5
        default: return wave(0.9) * 1.5
        }
    }

    private var bounce: CGFloat {
        switch mood {
        case .delighted: return -abs(wave(3.5)) * size * 0.09
        case .startled: return -abs(wave(4)) * size * 0.05
        case .sad: return size * 0.045
        default: return wave(1.5) * size * 0.018
        }
    }

    private var stretch: CGFloat {
        if reduceMotion { return 0 }
        if mood == .startled { return 0.09 }
        if mood == .sad { return -0.045 }
        return (speaking || mood == .listening ? min(1, max(0, audioLevel)) * 0.075 : 0) + wave(1.5) * 0.012
    }

    private var blink: CGFloat {
        guard !reduceMotion else { return 1 }
        let cycle = time.truncatingRemainder(dividingBy: 5.7)
        return cycle > 5.42 ? max(0.08, CGFloat(abs(cycle - 5.56) / 0.14)) : 1
    }

    private var palette: [Color] {
        switch mood {
        case .angry: return [Color(hex: "#F9D6D7"), Color(hex: "#BD4056"), Color(hex: "#69172E"), Color(hex: "#F28D97")]
        case .sad, .detached: return [Color(hex: "#E1EDF5"), Color(hex: "#7896B4"), Color(hex: "#334D70"), Color(hex: "#B6D5E9")]
        case .thinking: return [Color(hex: "#E4F1FF"), Color(hex: "#6489C7"), Color(hex: "#234779"), Color(hex: "#A7DCFA")]
        default: return [Color(hex: "#E5F7FF"), Color(hex: "#619FDE"), Color(hex: "#164A88"), Color(hex: "#A5E6FA")]
        }
    }

    var body: some View {
        ZStack {
            Circle()
                .fill(RadialGradient(colors: [palette[1].opacity(0.17), .clear], center: .center, startRadius: size * 0.22, endRadius: size * 0.69))
            ZStack {
                Circle().fill(RadialGradient(colors: [palette[0], palette[1], palette[2]], center: UnitPoint(x: 0.30, y: 0.14), startRadius: 0, endRadius: size * 0.92))
                Ellipse()
                    .fill(LinearGradient(colors: [.clear, palette[3].opacity(0.88)], startPoint: .top, endPoint: .bottom))
                    .frame(width: size * 0.95, height: size * 0.47)
                    .rotationEffect(.degrees(-17 + Double(yaw) * 0.2))
                    .offset(y: size * 0.30)
                    .blur(radius: size * 0.025)
                Ellipse()
                    .fill(LinearGradient(colors: [.white.opacity(0.9), .white.opacity(0)], startPoint: .top, endPoint: .bottom))
                    .frame(width: size * 0.46, height: size * 0.19)
                    .rotationEffect(.degrees(-32))
                    .offset(x: -size * 0.20, y: -size * 0.31)
                HStack(spacing: size * 0.15) {
                    eye(left: true)
                    eye(left: false)
                }
                .scaleEffect(x: 1 - abs(yaw) / 115, y: blink)
                .offset(x: size * yaw / 150, y: size * pitch / 145)
                Circle().strokeBorder(LinearGradient(colors: [.white.opacity(0.85), .clear, palette[3]], startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 0.8)
            }
            .frame(width: size, height: size)
            .clipShape(Circle())
            .scaleEffect(x: 1 - stretch, y: 1 + stretch)
            .rotationEffect(.degrees(Double(tilt)))
            .offset(x: mood == .angry ? wave(42) * size * 0.025 : 0, y: bounce)
            .opacity(mood == .detached ? 0.7 : 1)
            .shadow(color: palette[1].opacity(0.22), radius: size * 0.10, y: size * 0.08)
        }
        .frame(width: size * 1.42, height: size * 1.42)
    }

    private func eye(left: Bool) -> some View {
        MascotEye(mood: mood, left: left)
            .fill(.white)
            .frame(width: size * 0.13, height: size * 0.19)
            .scaleEffect(y: mood == .unsure && left ? 0.68 : 1)
            .shadow(color: .white.opacity(0.25), radius: size * 0.018)
    }
}

private struct MascotEye: Shape {
    let mood: MascotMood
    let left: Bool

    func path(in rect: CGRect) -> Path {
        let w = rect.width, h = rect.height
        var p = Path()
        switch mood {
        case .warm, .delighted:
            p.move(to: CGPoint(x: 0, y: h * 0.7))
            p.addQuadCurve(to: CGPoint(x: w, y: h * 0.7), control: CGPoint(x: w * 0.5, y: -h * 0.3))
            p.addQuadCurve(to: CGPoint(x: 0, y: h * 0.7), control: CGPoint(x: w * 0.5, y: h * 0.32))
        case .angry:
            p.move(to: CGPoint(x: 0, y: h * (left ? 0.15 : 0.48)))
            p.addLine(to: CGPoint(x: w, y: h * (left ? 0.48 : 0.15)))
            p.addQuadCurve(to: CGPoint(x: 0, y: h * (left ? 0.15 : 0.48)), control: CGPoint(x: w * 0.5, y: h * 1.65))
        case .sad, .detached:
            p.move(to: CGPoint(x: 0, y: h * 0.48))
            p.addLine(to: CGPoint(x: w, y: h * 0.48))
            p.addQuadCurve(to: CGPoint(x: 0, y: h * 0.48), control: CGPoint(x: w * 0.5, y: h * 1.4))
        default:
            return Path(ellipseIn: rect.insetBy(dx: w * (mood == .listening || mood == .startled ? 0.04 : 0.12), dy: h * 0.04))
        }
        p.closeSubpath()
        return p
    }
}
