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

/// A glacier-blue glass sphere. Only active conversation states animate, so the resting
/// screen stays quiet and does not run a continuous rendering loop.
struct OrbView: View {
    var state: OrbState = .idle
    var size: CGFloat = 128
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: state == .idle || reduceMotion)) { context in
            OrbFrame(state: state, size: size, time: context.date.timeIntervalSinceReferenceDate, reduceMotion: reduceMotion)
        }
        .accessibilityHidden(true)
    }
}

private struct OrbFrame: View {
    let state: OrbState
    let size: CGFloat
    let time: TimeInterval
    let reduceMotion: Bool

    private var moving: Bool { state != .idle && !reduceMotion }
    private var phase: Double {
        guard moving else { return 0 }
        let speed = state == .speaking ? 1.1 : 0.55
        return (time * speed).truncatingRemainder(dividingBy: 2 * .pi)
    }

    private var pulse: CGFloat {
        guard moving else { return 0 }
        return CGFloat((sin(phase * (state == .speaking ? 9 : 5)) + 1) / 2)
    }

    var body: some View {
        ZStack {
            Circle()
                .fill(RadialGradient(colors: [Color(hex: "#ADDCEC").opacity(0.4), .clear], center: .center, startRadius: size * 0.3, endRadius: size * 0.71))
                .scaleEffect(0.97 + pulse * 0.13)
            Circle().strokeBorder(Color(hex: "#A8CDDC").opacity(0.13), lineWidth: 0.6)
                .frame(width: size * 1.27, height: size * 1.27)
            sphere
        }
        .frame(width: size * 1.42, height: size * 1.42)
    }

    private var sphere: some View {
        let isSpeaking = state == .speaking
        let horizontalPulse: CGFloat = isSpeaking ? 0.09 : 0.045
        let verticalPulse: CGFloat = isSpeaking ? 0.045 : 0.02
        let offset: CGFloat = moving && isSpeaking ? size * 0.018 * CGFloat(sin(phase * 12)) : 0

        return shadedSphere
            .clipShape(Circle())
            .frame(width: size, height: size)
            .scaleEffect(x: 1 + pulse * horizontalPulse, y: 1 - pulse * verticalPulse)
            .offset(x: offset)
            .shadow(color: Color(hex: "#6BA7BE").opacity(0.18), radius: size * 0.15, y: size * 0.12)
    }

    private var shadedSphere: some View {
        let colors = ["#F3FCFF", "#C9EAF5", "#82BDD3", "#427E9B"].map { Color(hex: $0) }
        let shading = RadialGradient(colors: colors, center: UnitPoint(x: 0.25, y: 0.12),
                                     startRadius: 0, endRadius: size * 0.93)
        return Circle()
            .fill(shading)
            .overlay { liquidFolds }
            .overlay(alignment: .topLeading) { highlight }
            .overlay { activeLight }
            .overlay { rim }
    }

    private var highlight: some View {
        let gloss = LinearGradient(colors: [Color.white.opacity(0.9), .clear], startPoint: .top, endPoint: .bottom)
        return Ellipse()
            .fill(gloss)
            .frame(width: size * 0.64, height: size * 0.28)
            .rotationEffect(.degrees(-35))
            .offset(x: size * 0.01, y: size * 0.09)
            .blur(radius: size * 0.025)
    }

    @ViewBuilder private var activeLight: some View {
        if state != .idle { movingLight }
    }

    private var rim: some View {
        let gradient = LinearGradient(colors: [Color.white.opacity(0.95), .white.opacity(0.08), .white.opacity(0.65)],
                                      startPoint: .topLeading, endPoint: .bottomTrailing)
        return Circle().strokeBorder(gradient, lineWidth: 1)
    }

    private var liquidFolds: some View {
        ZStack {
            Ellipse()
                .fill(LinearGradient(colors: [Color(hex: "#356D8D").opacity(0.62), Color(hex: "#A7D6E7").opacity(0.2), .white.opacity(0.85)], startPoint: .top, endPoint: .bottom))
                .frame(width: size * 1.15, height: size * 0.48)
                .rotationEffect(.degrees(-38 + Double(pulse) * 7))
                .offset(x: size * 0.18, y: size * 0.23)
                .blur(radius: size * 0.025)
            Ellipse()
                .stroke(LinearGradient(colors: [.clear, .white.opacity(0.9), .white.opacity(0.1)], startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: size * 0.035)
                .frame(width: size * 0.96, height: size * 0.64)
                .rotationEffect(.degrees(-40 + Double(pulse) * 7))
                .offset(x: size * 0.18, y: size * 0.17)
                .blur(radius: size * 0.025)
            Ellipse()
                .fill(LinearGradient(colors: [.white.opacity(0.7), Color(hex: "#CDEFFA").opacity(0.1)], startPoint: .top, endPoint: .bottom))
                .frame(width: size * 0.58, height: size * 0.85)
                .rotationEffect(.degrees(34 - Double(pulse) * 5))
                .offset(x: -size * 0.34, y: size * 0.24)
                .blur(radius: size * 0.035)
        }
    }

    private var movingLight: some View {
        ZStack {
            Circle()
                .fill(AngularGradient(colors: [
                    Color(hex: "#183D68"), Color(hex: "#5CD6DC"),
                    Color(hex: "#ECFAFF"), Color(hex: "#7A9DDF"), Color(hex: "#183D68")
                ], center: .center))
                .rotationEffect(.radians(phase))
                .opacity(state == .speaking ? 0.69 : 0.47)
                .blendMode(.overlay)
            Ellipse()
                .fill(LinearGradient(colors: [.clear, Color(hex: "#BEFBFF"), .white, .clear],
                                     startPoint: .leading, endPoint: .trailing))
                .frame(width: size * 1.16, height: size * (0.15 + pulse * 0.12))
                .rotationEffect(.radians(-0.75 + sin(phase) * 1.1))
                .offset(y: size * CGFloat(cos(phase)) * 0.11)
                .blur(radius: size * 0.085)
                .opacity(0.55 + pulse * 0.22)
        }
        .allowsHitTesting(false)
    }
}
