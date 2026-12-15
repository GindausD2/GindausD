import Foundation

struct ReminderWidgetSnapshot: Codable {
    static let kind = "MaxSmartReminders"

    struct Item: Codable, Identifiable {
        let id: String
        let title: String
        let fireDate: Date
        let completedAt: Date?
    }

    let accessID: String
    let items: [Item]
    let expiresAt: Date?

    private static var url: URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: "group.com.gindausd.max")?
            .appendingPathComponent("widget-reminders.json")
    }

    static func read() -> Self? {
        guard let url, let data = try? Data(contentsOf: url),
              let snapshot = try? JSONDecoder().decode(Self.self, from: data),
              snapshot.expiresAt.map({ $0 > Date() }) ?? true else { return nil }
        return snapshot
    }

    static func write(_ snapshot: Self?) {
        guard let url else { return }
        guard let snapshot, let data = try? JSONEncoder().encode(snapshot),
              (try? data.write(to: url, options: [.atomic, .completeFileProtection])) != nil else {
            try? FileManager.default.removeItem(at: url)
            return
        }
    }
}
