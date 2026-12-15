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
                DynamicIslandExpandedRegion(.trailing) {
                    HStack(spacing: 8) {
                        IslandVoiceIndicator(state: context.state)
                        if context.state.isVoiceSession == true { StopMaxVoiceButton() }
                        if context.state.thought == nil, context.state.camera == nil,
                           let url = URL(string: "maxapp://type") {
                            Link(destination: url) {
                                Image(systemName: "keyboard")
                                    .font(.caption.weight(.semibold))
                                    .frame(minWidth: 34, minHeight: 34)
                            }.accessibilityLabel("Type to Max")
                        }
                    }
                }
                DynamicIslandExpandedRegion(.bottom) {
                    if context.state.thought != nil || context.state.camera != nil || context.state.toolCard != nil || context.state.emailAlert != nil || !context.state.snippet.isEmpty || context.state.phase == .ended || context.state.phase == .interrupted {
                        IslandDetails(state: context.state)
                            .padding(.horizontal, 6)
                    }
                }
            } compactLeading: {
                IslandWidth { limited in
                    IslandLogo(width: limited ? 17 : 25)
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel("Max")
                }
            } compactTrailing: {
                IslandWidth { limited in
                    if context.state.phase == .listening || context.state.phase == .thinking || context.state.phase == .speaking {
                        IslandVoiceIndicator(state: context.state, limitedWidth: limited)
                    } else if context.state.camera != nil || context.state.toolCard != nil || context.state.emailAlert != nil {
                        Image(systemName: context.state.statusSymbol)
                            .font(.system(size: limited ? 10 : 12, weight: .semibold))
                            .foregroundStyle(glacier)
                            .accessibilityLabel(Text(context.state.statusLabel))
                    }
                }
            } minimal: {
                IslandWidth { limited in
                    IslandLogo(width: limited ? 18 : 22)
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(Text("Max, " + context.state.statusLabel))
                }
            }
            .keylineTint(glacier)
            .widgetURL(URL(string: context.state.camera == nil ? "maxapp://listen" : "maxapp://camera"))
        }
        .supplementalActivityFamilies([.small])
    }
}

private struct IslandWidth<Content: View>: View {
    @ViewBuilder let content: (Bool) -> Content

    var body: some View {
        #if MAX_IOS_27_SDK
        if #available(iOS 27.0, *) {
            SystemIslandWidth(content: content)
        } else {
            content(false)
        }
        #else
        content(false)
        #endif
    }
}

#if MAX_IOS_27_SDK
@available(iOS 27.0, *)
private struct SystemIslandWidth<Content: View>: View {
    @Environment(\.isDynamicIslandLimitedInWidth) private var limited
    let content: (Bool) -> Content

    var body: some View { content(limited) }
}
#endif

private struct IslandLogo: View {
    let width: CGFloat
    var body: some View {
        MaxLogoView(width: width)
            .accessibilityHidden(true)
    }
}

private struct IslandVoiceIndicator: View {
    let state: MaxAttr.ContentState
    var limitedWidth = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Group {
            if state.phase == .listening || state.phase == .speaking {
                let level = CGFloat(state.audioLevel ?? 0) / 10
                let center = limitedWidth ? 1 : 2
                HStack(spacing: limitedWidth ? 1 : 2) {
                    ForEach(0..<(center * 2 + 1)) { bar in
                        let height = CGFloat(center + 1 - abs(center - bar)) * 4
                        Capsule().frame(width: 2, height: 2 + level * height)
                    }
                }
                .frame(height: 15)
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.24), value: state.audioLevel)
            } else {
                Image(systemName: state.phase == .thinking ? "ellipsis" : state.phase.symbolName)
                    .font(.system(size: limitedWidth ? 10 : 12, weight: .medium))
            }
        }
        .foregroundStyle(glacier)
        .accessibilityLabel(state.phase.label)
    }
}

private struct StopMaxVoiceButton: View {
    var body: some View {
        Button(intent: EndMaxVoiceIntent()) {
            Text("Stop").font(.caption.weight(.semibold))
                .padding(.horizontal, 10).frame(minHeight: 34)
                .background(.white.opacity(0.12), in: Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("End Max conversation")
    }
}

private struct IslandHeader: View {
    let state: MaxAttr.ContentState
    var expanded = false

    var body: some View {
        HStack(spacing: 8) {
            if state.camera == nil {
                Button(intent: ActivateMaxIntent()) {
                    IslandLogo(width: expanded ? 30 : 32)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(state.isVoiceSession == true ? "Stop Max voice session" : "Activate Max")
            } else {
                IslandLogo(width: 30)
            }
            if !expanded {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Max").font(.subheadline.weight(.semibold)).foregroundStyle(.white)
                    Text(state.statusLabel).font(.caption2).foregroundStyle(.white.opacity(0.76))
                }
                Spacer()
                IslandVoiceIndicator(state: state)
                if state.isVoiceSession == true { StopMaxVoiceButton() }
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
            if let thought = state.thought {
                thoughtDetails(thought)
            } else if let camera = state.camera {
                if showCameraPreview { cameraDetails(camera) }
            } else if let card = state.toolCard {
                if let heading = card.taskHeading {
                    Text(heading).font(.headline).lineLimit(1)
                }
                detail(icon: card.iconName, title: card.line1, subtitle: card.line2)
                if card.kind == .directions {
                    if let route = card.routeSummary {
                        Text(route).font(.caption).foregroundStyle(glacier).privacySensitive()
                    }
                    if let url = card.navigationImageURL, let photo = UIImage(contentsOfFile: url.path) {
                        Image(uiImage: photo).resizable().scaledToFill()
                            .frame(height: 66).clipped()
                            .clipShape(RoundedRectangle(cornerRadius: 10))
                            .accessibilityLabel("Destination map preview")
                            .privacySensitive()
                    }
                    if let url = card.navigationURL {
                        Link(destination: url) {
                            Label("Navigate", systemImage: "arrow.triangle.turn.up.right.diamond.fill")
                                .font(.caption.weight(.semibold))
                                .padding(.horizontal, 14).padding(.vertical, 7)
                                .background(glacier.opacity(0.2), in: Capsule())
                        }.foregroundStyle(glacier)
                    }
                }
                if let id = card.callRequestID, let url = URL(string: "maxapp://call/\(id.uuidString)") {
                    Link(destination: url) {
                        Label("Call", systemImage: "phone.fill")
                            .font(.caption.weight(.semibold))
                            .padding(.horizontal, 14).padding(.vertical, 7)
                            .background(glacier.opacity(0.2), in: Capsule())
                    }.foregroundStyle(glacier)
                }
                let now = Date()
                if let end = card.countdownUntil, end > now {
                    Text(timerInterval: now...end, countsDown: true)
                        .font(.caption.monospacedDigit()).foregroundStyle(glacier)
                        .accessibilityLabel("Time remaining")
                }
                if let url = card.attributionURL {
                    Link("Weather data by Apple", destination: url)
                        .font(.caption2).foregroundStyle(glacier)
                }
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
            if (state.phase == .ended || state.phase == .interrupted) && state.toolCard == nil && state.snippet.isEmpty {
                Text(state.phase.label).font(.caption).foregroundStyle(glacier)
            }
            if state.phase == .idle && state.camera == nil && state.snippet.isEmpty && state.toolCard == nil && state.emailAlert == nil {
                Text("Tap Max to ask a question").font(.caption).foregroundStyle(glacier)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .foregroundStyle(.white)
    }

    private func thoughtDetails(_ thought: MaxAttr.ContentState.ThoughtCaptureState) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            if let start = thought.startedAt {
                HStack {
                    Label("Recording thought", systemImage: "record.circle")
                    Spacer()
                    Text(start, style: .timer).monospacedDigit().accessibilityLabel("Recording duration")
                }.font(.caption.weight(.semibold))
            } else {
                Text("Review thought").font(.subheadline.weight(.semibold))
            }
            if !state.snippet.isEmpty {
                Text(state.snippet).font(.caption).lineLimit(2).privacySensitive()
            }
            HStack(spacing: 12) {
                if thought.startedAt != nil {
                    Button(intent: ReviewIslandThoughtIntent(id: thought.id, action: "review")) { Text("Stop and review") }
                } else {
                    Button(intent: ReviewIslandThoughtIntent(id: thought.id, action: "save")) { Text("Save") }
                    Button(intent: ReviewIslandThoughtIntent(id: thought.id, action: "discard")) { Text("Discard") }
                }
            }.font(.caption.weight(.semibold)).tint(glacier)
        }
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
                    Text(subtitle).font(.caption2).foregroundStyle(.white.opacity(0.72)).lineLimit(2)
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
