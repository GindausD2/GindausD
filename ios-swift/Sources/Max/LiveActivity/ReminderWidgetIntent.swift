import AppIntents
import Foundation

// Keep mutations in the app process so widgets and voice use one reminder store.
struct ReminderWidgetIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "Update Max Reminder"
    static var isDiscoverable: Bool { false }
    static let openAppWhenRun = false
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

    @Parameter(title: "Reminder") var reminderID: String
    @Parameter(title: "Widget authorization") var accessID: String
    @Parameter(title: "Undo completion") var undo: Bool

    init() {}

    init(item: ReminderWidgetSnapshot.Item, accessID: String, undo: Bool = false) {
        reminderID = item.id
        self.accessID = accessID
        self.undo = undo
    }

    @MainActor func perform() async throws -> some IntentResult {
        #if MAX_REMINDER_WIDGET
        throw NSError(domain: "Max.Reminder", code: 1, userInfo: [NSLocalizedDescriptionKey: "Open Max and try this again."])
        #else
        let scope = try await IslandVoiceTurn.authorizedScope()
        let storage = StorageService.shared
        guard storage.accountScope == scope, storage.reminderWidgetAccessID == accessID,
              let reminder = storage.loadReminders().first(where: { $0.id == reminderID }) else {
            throw IslandVoiceTurn.Notice("This reminder is no longer available in this widget.")
        }
        if undo {
            if let error = await ReminderActions.undo(reminder, scope: scope, requestPermission: false) {
                throw IslandVoiceTurn.Notice(error)
            }
        } else if !ReminderActions.complete(reminder, scope: scope) {
            throw IslandVoiceTurn.Notice("This reminder changed. Tap the updated widget to try again.")
        }
        if LiveActivityService.shared.hasActiveIsland {
            let title = undo ? "Reminder reopened" : "Reminder completed"
            LiveActivityService.shared.showToolCard(.init(kind: .reminder, line1: title,
                                                           line2: reminder.title, iconName: "checkmark.circle.fill"))
        }
        #endif
        return .result()
    }
}
