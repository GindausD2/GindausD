import ActivityKit
import SwiftUI
import WidgetKit

@main
struct MaxMacLiveActivityWidget: Widget {
    private let glacier = Color(red: 0.57, green: 0.81, blue: 0.93)

    var body: some WidgetConfiguration {
        ActivityConfiguration(for: MacRecordingAttributes.self) { context in
            detail(context)
                .padding(12)
                .widgetURL(openMax)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    logo
                }
                DynamicIslandExpandedRegion(.bottom) {
                    detail(context).padding(.horizontal, 6)
                }
            } compactLeading: {
                logo
            } compactTrailing: {
                statusIcon(context.state.phase)
            } minimal: {
                statusIcon(context.state.phase)
                    .accessibilityLabel(status(context))
            }
            .keylineTint(glacier)
            .widgetURL(openMax)
        }
    }

    private let openMax = URL(string: "max-mac://recording")

    private var logo: some View {
        MaxLogoView(width: 22)
            .accessibilityHidden(true)
    }

    private func statusIcon(_ phase: MacRecordingPhase) -> some View {
        let symbol: String
        switch phase {
        case .recording: symbol = "waveform"
        case .transcribing: symbol = "ellipsis"
        case .review: symbol = "text.bubble"
        }
        return Image(systemName: symbol)
            .font(.caption.weight(.semibold))
            .foregroundStyle(glacier)
    }

    private func status(_ context: ActivityViewContext<MacRecordingAttributes>) -> LocalizedStringKey {
        switch context.state.phase {
        case .recording:
            return context.attributes.kind == .meeting ? "Recording meeting" : "Recording thought"
        case .transcribing:
            return "Transcribing on this Mac"
        case .review:
            return "Review meeting notes"
        }
    }

    private func detail(_ context: ActivityViewContext<MacRecordingAttributes>) -> some View {
        HStack(spacing: 8) {
            statusIcon(context.state.phase).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(status(context)).font(.caption.weight(.semibold))
                if context.state.phase == .recording {
                    Text(context.attributes.startedAt, style: .timer)
                        .font(.caption.monospacedDigit())
                        .accessibilityLabel("Recording duration")
                }
            }
            Spacer(minLength: 6)
            if context.state.phase == .recording,
               let stop = URL(string: "max-mac://stop-recording/\(context.attributes.stopToken.uuidString)") {
                Link("Stop", destination: stop)
                    .font(.caption.weight(.semibold))
                    .accessibilityLabel("Stop recording in Max")
            }
        }
    }
}
