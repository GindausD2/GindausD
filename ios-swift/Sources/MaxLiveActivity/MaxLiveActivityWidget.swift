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
                IslandDetails(state: context.state, showCameraPreview: false, stale: context.isStale)
            }
            .padding(14)
            .activityBackgroundTint(.black)
            .activitySystemActionForegroundColor(.white)
            .widgetURL(URL(string: context.state.camera == nil ? "maxapp://listen?source=island" : "maxapp://camera"))
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    IslandHeader(state: context.state, expanded: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    if context.state.activeVoice && !context.isStale {
                        HStack(spacing: 5) {
                            Circle().fill(.mint).frame(width: 6, height: 6).accessibilityHidden(true)
                            Text("LIVE").font(.caption.weight(.bold)).foregroundStyle(.white)
                        }.frame(minHeight: 44).accessibilityLabel("Max live")
                    } else if context.state.toolCard?.kind == .mac ||
                        (context.state.isStandby && !context.isStale && MaxAttr.ContentState.recentMac(context.state.macLastActive, at: .now)) {
                        Text("Ready").font(.caption.weight(.semibold)).foregroundStyle(glacier)
                    } else if context.state.toolCard?.recap != nil {
                        Text("Your day").font(.caption).foregroundStyle(.white.opacity(0.8))
                    } else {
                        IslandVoiceIndicator(state: context.state).frame(minHeight: 44)
                            .accessibilityHidden(true)
                    }
                }
                DynamicIslandExpandedRegion(.bottom) {
                    IslandDetails(state: context.state, stale: context.isStale)
                        .padding(.horizontal, 6)
                }
            } compactLeading: {
                IslandWidth { limited in
                    ZStack { IslandLogo(width: limited ? 17 : 25) }
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel("Max")
                }
            } compactTrailing: {
                IslandWidth { limited in
                    IslandVoiceIndicator(state: context.state, limitedWidth: limited)
                }
            } minimal: {
                IslandWidth { limited in
                    ZStack { IslandLogo(width: limited ? 18 : 22) }
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(Text("Max, " + context.state.islandLabel))
                }
            }
            .keylineTint(glacier)
            .widgetURL(URL(string: context.state.camera == nil ? "maxapp://listen?source=island" : "maxapp://camera"))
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
            if state.phase == .listening, state.thought == nil, state.camera == nil,
               !reduceMotion, (state.audioLevel ?? 0) > 0 {
                let level = CGFloat(min(10, state.audioLevel ?? 0)) / 10
                let center = limitedWidth ? 1 : 2
                HStack(spacing: limitedWidth ? 1 : 2) {
                    ForEach(0..<(center * 2 + 1), id: \.self) { bar in
                        let height = CGFloat(center + 1 - abs(center - bar)) * 4
                        Capsule().frame(width: 2, height: 2 + level * height)
                    }
                }
                .frame(height: 15)
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.24), value: state.audioLevel)
            } else {
                Image(systemName: state.islandSymbol)
                    .font(.system(size: limitedWidth ? 10 : 12, weight: .medium))
            }
        }
        .foregroundStyle(glacier)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(state.islandLabel))
    }
}

private struct StopMaxVoiceButton: View {
    var body: some View {
        Button(intent: EndMaxVoiceIntent()) {
            Text("Stop").font(.caption.weight(.semibold))
                .padding(.horizontal, 10).frame(minWidth: 44, minHeight: 44)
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
                    HStack(spacing: 6) {
                        IslandLogo(width: expanded ? 30 : 32)
                        if expanded {
                            Text("Max").font(.subheadline.weight(.semibold))
                                .lineLimit(1).foregroundStyle(.white)
                        }
                    }
                    .frame(minWidth: 44, minHeight: 44)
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
                    Text(state.islandLabel).font(.caption2).foregroundStyle(.white.opacity(0.76))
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
    var stale = false
    private var connected: Bool {
        !stale && MaxAttr.ContentState.recentMac(state.macLastActive, at: .now)
    }

    var body: some View {
        HStack(alignment: .center, spacing: 8) {
            content.frame(maxWidth: .infinity, alignment: .leading)
            if showCameraPreview && state.isVoiceSession == true && (state.phase != .listening || state.thought != nil) {
                StopMaxVoiceButton()
            } else if let id = state.replyID, state.toolCard?.brainID == nil, state.thought == nil, state.camera == nil,
                      let url = URL(string: "maxapp://island-reply/\(id.uuidString)") {
                Link("Read", destination: url).font(.caption.weight(.semibold))
                    .foregroundStyle(glacier).frame(minWidth: 44, minHeight: 44)
                    .accessibilityLabel("Read Max’s reply")
            } else if showCameraPreview && state.showsKeyboard && !connected,
                      let url = URL(string: "maxapp://type") {
                Link("Type", destination: url)
                    .font(.caption.weight(.semibold)).foregroundStyle(glacier)
                    .frame(minWidth: 44, minHeight: 44).accessibilityLabel("Type to Max")
            }
        }
        .foregroundStyle(.white)
    }

    @ViewBuilder private var content: some View {
        VStack(alignment: .leading, spacing: 5) {
            if let thought = state.thought {
                thoughtDetails(thought)
            } else if let camera = state.camera {
                if showCameraPreview { cameraDetails(camera) }
            } else if let card = state.toolCard {
                if let id = card.brainID, let url = URL(string: "maxapp://brain/\(id.uuidString)") {
                    Link(destination: url) {
                        HStack {
                            Text(card.line2).font(.subheadline).lineLimit(2)
                            Spacer()
                            Text("Review").font(.caption.bold()).foregroundStyle(glacier)
                        }.frame(minHeight: 44)
                    }.accessibilityLabel("Review in Max Brain")
                } else if let draft = card.draft {
                    draftDetails(draft)
                } else if let recap = card.recap {
                    recapDetails(recap)
                } else if card.kind == .mac {
                    Text(connected ? "MacBook connected" : "No recent MacBook check-in")
                        .font(.subheadline.weight(.semibold)).lineLimit(2)
                } else if card.kind == .directions {
                    directions(card)
                } else {
                    if let heading = card.taskHeading {
                        Text(heading).font(.subheadline.weight(.semibold)).lineLimit(1)
                    }
                    detail(icon: card.iconName, title: card.line1, subtitle: card.line2)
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
            } else if let alert = state.emailAlert, !state.activeVoice {
                detail(icon: "envelope.fill", title: "\(alert.count) unread", subtitle: "Open Max to review")
            } else if state.showsNudge, let url = URL(string: "maxapp://commitments") {
                Link(destination: url) {
                    detail(icon: "envelope.badge", title: "Email follow-up",
                           subtitle: "\(state.pendingEmails ?? 0) still open · Review")
                        .frame(minHeight: 44)
                }
            } else {
                if showCameraPreview && !(state.isStandby && connected) {
                    HStack(spacing: 8) {
                        if state.phase == .speaking { IslandVoiceIndicator(state: state).accessibilityHidden(true) }
                        Text(state.phase.label).font(.headline).lineLimit(1)
                        if state.phase == .listening { IslandVoiceIndicator(state: state).accessibilityHidden(true) }
                    }
                }
                if state.hasSnippet {
                    Text(state.snippet).font(.subheadline).lineLimit(2).privacySensitive()
                } else if state.isStandby && !connected {
                    Text("Tap Max to speak").font(.caption).foregroundStyle(glacier)
                }
            }
            if connected && state.isStandby {
                Text("MacBook connected").font(.subheadline.weight(.medium)).foregroundStyle(glacier)
                    .lineLimit(1)
            }
        }
    }

    private func field(_ title: LocalizedStringKey, ready: Bool) -> some View {
        HStack(spacing: 3) {
            Image(systemName: ready ? "checkmark.circle.fill" : "circle")
                .foregroundStyle(ready ? Color.mint : Color.gray)
            Text(title).lineLimit(1)
        }.font(.caption).accessibilityElement(children: .combine)
            .accessibilityValue(ready ? "Complete" : "Needed")
    }

    private func draftDetails(_ draft: MaxAttr.ContentState.ToolCard.DraftProgress) -> some View {
        HStack(spacing: 6) {
            VStack(alignment: .leading, spacing: 6) {
                Text("Email draft").font(.subheadline.weight(.semibold))
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 7) {
                        field("To", ready: draft.recipient)
                        field("Subject", ready: draft.subject)
                        field("Body", ready: draft.body)
                    }.fixedSize(horizontal: true, vertical: false)
                    Text(draft.complete ? "Ready for review" :
                         !draft.recipient ? "Need recipient" : !draft.subject ? "Need subject" : "Need body")
                        .font(.caption).lineLimit(2)
                }
            }
            if draft.complete, let url = URL(string: "maxapp://email-review/\(draft.id.uuidString)") {
                Spacer(minLength: 0)
                Link("Review", destination: url).font(.caption.weight(.bold))
                    .foregroundStyle(.black).padding(.horizontal, 10).frame(minHeight: 44)
                    .background(glacier, in: Capsule()).accessibilityLabel("Review email in Mail")
            }
        }
    }

    @ViewBuilder private func recapDetails(_ recap: MaxAttr.ContentState.ToolCard.Recap) -> some View {
        if let url = URL(string: "maxapp://day") {
            Link(destination: url) {
                VStack(spacing: 5) {
                    recapRow(recap.openTitle ?? "Still open", count: recap.open, done: false)
                    recapRow(recap.doneTitle ?? "Completed", count: recap.done, done: true)
                }.frame(minHeight: 44)
            }.privacySensitive()
        }
    }

    private func recapRow(_ text: String, count: Int, done: Bool) -> some View {
        HStack(spacing: 6) {
            Image(systemName: done ? "checkmark.circle.fill" : "circle")
                .foregroundStyle(done ? Color.mint : glacier).accessibilityHidden(true)
            Text(text).font(.subheadline.weight(.medium)).lineLimit(1)
            Spacer(minLength: 2)
            Text(done ? "\(count) done" : "\(count) open").font(.caption)
                .foregroundStyle(.white.opacity(0.78)).layoutPriority(1)
        }
    }

    private func directions(_ card: MaxAttr.ContentState.ToolCard) -> some View {
        HStack(spacing: 8) {
            if showCameraPreview, let url = card.navigationImageURL, let photo = UIImage(contentsOfFile: url.path) {
                Image(uiImage: photo).resizable().scaledToFill()
                    .frame(width: 64, height: 52).clipped()
                    .clipShape(RoundedRectangle(cornerRadius: 11))
                    .accessibilityLabel("Destination map preview").privacySensitive()
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(card.line1).font(.subheadline.bold()).lineLimit(1)
                Text(card.routeSummary ?? card.line2).font(.caption).lineLimit(2).foregroundStyle(glacier)
            }.privacySensitive()
            Spacer(minLength: 0)
            if let url = card.navigationURL {
                Link("Go", destination: url).font(.subheadline.bold()).foregroundStyle(.black)
                    .frame(minWidth: 44, minHeight: 44).background(glacier, in: Capsule())
                    .accessibilityLabel("Navigate in Apple Maps")
            }
        }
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
