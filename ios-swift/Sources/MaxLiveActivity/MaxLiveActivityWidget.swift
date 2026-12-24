import ActivityKit
import SwiftUI
import WidgetKit
import UIKit
#if MAX_ISLAND_SNAPSHOT_TESTS
@testable import Max
#endif

typealias MaxAttr = MaxActivityAttributes
private typealias IslandState = MaxAttr.ContentState
private let glacier = Color(red: 188.0 / 255, green: 239.0 / 255, blue: 1)
private let secondaryInk = Color(white: 0.76)

#if !MAX_ISLAND_SNAPSHOT_TESTS
@main
struct MaxLiveActivityBundle: WidgetBundle {
    var body: some Widget { MaxLiveActivityWidget() }
}

struct MaxLiveActivityWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: MaxAttr.self) { context in
            IslandLockScreen(state: context.state, stale: context.isStale)
                .activityBackgroundTint(.black)
                .activitySystemActionForegroundColor(glacier)
                .widgetURL(context.state.islandURL(stale: context.isStale))
        } dynamicIsland: { context in
            // Let the system allocate the camera gap. The bottom region is the
            // only one that spans the full width below the sensors.
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    IslandBrand(state: context.state, stale: context.isStale)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    IslandStatus(state: context.state, stale: context.isStale)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    IslandDetails(state: context.state, stale: context.isStale, lockScreen: false)
                        .padding(.horizontal, 6)
                }
            } compactLeading: {
                IslandWidth { limited in
                    IslandCompact(state: context.state, leading: true, limited: limited, stale: context.isStale)
                }
            } compactTrailing: {
                IslandWidth { limited in
                    IslandCompact(state: context.state, leading: false, limited: limited, stale: context.isStale)
                }
            } minimal: {
                IslandWidth { limited in
                    IslandMinimal(limited: limited)
                        .accessibilityLabel(context.isStale ? "Max, update needed" : "Max, " + context.state.islandLabel)
                }
            }
            .widgetURL(context.state.islandURL(stale: context.isStale))
        }
        .supplementalActivityFamilies([.small])
    }
}
#endif

private struct IslandLockScreen: View {
    @Environment(\.activityFamily) private var family
    let state: IslandState
    let stale: Bool

    var body: some View {
        if family == .small {
            IslandSummary(state: state, stale: stale)
        } else {
            IslandPresentation(state: state, stale: stale, lockScreen: true)
        }
    }
}

struct IslandSummary: View {
    let state: MaxAttr.ContentState
    let stale: Bool
    var body: some View {
        HStack(spacing: 6) {
            IslandMinimal(limited: true)
            Text(stale ? "Update needed" : state.islandLabel)
                .font(.caption.weight(.semibold)).foregroundStyle(.white)
                .lineLimit(2).frame(maxWidth: .infinity, alignment: .leading)
            IslandCompact(state: state, leading: false, limited: true, stale: stale)
                .accessibilityHidden(true)
        }
        .padding(.horizontal, 6)
        .frame(minHeight: 44)
        .accessibilityElement(children: .combine)
    }
}

private struct IslandWidth<Content: View>: View {
    let content: (Bool) -> Content
    @ViewBuilder var body: some View {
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

/// Resizing the SwiftUI frame alone left a gray placeholder on SpringBoard.
/// Keep the full-resolution catalog artwork for the app, and give WidgetKit
/// a small, decoded, transparent copy of that same artwork for every region.
struct IslandLogo: View {
    let width: CGFloat
    static let artwork: UIImage? = {
        guard let source = UIImage(named: "MaxLogo") else { return nil }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 3
        format.opaque = false
        let size = CGSize(width: 22, height: 22 * MaxLogoView.aspectRatio)
        return UIGraphicsImageRenderer(size: size, format: format).image { renderer in
            renderer.cgContext.interpolationQuality = .high
            source.draw(in: CGRect(origin: .zero, size: size))
        }
    }()

    var body: some View {
        Group {
            if let artwork = Self.artwork {
                Image(uiImage: artwork).renderingMode(.original).resizable().scaledToFit()
            } else {
                MaxLogoView(width: width)
            }
        }
        .frame(width: width, height: width * MaxLogoView.aspectRatio)
        .unredacted()
        .accessibilityLabel("Max")
    }
}

struct IslandMinimal: View {
    let limited: Bool
    var body: some View {
        IslandLogo(width: limited ? 17 : 20)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Max")
    }
}

struct IslandCompact: View {
    let state: MaxAttr.ContentState
    let leading: Bool
    let limited: Bool
    let stale: Bool

    var body: some View {
        // Separate small glyphs stay upright when iOS arranges them vertically
        // on the Duo outer display. Don't reserve a phantom text column.
        Group {
            if leading {
                IslandMinimal(limited: limited)
            } else if stale {
                Image(systemName: "clock").font(.system(size: limited ? 11 : 13))
            } else if state.camera != nil || state.thought != nil ||
                        (!state.activeVoice && (state.hasCard || state.showsNudge || state.phase == .interrupted || state.phase == .ended)) {
                Image(systemName: state.islandSymbol).resizable().scaledToFit()
                    .frame(maxWidth: limited ? 16 : 21, maxHeight: limited ? 13 : 16)
            } else {
                VoiceMark(state: state, compact: true, limited: limited)
            }
        }
        .foregroundStyle(glacier)
        .frame(width: limited ? 20 : 26, height: limited ? 18 : 22)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(leading ? "Max" : (stale ? "Update needed" : state.islandLabel))
    }
}

private struct VoiceMark: View {
    let state: IslandState
    var compact = false
    var limited = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isLuminanceReduced) private var dimmed

    var body: some View {
        Group {
            if state.phase == .thinking {
                ThinkingMark(compact: compact)
            } else {
                let count = limited ? 5 : 6
                let width: CGFloat = limited ? 1.8 : compact ? 2.35 : 2.7
                HStack(spacing: limited ? 1.65 : compact ? 2 : 3.5) {
                    ForEach(0..<count, id: \.self) { index in
                        Capsule().frame(width: width, height: height(index))
                    }
                }
                .frame(height: compact ? 17 : 28)
                .animation(reduceMotion || dimmed ? nil : .easeOut(duration: 0.22), value: state.audioLevel)
            }
        }
        .foregroundStyle(glacier)
        .accessibilityHidden(true)
    }

    private func height(_ index: Int) -> CGFloat {
        let peak: CGFloat = limited ? 13 : compact ? 16 : 26
        let shape: [CGFloat] = limited ? [0.28, 0.61, 1, 0.64, 0.28]
            : state.phase == .speaking ? [0.31, 0.8, 0.52, 1, 0.65, 0.32] : [0.26, 0.5, 0.75, 1, 0.72, 0.46]
        // A static status glyph when no samples are available. Only actual
        // changes in the measured meter drive motion. No timers in the widget.
        let active = state.phase == .listening || state.phase == .speaking
        let level = active ? CGFloat(min(10, state.audioLevel ?? 5)) / 10 : 0
        let amplitude: CGFloat = !active ? 0.28 : (reduceMotion || dimmed ? 0.58 : 0.18 + level * 0.82)
        return 3 + (peak - 3) * shape[index] * amplitude
    }
}

private struct ThinkingMark: View {
    var compact = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isLuminanceReduced) private var dimmed
    var body: some View {
        HStack(spacing: compact ? 2 : 4) {
            ForEach(0..<3, id: \.self) { index in
                Circle().fill(glacier).opacity(0.5 + 0.25 * Double(index))
                    .frame(width: compact ? 4 : 6, height: compact ? 4 : 6)
                    .transition(reduceMotion || dimmed ? .identity :
                        .scale(scale: 0.55).combined(with: .opacity)
                        .animation(.easeOut(duration: 0.23).delay(0.08 * Double(index))))
            }
        }.accessibilityHidden(true)
    }
}

private struct IslandBrand: View {
    let state: IslandState
    let stale: Bool

    var body: some View {
        Group {
            if state.canStopIslandVoice {
                Button(intent: EndMaxVoiceIntent()) { mark }
                    .buttonStyle(.plain).accessibilityLabel("Stop Max conversation")
            } else if stale || state.camera != nil || state.thought != nil || state.activeVoice {
                mark.accessibilityElement(children: .ignore).accessibilityLabel("Max")
            } else if let url = state.additionalReplyURL {
                Link(destination: url) {
                    HStack(spacing: 4) {
                        IslandLogo(width: 22)
                        Text("Read").lineLimit(1).font(.caption.weight(.semibold)).foregroundStyle(glacier)
                    }.frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
                }.accessibilityLabel("Read Max’s reply")
            } else {
                Button(intent: ActivateMaxIntent()) { mark }
                    .buttonStyle(.plain).accessibilityLabel("Talk to Max")
            }
        }
    }

    private var mark: some View {
        IslandLogo(width: 22)
            .frame(width: 44, height: 44)
            .contentShape(Rectangle())
    }
}

private struct IslandStatus: View {
    let state: IslandState
    let stale: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let status = stale ? "Update needed" : state.islandLabel
        Text(status)
            .font(.caption.weight(.semibold))
            .foregroundStyle(glacier)
            .multilineTextAlignment(.trailing)
            .lineLimit(2)
            .minimumScaleFactor(0.84)
            .dynamicTypeSize(...DynamicTypeSize.accessibility2)
            .frame(minHeight: 44, alignment: .trailing)
            .contentTransition(reduceMotion ? .identity : .opacity)
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: status)
            .accessibilityLabel(state.activeVoice && state.toolCard != nil && !stale
                                 ? status + ", " + state.phase.label : status)
    }
}

/// Same regions as the system expansion. Only the Lock Screen or a test host
/// composes its own header row. WidgetKit positions the real Island header.
struct IslandPresentation: View {
    let state: MaxAttr.ContentState
    let stale: Bool
    let lockScreen: Bool
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                IslandBrand(state: state, stale: stale)
                Spacer(minLength: 0)
                IslandStatus(state: state, stale: stale)
            }
            IslandDetails(state: state, stale: stale, lockScreen: lockScreen)
                .padding(.leading, 10)
        }
        .padding(.leading, lockScreen ? 8 : 4)
        .padding(.trailing, lockScreen ? 18 : 14)
        .padding(.bottom, typeSize.isAccessibilitySize ? 6 : 12)
        .background(Color.black)
    }
}

private struct IslandDetails: View {
    let state: IslandState
    let stale: Bool
    let lockScreen: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize

    private var connected: Bool {
        !stale && IslandState.recentMac(state.macLastActive, at: .now)
    }

    var body: some View {
        content
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .dynamicTypeSize(...DynamicTypeSize.accessibility2)
            .foregroundStyle(.white)
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.22), value: state.islandLabel)
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: stale)
    }

    @ViewBuilder private var content: some View {
        if stale {
            // Don't leave confirmations, stale times or actionable draft links
            // on screen when iOS suspended the app before its cleanup task ran.
            lines("Open Max for an update", detail: state.canStopIslandVoice ? "Tap Max to stop" : nil)
        } else if let thought = state.thought {
            thoughtDetails(thought)
        } else if let camera = state.camera {
            HStack(spacing: 10) {
                lines(camera.result ?? (camera.stage == .captured ? "Open Max to identify" : camera.stage.label))
                if !lockScreen, let url = camera.thumbnailURL, let photo = UIImage(contentsOfFile: url.path) {
                    Image(uiImage: photo).resizable().scaledToFill().frame(width: 52, height: 48)
                        .clipShape(RoundedRectangle(cornerRadius: 9)).accessibilityHidden(true)
                }
            }.privacySensitive()
        } else if let card = state.toolCard, state.phase != .interrupted || card.kind == .offline {
            task(card)
        } else if let mail = state.emailAlert, !state.activeVoice {
            HStack {
                lines("\(mail.count) unread", detail: "Open Max to review")
                review("Review", url: URL(string: "maxapp://inbox"), label: "Review inbox in Max")
            }.privacySensitive()
        } else if state.showsNudge {
            HStack {
                lines("Email follow-up", detail: "\(state.pendingEmails ?? 0) still open")
                review("Review", url: URL(string: "maxapp://commitments"), label: "Review email commitments")
            }.privacySensitive()
        } else {
            voice
        }
    }

    private var voice: some View {
        let copy = state.voiceLines
        return HStack(spacing: 8) {
            if state.isStandby && connected {
                lines("MacBook connected", detail: "Tap Max to speak")
            } else {
                lines(copy.title, detail: copy.detail, highlight: state.phase == .listening)
                    .privacySensitive(state.hasSnippet)
            }
            if state.activeVoice {
                if state.canStopIslandVoice {
                    // The waveform doubles as a large, accessible stop target.
                    Button(intent: EndMaxVoiceIntent()) {
                        HStack(spacing: 6) {
                            if !typeSize.isAccessibilitySize { VoiceMark(state: state) }
                            Text("Stop").font(.caption.weight(.semibold)).foregroundStyle(glacier)
                        }.frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
                    }.buttonStyle(.plain).accessibilityLabel("Stop Max conversation")
                } else if typeSize <= .accessibility1 {
                    VoiceMark(state: state)
                }
            } else if let id = state.replyID {
                readReply(id)
            } else if state.showsKeyboard && !connected, let url = URL(string: "maxapp://type") {
                Link("Type", destination: url)
                    .font(.subheadline.weight(.medium)).foregroundStyle(glacier)
                    .frame(minWidth: 44, minHeight: 44).accessibilityLabel("Type to Max")
            }
        }
    }

    private func lines(_ title: String, detail: String? = nil, highlight: Bool = false) -> some View {
        let secondary = detail?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        // Allow two lines above a highlighted time at accessibility sizes.
        // At the largest sizes give the entire width to the transcript.
        let wraps = secondary.isEmpty || (highlight && typeSize.isAccessibilitySize)
        return VStack(alignment: .leading, spacing: typeSize.isAccessibilitySize ? 1 : 3) {
            Text(title)
                .font(highlight && typeSize > .accessibility1 ? .subheadline.bold() : .headline.bold())
                .lineLimit(wraps ? 2 : 1)
                .minimumScaleFactor(0.88)
                .truncationMode(state.phase == .listening && !wraps && state.toolCard == nil ? .head : .tail)
                .contentTransition(reduceMotion ? .identity : .opacity)
            if !secondary.isEmpty {
                Text(secondary).font(typeSize > .accessibility1 ? .footnote : .subheadline)
                    .foregroundStyle(highlight ? glacier : secondaryInk)
                    .lineLimit(typeSize.isAccessibilitySize ? 1 : 2)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private func readReply(_ id: UUID) -> some View {
        if let url = URL(string: "maxapp://island-reply/\(id.uuidString)") {
            Link("Read", destination: url).font(.subheadline.weight(.semibold))
                .foregroundStyle(glacier).frame(minWidth: 44, minHeight: 44)
                .accessibilityLabel("Read Max’s reply")
        }
    }

    @ViewBuilder private func review(_ text: String, url: URL?, label: String) -> some View {
        if let url {
            Link(destination: url) {
                HStack(spacing: 5) {
                    if !typeSize.isAccessibilitySize { Text(text).lineLimit(1) }
                    Image(systemName: "arrow.up.right").imageScale(.small)
                }
                .font(.subheadline.bold()).foregroundStyle(.black)
                .padding(.horizontal, 13).frame(minWidth: 44, minHeight: 30)
                .background(glacier, in: Capsule())
                .frame(minHeight: 44).contentShape(Rectangle())
            }.accessibilityLabel(Text(label)).layoutPriority(1)
        }
    }

    @ViewBuilder private func task(_ card: IslandState.ToolCard) -> some View {
        if let draft = card.draft {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Email draft").font(.headline.bold()).lineLimit(1)
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 6) {
                            field("To", ready: draft.recipient)
                            field("Subject", ready: draft.subject)
                            field("Body", ready: draft.body)
                        }.fixedSize(horizontal: true, vertical: false)
                        Text(draft.complete ? "Ready for review" :
                             !draft.recipient ? "Need recipient" : !draft.subject ? "Need subject" : "Need body")
                            .font(.caption).foregroundStyle(secondaryInk).lineLimit(2)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
                if draft.complete {
                    review("Review", url: state.islandURL(stale: false), label: "Review and edit email in Mail")
                } else if state.activeVoice { VoiceMark(state: state) }
            }
        } else if let recap = card.recap, let url = URL(string: "maxapp://day") {
            Link(destination: url) {
                VStack(spacing: 6) {
                    recapRow(recap.openTitle ?? "Still open", count: recap.open, done: false)
                    recapRow(recap.doneTitle ?? "Completed", count: recap.done, done: true)
                }.frame(minHeight: 44)
            }.privacySensitive()
        } else if card.kind == .directions {
            DirectionsPreview(card: card, lockScreen: lockScreen)
        } else if card.kind == .mac {
            lines(card.macStatusDisabled == true ? "MacBook status off" :
                (connected ? "MacBook connected" : "No recent MacBook check-in"))
        } else {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 3) {
                    lines(card.line1.isEmpty ? card.islandStatus : card.line1,
                          detail: card.line2, highlight: card.awaitingConfirmation == true)
                    if let url = card.attributionURL, url.scheme == "https" {
                        Link("Weather data by Apple", destination: url)
                            .font(.caption2).foregroundStyle(glacier)
                    }
                }.privacySensitive()
                accessory(card)
            }
        }
    }

    @ViewBuilder private func accessory(_ card: IslandState.ToolCard) -> some View {
        if card.kind == .uber {
            review("Open", url: IslandState.ToolCard.rideURL, label: "Open Uber to choose a ride")
        } else if card.brainID != nil || card.callRequestID != nil {
            review(card.brainID == nil ? "Call" : "Review", url: state.islandURL(stale: false),
                   label: card.brainID == nil ? "Review call in Max" : "Review in Max Brain")
        } else if card.awaitingConfirmation == true {
            if state.activeVoice { VoiceMark(state: state) }
        } else if card.reminderStage == .setting {
            ThinkingMark()
        } else if card.reminderStage == .set || card.kind == .completion {
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 28, weight: .medium)).foregroundStyle(glacier)
                .transition(reduceMotion ? .identity : .scale(scale: 0.9).combined(with: .opacity))
                .accessibilityHidden(true)
        } else if let end = card.countdownUntil, end > Date.now {
            Text(timerInterval: min(Date.now, end)...end, countsDown: true)
                .font(.headline.monospacedDigit()).foregroundStyle(glacier)
                .frame(maxWidth: 100).accessibilityLabel("Time remaining")
        } else {
            Image(systemName: card.kind == .memory || card.kind == .thought ? "bookmark.fill" : card.iconName)
                .font(.title3.weight(.medium)).foregroundStyle(glacier).accessibilityHidden(true)
        }
    }

    private func field(_ title: LocalizedStringKey, ready: Bool) -> some View {
        HStack(spacing: 3) {
            Image(systemName: ready ? "checkmark.circle.fill" : "circle")
                .foregroundStyle(ready ? glacier : secondaryInk)
            Text(title).lineLimit(1)
        }.font(.caption).accessibilityElement(children: .combine)
            .accessibilityValue(ready ? "Complete" : "Needed")
    }

    private func recapRow(_ text: String, count: Int, done: Bool) -> some View {
        HStack(spacing: 6) {
            Image(systemName: done ? "checkmark.circle.fill" : "circle")
                .foregroundStyle(glacier).accessibilityHidden(true)
            Text(text).font(.subheadline.weight(.medium)).lineLimit(1)
            Spacer(minLength: 2)
            Text(done ? "\(count) done" : "\(count) open").font(.caption)
                .foregroundStyle(secondaryInk).layoutPriority(1)
        }.accessibilityElement(children: .combine)
    }

    private func thoughtDetails(_ thought: IslandState.ThoughtCaptureState) -> some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 3) {
                if let start = thought.startedAt {
                    Text(start, style: .timer).font(.headline.monospacedDigit())
                        .accessibilityLabel("Recording duration")
                } else { Text("Save thought?").font(.headline) }
                if state.hasSnippet { Text(state.snippet).font(.caption).lineLimit(2).privacySensitive() }
            }.frame(maxWidth: .infinity, alignment: .leading)
            if thought.startedAt != nil {
                Button(intent: ReviewIslandThoughtIntent(id: thought.id, action: "review")) {
                    Text("Stop and review").frame(minHeight: 44)
                }
            } else {
                Button(intent: ReviewIslandThoughtIntent(id: thought.id, action: "save")) {
                    Text("Save").frame(minWidth: 44, minHeight: 44)
                }
                Button(intent: ReviewIslandThoughtIntent(id: thought.id, action: "discard")) {
                    Text("Discard").frame(minWidth: 44, minHeight: 44)
                }
            }
        }.font(.caption.weight(.semibold)).buttonStyle(.plain).tint(glacier)
    }
}

/// MapKit work belongs to the host. Never request permission, route, or
/// manufacture a substitute path from within the widget extension.
private struct DirectionsPreview: View {
    let card: IslandState.ToolCard
    let lockScreen: Bool
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        Group {
            if let maps = card.safeMapsURL {
                Link(destination: maps) { layout }
                    .accessibilityHint("Open directions in Apple Maps")
            } else {
                layout
            }
        }
        .privacySensitive()
    }

    private var layout: some View {
        HStack(spacing: 2) {
            if let image = preview {
                VStack(alignment: .leading, spacing: 3) {
                    Text(card.line1).font(.headline.bold()).lineLimit(2).minimumScaleFactor(0.88)
                    if let summary = card.routeSummary, !summary.isEmpty {
                        Text(summary).font(.subheadline).foregroundStyle(secondaryInk).lineLimit(1)
                    } else if !card.line2.isEmpty, card.line2 != card.line1 {
                        Text(card.line2).font(.subheadline).foregroundStyle(secondaryInk).lineLimit(2)
                    }
                    if !typeSize.isAccessibilitySize {
                        if lockScreen, let arrival = card.routeArrival {
                            Text("ETA \(arrival, style: .time)").font(.caption).foregroundStyle(glacier)
                        } else if let next = card.routeInstruction, !next.isEmpty {
                            Text(next).font(.caption).foregroundStyle(glacier).lineLimit(1)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityElement(children: .combine)
                Image(uiImage: image).resizable().scaledToFit()
                    .frame(width: 118, height: 70)
                    .mask {
                        // Feather the streets into the black edges, preserving the
                        // bottom strip where MapKit places its attribution.
                        ZStack {
                            LinearGradient(stops: [.init(color: .clear, location: 0),
                                .init(color: .black, location: 0.22),
                                .init(color: .black, location: 0.93),
                                .init(color: .clear, location: 1)],
                                startPoint: .leading, endPoint: .trailing)
                                .mask {
                                    LinearGradient(stops: [.init(color: .clear, location: 0),
                                        .init(color: .black, location: 0.12)],
                                        startPoint: .top, endPoint: .bottom)
                                }
                            LinearGradient(stops: [.init(color: .clear, location: 0.49),
                                .init(color: .black, location: 0.71)],
                                startPoint: .top, endPoint: .bottom)
                                .mask {
                                    LinearGradient(stops: [.init(color: .clear, location: 0),
                                        .init(color: .black, location: 0.04),
                                        .init(color: .black, location: 0.96),
                                        .init(color: .clear, location: 1)],
                                        startPoint: .leading, endPoint: .trailing)
                                }
                        }
                        .mask {
                            LinearGradient(stops: [.init(color: .black, location: 0.95),
                                .init(color: .clear, location: 1)], startPoint: .top, endPoint: .bottom)
                        }
                    }
                    .accessibilityHidden(true)
            } else {
                // A protected image can be unavailable after lock or before
                // MapKit finishes. Never pair directions with the wrong map.
                Text(card.safeMapsURL == nil ? "Map unavailable" : "Open in Apple Maps")
                    .font(.headline).lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if card.safeMapsURL != nil {
                    Image(systemName: "location.fill").font(.title3).foregroundStyle(glacier)
                        .frame(width: 44, height: 44).accessibilityHidden(true)
                }
            }
        }
        .frame(minHeight: 44).contentShape(Rectangle())
    }

    private var preview: UIImage? {
        if let url = card.navigationImageURL, let data = try? Data(contentsOf: url),
           let image = UIImage(data: data, scale: 3) { return image }
        #if MAX_ISLAND_SNAPSHOT_TESTS
        if let id = card.navigationPreview {
            let url = URL.cachesDirectory.appendingPathComponent("MaxIslandTest-\(id.uuidString).jpg")
            return UIImage(contentsOfFile: url.path)
        }
        #endif
        return nil
    }
}
