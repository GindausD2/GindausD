// MaxLiveActivity Widget Extension
//
// ── Xcode Setup Required ──────────────────────────────────────────────────────
// 1. File → New → Target → Widget Extension
//    · Name: MaxLiveActivity
//    · Uncheck "Include Configuration App Intent"
//    · Ensure "Include Live Activity" is checked
// 2. Add MaxActivityAttributes.swift to this target's membership
//    (or create a shared framework that both targets link against)
// 3. In the main app's Info.plist add:
//    NSSupportsLiveActivities → YES
// 4. In the widget extension's Info.plist add:
//    NSExtensionAttributes → NSWidgetWantsLocation → NO
// ─────────────────────────────────────────────────────────────────────────────

import ActivityKit
import SwiftUI
import WidgetKit
import UIKit

typealias MaxAttr = MaxActivityAttributes

private let glacier = Color(red: 0.57, green: 0.81, blue: 0.93)

@main
struct MaxLiveActivityBundle: WidgetBundle {
    var body: some Widget { MaxLiveActivityWidget() }
}

struct MaxLiveActivityWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: MaxAttr.self) { context in
            VStack(alignment: .leading, spacing: 10) {
                IslandHeader(state: context.state)
                IslandDetails(state: context.state, showCameraPreview: false)
            }
            .padding(14)
            .activityBackgroundTint(.black)
            .activitySystemActionForegroundColor(.white)
            .widgetURL(URL(string: context.state.camera == nil ? "maxapp://listen" : "maxapp://camera"))
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    IslandHeader(state: context.state, expanded: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    if context.state.camera != nil || context.state.toolCard != nil || context.state.emailAlert != nil {
                        IslandDetails(state: context.state)
                            .padding(.horizontal, 6)
                    }
                }
            } compactLeading: {
                IslandOrb(size: 18, phase: context.state.phase, mood: context.state.mascotMood)
            } compactTrailing: {
                if context.state.camera != nil || context.state.toolCard != nil || context.state.emailAlert != nil {
                    Image(systemName: context.state.statusSymbol)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(glacier)
                        .accessibilityLabel(Text(context.state.statusLabel))
                } else if context.state.phase != .idle {
                    IslandVoiceIndicator(phase: context.state.phase)
                }
            } minimal: {
                IslandOrb(size: 17, phase: context.state.phase, mood: context.state.mascotMood)
                    .accessibilityLabel(Text("Max, " + context.state.statusLabel))
            }
            .keylineTint(glacier)
            .widgetURL(URL(string: context.state.camera == nil ? "maxapp://listen" : "maxapp://camera"))
        }
        .supplementalActivityFamilies([.small])
    }
}

private struct IslandOrb: View {
    let size: CGFloat
    var phase: MaxAttr.ContentState.Phase = .idle
    var mood: String? = nil
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var eyeHeight: CGFloat { phase == .listening ? 0.24 : 0.18 }
    private var angry: Bool { mood == "angry" }
    private var tint: Color { angry ? Color(red: 0.82, green: 0.22, blue: 0.34) : glacier }

    var body: some View {
        ZStack {
            Circle().fill(RadialGradient(colors: [
                angry ? Color(red: 1, green: 0.78, blue: 0.82) : Color(red: 0.87, green: 0.96, blue: 1),
                angry ? Color(red: 0.70, green: 0.16, blue: 0.27) : Color(red: 0.35, green: 0.62, blue: 0.86),
                angry ? Color(red: 0.31, green: 0.04, blue: 0.10) : Color(red: 0.08, green: 0.26, blue: 0.49)
            ], center: .topLeading, startRadius: 0, endRadius: size))
            Ellipse().fill(tint.opacity(0.5))
                .frame(width: size * 0.85, height: size * 0.36)
                .offset(y: size * 0.34)
                .blur(radius: size * 0.04)
            Ellipse().fill(.white.opacity(0.7))
                .frame(width: size * 0.39, height: size * 0.13)
                .rotationEffect(.degrees(-30))
                .offset(x: -size * 0.19, y: -size * 0.29)
            HStack(spacing: size * 0.15) {
                ForEach(0..<2) { eye in
                    Capsule().fill(.white)
                        .frame(width: size * 0.13, height: size * eyeHeight)
                        .rotationEffect(.degrees(angry ? (eye == 0 ? -32 : 32) : 0))
                }
            }
            .offset(x: phase == .thinking ? size * 0.12 : 0,
                    y: phase == .thinking ? -size * 0.13 : 0)
            Circle().strokeBorder(.white.opacity(0.55), lineWidth: 0.6)
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
        .rotationEffect(.degrees(phase == .thinking ? 9 : 0))
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.25), value: phase)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.25), value: mood)
        .accessibilityHidden(true)
    }
}

private struct IslandVoiceIndicator: View {
    let phase: MaxAttr.ContentState.Phase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Image(systemName: phase == .thinking ? "ellipsis" : "waveform")
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(glacier)
            .symbolEffect(.bounce, value: reduceMotion ? 0 : phase == .listening ? 1 : phase == .speaking ? 2 : 0)
            .accessibilityLabel(phase.label)
    }
}

private struct ExpandedIslandOrb: View {
    let phase: MaxAttr.ContentState.Phase
    var mood: String? = nil

    var body: some View {
        IslandOrb(size: 36, phase: phase, mood: mood)
            .padding(2)
            .overlay { Circle().strokeBorder(glacier.opacity(0.30), lineWidth: 0.65) }
    }
}

private struct IslandHeader: View {
    let state: MaxAttr.ContentState
    var expanded = false

    var body: some View {
        HStack(spacing: 9) {
            if state.camera == nil {
                Button(intent: ActivateMaxIntent()) {
                    if expanded {
                        ExpandedIslandOrb(phase: state.phase, mood: state.mascotMood).frame(width: 44, height: 44).contentShape(Rectangle())
                    } else {
                        IslandOrb(size: 30, phase: state.phase, mood: state.mascotMood).frame(width: 44, height: 44)
                    }
                }
                .buttonStyle(.plain)
                .accessibilityLabel(state.phase == .idle ? "Ask Max" : "Max voice control")
            } else if expanded {
                ExpandedIslandOrb(phase: .idle).accessibilityHidden(true)
            } else {
                IslandOrb(size: 28).accessibilityHidden(true)
            }
            if expanded {
                if state.phase != .idle && state.camera == nil {
                    IslandVoiceIndicator(phase: state.phase)
                }
            } else {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Max").font(.subheadline.weight(.semibold)).foregroundStyle(.white)
                    Text(state.statusLabel).font(.caption2.weight(.medium)).foregroundStyle(.white.opacity(0.76))
                }
            }
        }
        .accessibilityElement(children: .contain)
    }
}

private struct IslandDetails: View {
    let state: MaxAttr.ContentState
    var showCameraPreview = true

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let camera = state.camera {
                if showCameraPreview { cameraDetails(camera) }
            } else if let card = state.toolCard {
                if let heading = card.taskHeading {
                    Text(heading).font(.headline).lineLimit(1)
                }
                detail(icon: card.iconName, title: card.line1, subtitle: card.line2)
                if card.kind == .reminder, card.reminderStage != nil {
                    reminderProgress(stage: card.reminderStage)
                }
            } else if let alert = state.emailAlert {
                detail(icon: "envelope.fill", title: "\(alert.count) unread",
                       subtitle: "Open Max to review")
            } else if !state.snippet.isEmpty {
                Text(state.snippet)
                    .font(.subheadline.weight(.medium))
                    .lineLimit(2)
                    .privacySensitive()
            }
            if state.phase == .idle && state.camera == nil && state.snippet.isEmpty && state.toolCard == nil && state.emailAlert == nil {
                Text("Tap Max to ask a question").font(.caption).foregroundStyle(glacier)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .foregroundStyle(.white)
    }

    private func cameraDetails(_ camera: MaxAttr.ContentState.CameraCard) -> some View {
        HStack(alignment: .center, spacing: 9) {
            if let url = camera.thumbnailURL, let photo = UIImage(contentsOfFile: url.path) {
                Image(uiImage: photo).resizable().scaledToFill()
                    .frame(width: 43, height: 43)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                    .accessibilityHidden(true)
            }
            if let result = camera.result {
                Text(result)
                    .font(.subheadline.weight(.medium))
                    .lineLimit(4)
            } else {
                Text(camera.stage == .captured ? "Open Max to identify" : camera.stage.label)
                    .font(.subheadline.weight(.medium))
                    .lineLimit(1)
            }
        }
        .privacySensitive()
    }

    private func detail(icon: String, title: String, subtitle: String) -> some View {
        HStack(spacing: 9) {
            Image(systemName: icon)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(glacier)
                .frame(width: 29, height: 29)
                .background(glacier.opacity(0.16), in: RoundedRectangle(cornerRadius: 8))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.subheadline.weight(.semibold)).lineLimit(1)
                if !subtitle.isEmpty {
                    Text(subtitle).font(.caption2).foregroundStyle(.white.opacity(0.72)).lineLimit(1)
                }
            }
            .privacySensitive()
        }
        .accessibilityElement(children: .combine)
    }

    private func reminderProgress(stage: MaxAttr.ContentState.ToolCard.ReminderStage?) -> some View {
        let set = stage == .set
        return HStack(spacing: 5) {
            progressSegment("Setting", completed: true)
            progressSegment("Set", completed: set)
        }
        .accessibilityHidden(true)
    }

    private func progressSegment(_ label: String, completed: Bool) -> some View {
        VStack(spacing: 3) {
            Capsule().fill(completed ? glacier : .white.opacity(0.24)).frame(height: 3)
            Text(label).font(.caption2.weight(.medium)).foregroundStyle(completed ? glacier : .white.opacity(0.68))
        }
        .frame(maxWidth: .infinity)
    }
}
