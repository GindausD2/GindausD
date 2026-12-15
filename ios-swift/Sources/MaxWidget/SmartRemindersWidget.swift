import SwiftUI
import WidgetKit

private struct SmartRemindersEntry: TimelineEntry {
    let date: Date
    let snapshot: ReminderWidgetSnapshot?
}

private struct SmartRemindersProvider: TimelineProvider {
    func placeholder(in context: Context) -> SmartRemindersEntry {
        let items = ["Call Justin", "Send the update", "Review tomorrow’s schedule"].enumerated().map {
            ReminderWidgetSnapshot.Item(id: "example-\($0.offset)", title: $0.element,
                                        fireDate: Date().addingTimeInterval(Double($0.offset) * 900), completedAt: nil)
        }
        return SmartRemindersEntry(date: .now, snapshot: .init(accessID: "", items: items, expiresAt: nil))
    }

    func getSnapshot(in context: Context, completion: @escaping (SmartRemindersEntry) -> Void) {
        completion(context.isPreview ? placeholder(in: context) : currentEntry())
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<SmartRemindersEntry>) -> Void) {
        let entry = currentEntry()
        let refresh = Date().addingTimeInterval(900)
        let next = min(entry.snapshot?.expiresAt ?? refresh, refresh)
        completion(Timeline(entries: [entry], policy: .after(next)))
    }

    private func currentEntry() -> SmartRemindersEntry {
        SmartRemindersEntry(date: .now, snapshot: ReminderWidgetSnapshot.read())
    }
}

struct SmartRemindersWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: ReminderWidgetSnapshot.kind, provider: SmartRemindersProvider()) { entry in
            SmartRemindersView(entry: entry)
                .containerBackground(for: .widget) {
                    Color(uiColor: .secondarySystemBackground)
                }
        }
        .configurationDisplayName("Max Smart Reminders")
        .description("See your reminders and check them off as you go.")
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge, .accessoryRectangular])
    }
}

private struct SmartRemindersView: View {
    @Environment(\.widgetFamily) private var family
    let entry: SmartRemindersEntry

    private var today: [ReminderWidgetSnapshot.Item] {
        (entry.snapshot?.items ?? []).filter { Calendar.current.isDate($0.fireDate, inSameDayAs: entry.date) }
    }

    private var remaining: [ReminderWidgetSnapshot.Item] {
        (entry.snapshot?.items ?? []).filter { $0.completedAt == nil }
    }

    private var completedToday: [ReminderWidgetSnapshot.Item] {
        today.filter { $0.completedAt != nil }
    }

    private var visible: [ReminderWidgetSnapshot.Item] {
        switch family {
        case .accessoryRectangular: return Array(remaining.prefix(1))
        case .systemSmall: return Array(remaining.prefix(2))
        case .systemLarge: return Array((remaining.filter { $0.fireDate <= entry.date || Calendar.current.isDate($0.fireDate, inSameDayAs: entry.date) } + completedToday).prefix(8))
        default: return Array(remaining.prefix(4))
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: family == .accessoryRectangular ? 2 : 4) {
            HStack(spacing: 5) {
                if family != .accessoryRectangular {
                    MaxLogoView(width: 21).accessibilityHidden(true)
                }
                Text("Reminders").font(.subheadline.weight(.semibold))
                Spacer(minLength: 0)
                if (family == .systemMedium || family == .systemLarge) && !today.isEmpty {
                    Text("\(completedToday.count) of \(today.count) today").font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
            if visible.isEmpty {
                Text(entry.snapshot == nil ? "Open Max to see reminders" : family == .systemLarge ? "No reminders due today" : "All caught up")
                    .font(.caption).foregroundStyle(.secondary)
            }
            ForEach(visible) { item in
                row(item)
            }
            if family == .systemLarge {
                let latest = entry.snapshot?.items.filter { $0.completedAt != nil }
                    .max { ($0.completedAt ?? .distantPast) < ($1.completedAt ?? .distantPast) }
                if let latest, let snapshot = entry.snapshot {
                    Button(intent: ReminderWidgetIntent(item: latest, accessID: snapshot.accessID, undo: true)) {
                        Label("Undo last completion", systemImage: "arrow.uturn.backward").font(.caption)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.blue)
                }
            }
            if family != .accessoryRectangular { Spacer(minLength: 0) }
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .privacySensitive()
        .widgetURL(URL(string: "maxapp://reminders"))
    }

    private func row(_ item: ReminderWidgetSnapshot.Item) -> some View {
        HStack(spacing: 6) {
            if item.completedAt == nil, let snapshot = entry.snapshot {
                Button(intent: ReminderWidgetIntent(item: item, accessID: snapshot.accessID)) {
                    Image(systemName: "circle")
                        .frame(width: 24, height: family == .systemSmall ? 27 : 21)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Complete \(item.title)")
            } else {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(.blue)
                    .frame(width: 24)
                    .accessibilityLabel("Completed")
            }
            Text(item.title).font(.caption)
                .strikethrough(item.completedAt != nil)
                .lineLimit(1)
            Spacer(minLength: 0)
            if family == .systemMedium || family == .systemLarge {
                let dueToday = Calendar.current.isDate(item.fireDate, inSameDayAs: entry.date)
                Text(dueToday ? item.fireDate.formatted(date: .omitted, time: .shortened)
                     : item.fireDate.formatted(date: .abbreviated, time: .omitted))
                    .font(.caption2).foregroundStyle(.secondary).lineLimit(1)
            }
        }
    }
}
