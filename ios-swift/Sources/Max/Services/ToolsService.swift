import MapKit
import CoreLocation
import WeatherKit
import Contacts
import EventKit
import Foundation
import UIKit
import UserNotifications

@MainActor
final class ToolsService {
    static let shared = ToolsService()

    private init() {}

    // MARK: - Tool Executor

    func execute(name: String, input: [String: Any], accountScope: String? = nil, requireReminderConfirmation: Bool = false, userText: String? = nil, fromIsland: Bool = false) async -> String {
        guard !Task.isCancelled, accountScope == nil || accountScope == StorageService.shared.accountScope else {
            return encodeResult(["error": "Your session changed. Please try again."])
        }
        switch name {
        case "propose_life_event":
            guard StorageService.shared.usesSavedMemory, let title = input["title"] as? String,
                  let timestamp = input["occurredAt"] as? String, let date = ISO8601DateFormatter().date(from: timestamp) else { return encodeResult(["error": "Memory must be enabled and the event needs a title and an exact date. Ask for missing details."]) }
            let event = LifeEvent(title: title, person: input["person"] as? String ?? "", place: input["place"] as? String ?? "", occurredAt: date, notes: input["notes"] as? String ?? "")
            guard let id = await LifeMemoryApproval.shared.propose(event, scope: StorageService.shared.accountScope) else { return encodeResult(["error": "Life memory was not saved. The user cancelled or the account/memory setting changed."]) }
            return encodeResult(["success": true, "id": id, "message": "The user reviewed and saved the event. Attendance status is in recall_life_events; do not assume it happened."])
        case "recall_life_events":
            guard StorageService.shared.usesSavedMemory else { return encodeResult(["error": "Memory is paused."]) }
            let formatter = ISO8601DateFormatter()
            let from = (input["from"] as? String).flatMap { formatter.date(from: $0) }
            let until = (input["until"] as? String).flatMap { formatter.date(from: $0) }
            guard input["from"] == nil || from != nil, input["until"] == nil || until != nil,
                  from == nil || until == nil || from! < until! else { return encodeResult(["error": "Use valid ISO dates and an exclusive end later than the start."]) }
            let matches = LifeEvent.matching(StorageService.shared.loadLifeEvents(), query: input["query"] as? String ?? "", from: from, to: until)
            var values: [[String: Any]] = matches.prefix(20).map { event in
                ["id": event.id, "title": event.title, "person": event.person, "place": event.place, "occurredAt": formatter.string(from: event.occurredAt), "notes": String(event.notes.prefix(600)), "attendance": event.attended ? "confirmed_by_user" : "planned_unconfirmed", "source": event.source, "sourceExcerpt": String(event.sourceExcerpt.prefix(600)), "lastReviewed": formatter.string(from: event.updatedAt), "excerptClipped": event.notes.count > 600 || event.sourceExcerpt.count > 600]
            }
            while !values.isEmpty && encodeResult(["events": values]).utf8.count > 20000 { values.removeLast() }
            return encodeResult(["events": values, "totalMatches": matches.count, "moreMatches": values.count < matches.count, "instructions": "Cite the event's source and date. Multiple plausible people require a clarifying question. Planned entries do not prove attendance. No match means insufficient evidence, not that the meeting never happened. If moreMatches is true, ask for narrower dates or keywords. Full evidence is available in the Life Memory timeline."])
        case "get_datetime":
            return getDatetime()
        case "save_note":
            return saveNote(input: input)
        case "get_notes":
            return getNotes()
        case "delete_note":
            return deleteNote(input: input)
        case "remember_fact":
            guard StorageService.shared.usesSavedMemory else {
                return encodeResult(["error": "Memory is paused. This detail was not saved."])
            }
            return encodeResult(["error": "Open the memory review in the conversation to save a fact."])
        case "recall_facts":
            return scopedFacts(input: input, userText: "").0
        case "schedule_reminder":
            return await scheduleReminder(input: input, confirm: requireReminderConfirmation, userText: userText)
        case "get_reminders":
            return getReminders(input: input)
        case "save_place":
            return await savePlace(input: input)
        case "schedule_location_reminder":
            return await scheduleLocationReminder(input: input, confirm: requireReminderConfirmation)
        case "schedule_context_reminder":
            return await scheduleContextReminder(input: input, confirm: requireReminderConfirmation)
        case "get_weather":
            return await getWeather(input: input, fromIsland: fromIsland)
        case "book_flight", "book_uber":
            return encodeResult(["error": "Booking is not available in Max V1."])
        case "compose_email":
            return await composeEmail(input: input)
        case "make_call":
            return await makeCall(input: input)
        case "read_news":
            return await readNews(input: input)
        case "create_calendar_event":
            return await createCalendarEvent(input: input)
        case "get_calendar_events":
            return await getCalendarEvents(input: input, fromIsland: fromIsland)
        case "recall_places":
            return recallPlaces()
        case "preview_navigation":
            return await previewNavigation(input: input)
        case "get_directions":
            return await getDirections(input: input)
        default:
            return encodeResult(["error": "Unknown tool: \(name)"])
        }
    }

    // MARK: - Tool Implementations

    private func getDatetime() -> String {
        let now = Date()
        let isoFormatter = ISO8601DateFormatter()
        isoFormatter.formatOptions = [.withInternetDateTime]

        let humanFormatter = DateFormatter()
        humanFormatter.dateStyle = .full
        humanFormatter.timeStyle = .none

        let timeFormatter = DateFormatter()
        timeFormatter.dateFormat = "h:mm a"

        let result: [String: String] = [
            "iso": isoFormatter.string(from: now),
            "humanDate": humanFormatter.string(from: now),
            "time": timeFormatter.string(from: now),
            "timezone": TimeZone.current.identifier,
            "dayOfWeek": Calendar.current.weekdaySymbols[Calendar.current.component(.weekday, from: now) - 1]
        ]
        return encodeResult(result)
    }

    private func saveNote(input: [String: Any]) -> String {
        guard let title = input["title"] as? String,
              let content = input["content"] as? String else {
            return encodeResult(["error": "Missing title or content"])
        }
        guard let note = StorageService.shared.saveNote(title: title, content: content) else {
            return encodeResult(["error": "The note couldn’t be saved."])
        }
        return encodeResult([
            "success": true,
            "id": note.id,
            "title": note.title,
            "message": "Note '\(title)' saved successfully"
        ])
    }

    private func getNotes() -> String {
        let notes = StorageService.shared.loadNotes()
        let mapped = notes.map { note -> [String: Any] in
            let isoFormatter = ISO8601DateFormatter()
            return [
                "id": note.id,
                "title": note.title,
                "content": note.content,
                "createdAt": isoFormatter.string(from: note.createdAt),
                "updatedAt": isoFormatter.string(from: note.updatedAt)
            ]
        }
        return encodeResult(["notes": mapped, "count": notes.count])
    }

    private func deleteNote(input: [String: Any]) -> String {
        guard let id = input["id"] as? String else {
            return encodeResult(["error": "Missing note ID"])
        }
        guard StorageService.shared.deleteNote(id: id) else { return encodeResult(["error": "That note is no longer saved."]) }
        return encodeResult(["success": true, "message": "Note deleted successfully"])
    }

    func reviewFact(input: [String: Any], userText: String, accountScope: String) async -> String {
        let store = StorageService.shared
        guard store.accountScope == accountScope, !Task.isCancelled, store.usesSavedMemory else {
            return "Memory is paused or the account changed. Nothing was saved."
        }
        guard let key = input["key"] as? String, let value = input["value"] as? String else {
            return "What exact fact would you like me to remember?"
        }
        switch store.resolveFact(key: key, value: value, project: input["project"] as? String, userText: userText) {
        case .clarify(let question):
            return question
        case .review(let proposal):
            guard let id = await FactApproval.shared.request(proposal),
                  store.accountScope == accountScope,
                  let fact = store.recallFacts().first(where: { $0.id == id }) else {
                return "That fact wasn’t saved."
            }
            return "Saved in Memory (\(fact.scopeLabel)): \(fact.key) — \(fact.value)"
        }
    }

    func scopedFacts(input: [String: Any], userText: String) -> (String, [String]) {
        let store = StorageService.shared
        guard store.usesSavedMemory else { return (encodeResult(["message": "Saved memory is paused."]), []) }
        let project = input["project"] as? String
        let key = (input["key"] as? String).map(MemoryIdentity.key)
        let matches = store.memoryLookup(project: project, userText: userText)
            .filter { key == nil || key == "" || MemoryIdentity.key($0.key) == key }
        let projects = Set(store.recallFacts().compactMap(\.project))
        let mentions = projects.filter { MemoryIdentity.mentions($0, in: userText) }
        let projectRequest = project != nil || MemoryIdentity.mentions("project", in: userText)
        if mentions.count > 1 || (mentions.isEmpty && projects.count > 1 && projectRequest) {
            return (encodeResult(["clarify": "Ask which project the user means before answering."]), [])
        }
        if Dictionary(grouping: matches, by: { MemoryIdentity.key($0.key) }).values.contains(where: { $0.count > 1 }) {
            return (encodeResult(["clarify": "Conflicting current facts match. Ask the user to choose or correct them in Memory."]), [])
        }
        let formatter = ISO8601DateFormatter()
        let history = MemoryIdentity.requestsHistory(userText)
        var rows: [[String: Any]] = []
        var references: [String] = []
        for fact in matches.sorted(by: { $0.updatedAt > $1.updatedAt }).prefix(12) {
            var row: [String: Any] = [
                "id": fact.id, "key": fact.key, "value": fact.value, "scope": fact.scopeLabel,
                "updatedAt": formatter.string(from: fact.updatedAt), "source": fact.source ?? "Saved memory"
            ]
            if history {
                row["superseded"] = (fact.revisions ?? []).suffix(4).reversed().map {
                    ["value": $0.value, "supersededAt": formatter.string(from: $0.supersededAt),
                     "status": "historical, no longer current"]
                }
            }
            guard encodeResult(["facts": rows + [row]]).utf8.count <= 12000 else { break }
            rows.append(row)
            references.append(fact.id)
        }
        return (encodeResult(["facts": rows, "message": "These are the saved facts for the requested scope. When empty, say you have no matching saved fact. Do not infer one from old chats, cards, notes, or events."]), references)
    }

    func scheduleConfirmedIslandReminder(title: String, date: Date, scope: String) async -> String? {
        guard StorageService.shared.accountScope == scope, !Task.isCancelled else { return "Your session changed." }
        if StorageService.shared.loadReminders().contains(where: {
            $0.completedAt == nil && $0.title.caseInsensitiveCompare(title) == .orderedSame &&
            abs($0.fireDate.timeIntervalSince(date)) < 1
        }) { return "You already have that reminder at this time." }
        let raw = await scheduleReminder(input: ["title": title, "fireAt": ISO8601DateFormatter().string(from: date)],
                                         requestPermission: false)
        let result = (try? JSONSerialization.jsonObject(with: Data(raw.utf8))) as? [String: Any]
        if result?["success"] as? Bool == true { return nil }
        return result?["error"] as? String ?? "Max couldn’t save the reminder."
    }

    private func scheduleReminder(input: [String: Any], confirm: Bool = false, userText: String? = nil,
                                  requestPermission: Bool = true) async -> String {
        let scope = StorageService.shared.accountScope
        let title = input["title"] as? String ?? "Reminder"
        let body = input["body"] as? String ?? ""
        let minutesStr = input["minutesFromNow"] as? String ?? ""
        let minutes = Double(minutesStr) ?? .nan
        let absoluteDate = (input["fireAt"] as? String).flatMap { ISO8601DateFormatter().date(from: $0) }
        guard !(input["fireAt"] != nil && input["minutesFromNow"] != nil), input["fireAt"] == nil || absoluteDate != nil else {
            return encodeResult(["error": "Choose one valid time: fireAt or minutesFromNow."])
        }
        let delay = absoluteDate.map { $0.timeIntervalSinceNow } ?? minutes * 60
        guard !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, delay.isFinite, delay > 0, delay <= 365 * 86400 else {
            return encodeResult(["error": "Please choose a valid future reminder time within a year."])
        }

        let fireDate = absoluteDate ?? Date().addingTimeInterval(delay)
        let store = StorageService.shared
        var reminder = Reminder(title: title, body: body, fireDate: fireDate)
        var meetingDetail = ""
        if let person = (input["followUpPerson"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) {
            guard confirm, let userText, person.count <= 120, MemoryIdentity.mentions(person, in: userText) else {
                return encodeResult(["error": "Ask the user to name the follow-up recipient in their reminder request. Nothing was scheduled."])
            }
            guard store.usesSavedMemory else {
                return encodeResult(["error": "Turn Saved Memory on to save a personal follow-up. Nothing was scheduled."])
            }
            switch FollowUps.meeting(for: person, events: store.loadLifeEvents()) {
            case .linked(let meeting):
                reminder.followUpPerson = meeting.person
                reminder.followUpMeetingID = meeting.id
                meetingDetail = "\nLinked meeting: \(meeting.title) · \(meeting.occurredAt.formatted(date: .abbreviated, time: .omitted))"
            case .none:
                reminder.followUpPerson = person
                meetingDetail = "\nNo matching saved meeting. This follow-up will be saved without a meeting link."
            case .ambiguous:
                return encodeResult(["error": "More than one saved person matches. Ask the user to restate the reminder with the full name. Nothing was scheduled."])
            }
            meetingDetail = "\nFollow up with \(reminder.followUpPerson ?? person)" + meetingDetail
        }
        if confirm {
            guard await ReminderApprovalService.shared.confirm(reminder, detail: reminder.triggerSummary() + " · " + TimeZone.current.identifier + meetingDetail, scope: scope),
                  !Task.isCancelled, store.accountScope == scope else {
                return encodeResult(["error": "Reminder cancelled. Nothing was scheduled."])
            }
        }
        func followUpStillValid() -> Bool {
            guard reminder.followUpPerson != nil else { return true }
            guard store.usesSavedMemory else { return false }
            guard let id = reminder.followUpMeetingID else { return true }
            return store.loadLifeEvents().contains { $0.id == id && $0.person == reminder.followUpPerson }
        }
        let pendingCard = ToolCard(kind: .reminder, line1: title,
                                   line2: Reminder(title: title, body: body, fireDate: fireDate).triggerSummary(),
                                   iconName: "bell.fill", reminderStage: .setting)
        LiveActivityService.shared.showToolCard(pendingCard)
        defer { LiveActivityService.shared.clearToolCard(matching: pendingCard) }
        let center = UNUserNotificationCenter.current()
        let granted = await ReminderActions.canSchedule(center, requestPermission: requestPermission)
        guard granted else {
            return encodeResult(["error": "Allow notifications in Max’s iPhone settings, then try again."])
        }
        let remaining = fireDate.timeIntervalSinceNow
        guard remaining > 0, !Task.isCancelled, StorageService.shared.accountScope == scope, followUpStillValid() else {
            return encodeResult(["error": "That time has passed or your session changed. Please choose a new reminder time."])
        }

        let id = reminder.id
        let request = ReminderNotifications.request(for: reminder, at: fireDate, scope: scope)

        do {
            try await center.add(request)
            guard !Task.isCancelled, StorageService.shared.accountScope == scope, followUpStillValid() else {
                UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: [id])
                return encodeResult(["error": "Your session changed. Please try again."])
            }
            store.saveReminder(reminder, scope: scope)
            guard store.loadReminders(scope: scope).contains(where: { $0.id == id }) else {
                center.removePendingNotificationRequests(withIdentifiers: [id])
                return encodeResult(["error": "The reminder could not be saved. Nothing was scheduled."])
            }

            LiveActivityService.shared.showToolCard(ToolCard(
                kind: .reminder,
                line1: title,
                line2: reminder.triggerSummary(),
                iconName: "bell.fill",
                reminderStage: .set
            ))

            var result: [String: Any] = [
                "success": true,
                "id": id,
                "title": title,
                "triggerKind": "time",
                "fireAt": ISO8601DateFormatter().string(from: fireDate),
                "timeZone": TimeZone.current.identifier,
                "message": "Saved ‘\(title)’. \(reminder.triggerSummary())"
            ]
            if let person = reminder.followUpPerson {
                result["followUpPerson"] = person
                result["meetingLinked"] = reminder.followUpMeetingID != nil
            }
            return encodeResult(result)
        } catch {
            return encodeResult(["error": "Failed to schedule reminder: \(error.localizedDescription)"])
        }
    }

    private func getReminders(input: [String: Any]) -> String {
        let reminders = StorageService.shared.loadReminders()
        let isoFormatter = ISO8601DateFormatter()
        let today = input["day"] as? String == "today"
        let upcoming = reminders.filter { $0.completedAt == nil && (!today || Calendar.current.isDateInToday($0.fireDate)) }
            .sorted { $0.fireDate < $1.fireDate }
        let mapped = upcoming.prefix(25).map { rem -> [String: Any] in
            [
                "id": rem.id,
                "title": String(rem.title.prefix(160)),
                "body": String(rem.body.prefix(140)),
                "fireDate": isoFormatter.string(from: rem.fireDate)
            ]
        }
        return encodeResult(["reminders": mapped, "count": upcoming.count, "moreResults": upcoming.count > mapped.count])
    }

    private func bookFlight(input: [String: Any]) async -> String {
        guard let origin = input["origin"] as? String,
              let destination = input["destination"] as? String,
              let date = input["date"] as? String else {
            return encodeResult(["error": "Missing origin, destination, or date"])
        }
        let passengers = input["passengers"] as? String ?? "1"

        let originEnc = origin.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? origin
        let destEnc = destination.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? destination
        let kayakURLStr = "https://www.kayak.com/flights/\(originEnc)-\(destEnc)/\(date)/\(passengers)adults"

        await openURL(kayakURLStr)

        await MainActor.run {
            LiveActivityService.shared.showToolCard(ToolCard(
                kind: .flight,
                line1: "\(origin) → \(destination)",
                line2: "\(date) · \(passengers) pax",
                iconName: "airplane"
            ))
        }

        return encodeResult([
            "success": true,
            "message": "Opening flight search for \(origin) → \(destination) on \(date) for \(passengers) passenger(s).",
            "url": kayakURLStr
        ])
    }

    private func bookUber(input: [String: Any]) async -> String {
        guard let pickup = input["pickup"] as? String,
              let dropoff = input["dropoff"] as? String else {
            return encodeResult(["error": "Missing pickup or dropoff"])
        }

        let pickupEnc = pickup.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? pickup
        let dropoffEnc = dropoff.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? dropoff

        let uberDeepLink = "uber://?action=setPickup&pickup[nickname]=\(pickupEnc)&dropoff[nickname]=\(dropoffEnc)"
        let uberWebURL   = "https://m.uber.com/ul/?action=setPickup&pickup[nickname]=\(pickupEnc)&dropoff[nickname]=\(dropoffEnc)"

        let opened = await openURL(uberDeepLink)
        if !opened { await openURL(uberWebURL) }

        await MainActor.run {
            LiveActivityService.shared.showToolCard(ToolCard(
                kind: .uber,
                line1: "\(pickup) → \(dropoff)",
                line2: "Opening Uber…",
                iconName: "car.fill"
            ))
        }

        return encodeResult([
            "success": true,
            "message": "Opening Uber to book a ride from \(pickup) to \(dropoff)."
        ])
    }

    private func composeEmail(input: [String: Any]) async -> String {
        guard let to = input["to"] as? String,
              let subject = input["subject"] as? String,
              let body = input["body"] as? String else {
            return encodeResult(["error": "Missing to, subject, or body"])
        }

        let toEnc      = to.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? to
        let subjectEnc = subject.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? subject
        let bodyEnc    = body.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? body
        let mailtoURL  = "mailto:\(toEnc)?subject=\(subjectEnc)&body=\(bodyEnc)"

        await openURL(mailtoURL)

        await MainActor.run {
            LiveActivityService.shared.showToolCard(ToolCard(
                kind: .email,
                line1: "To: \(to)",
                line2: subject,
                iconName: "envelope.fill"
            ))
        }

        return encodeResult([
            "success": true,
            "message": "Opening email compose to \(to) with subject '\(subject)'."
        ])
    }

    private func makeCall(input: [String: Any]) async -> String {
        let target = [input["phoneNumber"] as? String, input["contactName"] as? String]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }.first { !$0.isEmpty }
        guard let target else {
            return encodeResult(["error": "Provide either phoneNumber or contactName"])
        }
        do {
            try await openPhonePrompt(target: target, scope: StorageService.shared.accountScope)
            return encodeResult(["success": true, "message": "Opened the iPhone call prompt. The call requires the user's confirmation."])
        } catch {
            return encodeResult(["error": error.localizedDescription])
        }
    }

    func openPhonePrompt(target: String, scope: String) async throws {
        func checkScope() throws {
            try Task.checkCancellation()
            guard StorageService.shared.accountScope == scope else {
                throw IslandVoiceTurn.Notice("Your Max account changed. Please try again.")
            }
        }
        try checkScope()
        let number = try await resolvePhoneNumber(target)
        try checkScope()
        guard let url = URL(string: "tel:\(number)"), await UIApplication.shared.open(url) else {
            throw IslandVoiceTurn.Notice("This device couldn’t open the phone call prompt.")
        }
    }

    private static func dialableNumber(_ number: String) -> String? {
        let number = number.trimmingCharacters(in: .whitespacesAndNewlines)
        let digits = CharacterSet(charactersIn: "0123456789")
        let separators = CharacterSet.whitespaces.union(CharacterSet(charactersIn: "-()."))
        let withoutPrefix = number.hasPrefix("+") ? String(number.dropFirst()) : number
        guard withoutPrefix.unicodeScalars.allSatisfy({ digits.contains($0) || separators.contains($0) }) else { return nil }
        let compact = withoutPrefix.components(separatedBy: separators).joined()
        guard !compact.isEmpty, compact.count <= 15 else { return nil }
        return number.hasPrefix("+") ? "+\(compact)" : compact
    }

    private func resolvePhoneNumber(_ target: String) async throws -> String {
        if let number = Self.dialableNumber(target) { return number }
        let store = CNContactStore()
        guard (try? await store.requestAccess(for: .contacts)) == true else {
            throw IslandVoiceTurn.Notice("Allow Contacts access in Settings or tell Max the phone number.")
        }
        let pred = CNContact.predicateForContacts(matchingName: target)
        let keys = [CNContactPhoneNumbersKey] as [CNKeyDescriptor]
        let contacts = try store.unifiedContacts(matching: pred, keysToFetch: keys)
        let numbers = Set(contacts.flatMap(\.phoneNumbers).compactMap { Self.dialableNumber($0.value.stringValue) })
        guard let number = numbers.first else {
            throw IslandVoiceTurn.Notice("I couldn’t find a phone number for \(target). Try the full name or phone number.")
        }
        guard numbers.count == 1 else {
            throw IslandVoiceTurn.Notice("I found more than one number for \(target). Tell Max the specific phone number.")
        }
        return number
    }

    // MARK: - New Tools

    private func readNews(input: [String: Any]) async -> String {
        let topic = (input["topic"] as? String ?? "").lowercased()

        let feedMap: [String: String] = [
            "tech": "technology", "technology": "technology",
            "business": "business", "finance": "business", "economy": "business",
            "world": "world", "international": "world",
            "science": "science_and_environment", "environment": "science_and_environment",
            "health": "health", "medical": "health",
            "sport": "sport", "sports": "sport",
            "entertainment": "entertainment_and_arts", "arts": "entertainment_and_arts",
            "politics": "politics", "political": "politics"
        ]
        let path = feedMap.first(where: { topic.contains($0.key) })?.value
        let feedURLString = path.map { "https://feeds.bbci.co.uk/news/\($0)/rss.xml" }
            ?? "https://feeds.bbci.co.uk/news/rss.xml"
        let feedURL = URL(string: feedURLString)!

        do {
            let (data, _) = try await URLSession.shared.data(from: feedURL)
            let headlines = parseRSSHeadlines(data: data, limit: 5)

            if let first = headlines.first {
                await MainActor.run {
                    LiveActivityService.shared.showToolCard(ToolCard(
                        kind: .news,
                        line1: first,
                        line2: "BBC News",
                        iconName: "newspaper.fill"
                    ))
                }
            }

            return encodeResult([
                "success": true,
                "headlines": headlines,
                "source": "BBC News",
                "topic": topic.isEmpty ? "Top Stories" : topic
            ])
        } catch {
            return encodeResult(["error": "Could not fetch news: \(error.localizedDescription)"])
        }
    }

    private func createCalendarEvent(input: [String: Any]) async -> String {
        guard let title = input["title"] as? String,
              let startISO = input["startISO"] as? String else {
            return encodeResult(["error": "Missing title or startISO"])
        }

        let durationStr = input["durationMinutes"] as? String ?? "60"
        let duration = (Double(durationStr) ?? 60) * 60
        let notes = input["notes"] as? String

        let isoFormatter = ISO8601DateFormatter()
        isoFormatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let isoFormatter2 = ISO8601DateFormatter()
        isoFormatter2.formatOptions = [.withInternetDateTime]

        guard let startDate = isoFormatter.date(from: startISO) ?? isoFormatter2.date(from: startISO) else {
            return encodeResult(["error": "Invalid startISO date format. Use ISO 8601 (e.g. 2026-04-20T15:00:00Z)"])
        }

        let store = EKEventStore()
        let granted: Bool

        if #available(iOS 17.0, *) {
            granted = (try? await store.requestWriteOnlyAccessToEvents()) ?? false
        } else {
            granted = await withCheckedContinuation { continuation in
                store.requestAccess(to: .event) { ok, _ in continuation.resume(returning: ok) }
            }
        }

        guard granted else {
            return encodeResult(["error": "Calendar access denied"])
        }

        let event = EKEvent(eventStore: store)
        event.title = title
        event.startDate = startDate
        event.endDate = startDate.addingTimeInterval(duration)
        event.notes = notes
        event.calendar = store.defaultCalendarForNewEvents

        do {
            try store.save(event, span: .thisEvent)

            let displayFormatter = DateFormatter()
            displayFormatter.dateStyle = .medium
            displayFormatter.timeStyle = .short

            await MainActor.run {
                LiveActivityService.shared.showToolCard(ToolCard(
                    kind: .calendar,
                    line1: title,
                    line2: displayFormatter.string(from: startDate),
                    iconName: "calendar.badge.plus"
                ))
            }

            return encodeResult([
                "success": true,
                "message": "Calendar event '\(title)' created for \(displayFormatter.string(from: startDate))."
            ])
        } catch {
            return encodeResult(["error": "Failed to save event: \(error.localizedDescription)"])
        }
    }

    private func getCalendarEvents(input: [String: Any], fromIsland: Bool) async -> String {
        let scope = StorageService.shared.accountScope
        let days = min(30, max(1, Int(input["daysAhead"] as? String ?? "") ?? 7))
        let today = input["period"] as? String == "today"
        let store = EKEventStore()
        if EKEventStore.authorizationStatus(for: .event) != .fullAccess {
            guard !fromIsland, (try? await store.requestFullAccessToEvents()) == true else {
                return encodeResult(["error": "Open Max and allow full Calendar access to see your schedule."])
            }
        }
        guard !Task.isCancelled, StorageService.shared.accountScope == scope else {
            return encodeResult(["error": "Your session changed."])
        }

        let calendar = Calendar.current
        let now = Date()
        let start = today ? calendar.startOfDay(for: now) : now
        let end = calendar.date(byAdding: .day, value: today ? 1 : days, to: start) ?? start
        let predicate = store.predicateForEvents(withStart: start, end: end, calendars: nil)
        let events = store.events(matching: predicate)
            .sorted { $0.startDate < $1.startDate }

        let displayFormatter = DateFormatter()
        displayFormatter.dateStyle = .medium
        displayFormatter.timeStyle = .short

        let meetingPattern = try? NSRegularExpression(
            pattern: #"https?://[^\s]*(?:zoom\.us|meet\.google\.com|teams\.microsoft\.com)[^\s]*"#
        )

        func extractMeetingLink(from text: String?) -> String? {
            guard let text, let pattern = meetingPattern else { return nil }
            let range = NSRange(text.startIndex..., in: text)
            if let match = pattern.firstMatch(in: text, range: range),
               let swiftRange = Range(match.range, in: text) {
                return String(text[swiftRange])
            }
            return nil
        }

        let mapped: [[String: String]] = events.prefix(20).map { ev in
            var dict: [String: String] = [
                "title": ev.title ?? "Untitled",
                "start": displayFormatter.string(from: ev.startDate),
                "end": displayFormatter.string(from: ev.endDate),
            ]
            if fromIsland { return dict }
            if let loc = ev.location, !loc.isEmpty { dict["location"] = loc }
            // Prefer event URL, then scan notes for meeting link
            let linkSource = ev.url?.absoluteString ?? ev.notes
            if let link = extractMeetingLink(from: linkSource) { dict["meetingLink"] = link }
            if let notes = ev.notes, !notes.isEmpty { dict["notes"] = String(notes.prefix(200)) }
            return dict
        }

        if fromIsland {
            let event = events.first(where: { $0.endDate > now })
            let title = event?.title ?? (today ? "Today’s calendar" : "Upcoming calendar")
            let detail: String
            if let event {
                detail = event.isAllDay ? "All day" : event.startDate.formatted(date: .abbreviated, time: .shortened)
            } else {
                detail = today && !events.isEmpty ? "No more events today" : "No events scheduled"
            }
            LiveActivityService.shared.showToolCard(.init(kind: .calendar, line1: String(title.prefix(100)),
                                                           line2: detail, iconName: "calendar"))
        }
        return encodeResult(["events": mapped, "count": mapped.count, "daysAhead": Int(days)])
    }

    private func recallPlaces() -> String {
        let visits = StorageService.shared.loadPlaceVisits()
            .sorted { $0.visitedAt > $1.visitedAt }
            .prefix(20)
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        let mapped: [[String: String]] = visits.map { v in
            var d: [String: String] = [
                "destination": v.destination,
                "when": formatter.string(from: v.visitedAt)
            ]
            if let p = v.person { d["person"] = p }
            if let n = v.note   { d["note"]   = n }
            return d
        }
        return encodeResult(["visits": mapped, "count": mapped.count])
    }

    static func navigationDestination(in text: String) -> String? {
        let phrase = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let spoken = phrase.replacingOccurrences(of: #"^(?:hey Max[, ]+|Max[, ]+)"#, with: "", options: [.regularExpression, .caseInsensitive])
        let find = #"^(?:find|show me|where is|where's) (?:me )?(?:a |the )?(.+)$"#
        let query = spoken.replacingOccurrences(of: find, with: "$1", options: [.regularExpression, .caseInsensitive])
        if query != spoken, nearbySearchTerm(query) != nil { return query }
        for prefix in ["take me to ", "navigate to ", "directions to ", "give me directions to ",
                       "set navigation to ", "get directions to ", "show me directions to "] where spoken.lowercased().hasPrefix(prefix) {
            let name = spoken.dropFirst(prefix.count).trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: ".!?")))
            if !name.isEmpty { return name }
        }
        return nil
    }

    static func nearbySearchTerm(_ input: String) -> String? {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
        let expression = #"\b(?:near me|nearby|nearest|closest)\b"#
        guard text.range(of: expression, options: [.regularExpression, .caseInsensitive]) != nil else { return nil }
        let name = text.replacingOccurrences(of: expression, with: "", options: [.regularExpression, .caseInsensitive])
            .replacingOccurrences(of: #"^(?:the|a|an)\s+"#, with: "", options: [.regularExpression, .caseInsensitive])
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? nil : name
    }

    func navigationReply(to destination: String) async -> String {
        let raw = await previewNavigation(input: ["destination": destination])
        let result = (try? JSONSerialization.jsonObject(with: Data(raw.utf8))) as? [String: Any]
        if result?["success"] as? Bool == true {
            return "I found \(result?["destination"] as? String ?? destination). Tap Go to open Apple Maps."
        }
        return result?["error"] as? String ?? "Max couldn’t find a map for that destination."
    }

    private func previewNavigation(input: [String: Any]) async -> String {
        let scope = StorageService.shared.accountScope
        guard let raw = input["destination"] as? String else { return encodeResult(["error": "Ask for a destination."]) }
        let destination = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !destination.isEmpty, destination.count <= 250 else { return encodeResult(["error": "Choose a valid destination."]) }
        let request = MKLocalSearch.Request()
        var origin: CLLocation?
        request.naturalLanguageQuery = destination
        if let nearby = Self.nearbySearchTerm(destination) {
            let permission = CLLocationManager().authorizationStatus
            guard permission == .authorizedWhenInUse || permission == .authorizedAlways,
                  let here = await CurrentWeatherService.deviceLocation(),
                  here.horizontalAccuracy <= 3000, !Task.isCancelled,
                  StorageService.shared.accountScope == scope else {
                return encodeResult(["error": "I couldn’t get a recent location. Check location access in Max or give me an address."])
            }
            origin = here
            request.naturalLanguageQuery = nearby
            request.region = MKCoordinateRegion(center: here.coordinate, latitudinalMeters: 12000, longitudinalMeters: 12000)
        }
        do {
            let response = try await MKLocalSearch(request: request).start()
            guard !Task.isCancelled, StorageService.shared.accountScope == scope else { return encodeResult(["error": "Session changed."]) }
            let item: MKMapItem
            if let origin {
                let nearby = response.mapItems.compactMap { candidate -> (MKMapItem, CLLocationDistance)? in
                    guard let distance = candidate.placemark.location?.distance(from: origin),
                          distance <= 10000 else { return nil }
                    return (candidate, distance)
                }
                guard let closest = nearby.min(by: { $0.1 < $1.1 }) else {
                    return encodeResult(["error": "No nearby match within 10 km. Try a neighborhood or full address."])
                }
                item = closest.0
            } else if let match = response.mapItems.first {
                item = match
            } else { return encodeResult(["error": "No matching location. Ask for a more specific address."]) }
            if origin == nil && response.mapItems.count > 1 {
                return encodeResult(["error": "Multiple locations match. Ask for the city or full address.", "matches": response.mapItems.prefix(3).map { $0.placemark.title ?? $0.name ?? destination }])
            }
            let coordinate = item.placemark.coordinate
            let title = item.name ?? destination
            let address = item.placemark.title ?? destination
            var components = URLComponents()
            components.scheme = "https"
            components.host = "maps.apple.com"
            components.path = "/"
            components.queryItems = [URLQueryItem(name: "daddr", value: "\(coordinate.latitude),\(coordinate.longitude)")]
            var card = ToolCard(kind: .directions, line1: String(title.prefix(100)), line2: String(address.prefix(150)), iconName: "map.fill")
            card.navigationURL = components.url
            let options = MKMapSnapshotter.Options()
            options.region = MKCoordinateRegion(center: coordinate, latitudinalMeters: 900, longitudinalMeters: 900)
            options.size = CGSize(width: 144, height: 117)
            options.scale = 2
            async let route = travelEstimate(to: item)
            if let snapshot = try? await MKMapSnapshotter(options: options).start(),
               !Task.isCancelled, StorageService.shared.accountScope == scope,
               let directory = ToolCard.navigationDirectory {
                let point = snapshot.point(for: coordinate)
                let image = UIGraphicsImageRenderer(size: snapshot.image.size).image { _ in
                    snapshot.image.draw(at: .zero)
                    UIColor.systemBlue.setFill()
                    UIBezierPath(ovalIn: CGRect(x: point.x - 6, y: point.y - 6, width: 12, height: 12)).fill()
                    UIColor.white.setStroke()
                    let outline = UIBezierPath(ovalIn: CGRect(x: point.x - 6, y: point.y - 6, width: 12, height: 12))
                    outline.lineWidth = 2
                    outline.stroke()
                }
                if let data = image.jpegData(compressionQuality: 0.75) {
                    let id = UUID()
                    try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                    if (try? data.write(to: directory.appendingPathComponent(id.uuidString + ".jpg"), options: [.atomic, .completeFileProtection])) != nil { card.navigationPreview = id }
                }
            }
            card.routeSummary = await route
            guard !Task.isCancelled, StorageService.shared.accountScope == scope else {
                if let url = card.navigationImageURL { try? FileManager.default.removeItem(at: url) }
                return encodeResult(["error": "Session changed."])
            }
            LiveActivityService.shared.showToolCard(card)
            var result: [String: Any] = ["success": true, "destination": title, "address": address,
                                         "message": "Destination found. Tap Go to open Apple Maps. Navigation has not started."]
            if let estimate = card.routeSummary { result["routeEstimate"] = estimate }
            return encodeResult(result)
        } catch {
            return encodeResult(["error": "Could not look up this location. Try a full address."])
        }
    }

    private func travelEstimate(to destination: MKMapItem) async -> String? {
        // Keep the preview usable when location access or a drivable route is unavailable.
        let authorization = CLLocationManager().authorizationStatus
        guard authorization == .authorizedAlways || authorization == .authorizedWhenInUse else { return nil }
        let request = MKDirections.Request()
        request.source = .forCurrentLocation()
        request.destination = destination
        request.transportType = .automobile
        let directions = MKDirections(request: request)
        guard let route = try? await directions.calculate().routes.first,
              route.expectedTravelTime > 0, route.distance > 0 else { return nil }
        let duration = Duration.seconds(route.expectedTravelTime).formatted(.units(allowed: [.hours, .minutes], width: .abbreviated))
        let distance = Measurement(value: route.distance, unit: UnitLength.meters)
            .formatted(.measurement(width: .abbreviated, usage: .road))
        return "\(duration) · \(distance) by car"
    }

    private func getDirections(input: [String: Any]) async -> String {
        guard let destination = input["destination"] as? String else {
            return encodeResult(["error": "Missing destination"])
        }

        let person = input["person"] as? String
        let note   = input["note"]   as? String

        let encoded = destination.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? destination
        await openURL("maps://?q=\(encoded)")

        // Save to place memory
        StorageService.shared.savePlaceVisit(
            PlaceVisit(destination: destination, person: person, note: note)
        )

        await MainActor.run {
            LiveActivityService.shared.showToolCard(ToolCard(
                kind: .directions,
                line1: destination,
                line2: person.map { "Meeting \($0)" } ?? "Opening Maps…",
                iconName: "map.fill"
            ))
        }

        return encodeResult([
            "success": true,
            "message": "Opening Maps with directions to \(destination)."
        ])
    }

    // MARK: - V1 saved places, weather, and reminder triggers

    private func savePlace(input: [String: Any]) async -> String {
        let scope = StorageService.shared.accountScope
        guard let address = input["address"] as? String, !address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              let name = input["name"] as? String, !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return encodeResult(["error": "Give the place a name and address."])
        }
        do {
            let matches = try await CLGeocoder().geocodeAddressString(address)
            guard matches.count == 1, let coordinate = matches.first?.location?.coordinate else {
                return encodeResult(["error": "That address is ambiguous. Include the street, city, and country."])
            }
            let visit = PlaceVisit(destination: name, note: address, latitude: coordinate.latitude, longitude: coordinate.longitude)
            guard !Task.isCancelled, StorageService.shared.accountScope == scope else { return encodeResult(["error": "Your session changed. Please try again."]) }
            StorageService.shared.savePlaceVisit(visit, scope: scope)
            return encodeResult(["success": true, "id": visit.id, "message": "Saved \(name). This is a saved place, not a detected visit."])
        } catch { return encodeResult(["error": "Couldn't locate that address. Please try a fuller address."]) }
    }

    private func scheduleLocationReminder(input: [String: Any], confirm: Bool = false) async -> String {
        let scope = StorageService.shared.accountScope
        guard let name = input["placeName"] as? String, let title = input["title"] as? String, !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return encodeResult(["error": "Provide a reminder and the name of a saved place."])
        }
        let matches = StorageService.shared.loadPlaceVisits().filter { $0.destination.caseInsensitiveCompare(name) == .orderedSame && $0.latitude != nil && $0.longitude != nil }
        guard matches.count == 1, let place = matches.first, let latitude = place.latitude, let longitude = place.longitude else {
            return encodeResult(["error": "Save a place with a unique name and address first."])
        }
        if confirm {
            let draft = Reminder(title: title, body: "", fireDate: .distantFuture, triggerKind: "location", placeID: place.id)
            guard await ReminderApprovalService.shared.confirm(draft, detail: "When iOS detects arrival at \(place.destination), \(place.note ?? "")", scope: scope), !Task.isCancelled, StorageService.shared.accountScope == scope else { return encodeResult(["error": "Reminder cancelled. Nothing was scheduled."]) }
        }
        guard await LocationAccessService.shared.authorize(), CLLocationManager.isMonitoringAvailable(for: CLCircularRegion.self) else {
            return encodeResult(["error": "Allow location access in iPhone Settings to use arrival reminders."])
        }
        let center = UNUserNotificationCenter.current()
        guard (try? await center.requestAuthorization(options: [.alert, .sound])) == true else { return encodeResult(["error": "Notification permission denied."]) }
        let reminder = Reminder(title: title, body: "Arriving at \(name)", fireDate: .distantFuture,
                                triggerKind: "location", placeID: place.id)
        let id = reminder.id
        do {
            try await center.add(ReminderNotifications.arrivalRequest(for: reminder, latitude: latitude, longitude: longitude))
            guard !Task.isCancelled, StorageService.shared.accountScope == scope else {
                UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: [id])
                return encodeResult(["error": "Your session changed. Please try again."])
            }
            StorageService.shared.saveReminder(reminder, scope: scope)
            return encodeResult(["success": true, "id": id, "title": title, "triggerKind": "location", "placeName": place.destination, "address": place.note ?? "", "message": "I'll remind you when iOS detects your arrival at \(place.destination). Location accuracy and device settings affect delivery."])
        } catch { return encodeResult(["error": "Couldn't save that arrival reminder."]) }
    }

    private func scheduleContextReminder(input: [String: Any], confirm: Bool = false) async -> String {
        let scope = StorageService.shared.accountScope
        guard let context = input["context"] as? String, !context.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              let title = input["title"] as? String, !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return encodeResult(["error": "Provide a named context and a reminder."])
        }
        let reminder = Reminder(title: title, body: "When you check \(context) in Max", fireDate: .distantFuture, triggerKind: "context", contextName: context)
        if confirm {
            guard await ReminderApprovalService.shared.confirm(reminder, detail: reminder.triggerSummary(), scope: scope), !Task.isCancelled, StorageService.shared.accountScope == scope else { return encodeResult(["error": "Reminder cancelled. Nothing was scheduled."]) }
        }
        StorageService.shared.saveReminder(reminder)
        return encodeResult(["success": true, "id": reminder.id, "title": title, "triggerKind": "context", "context": context, "message": "Saved ‘\(title)’. \(reminder.triggerSummary()); it does not monitor your activity."])
    }

    private func getWeather(input: [String: Any], fromIsland: Bool) async -> String {
        let scope = StorageService.shared.accountScope
        let name = (input["placeName"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let period = CurrentWeatherService.Period(rawValue: input["period"] as? String ?? "") ?? .current
        let saved = StorageService.shared.loadPlaceVisits()
        let place = name.flatMap { name in saved.last { $0.destination.caseInsensitiveCompare(name) == .orderedSame } }
        let outcome = await CurrentWeatherService.forecast(period: period, name: name, savedPlace: place,
                                                            requestPermission: !fromIsland)
        guard !Task.isCancelled, StorageService.shared.accountScope == scope else {
            return encodeResult(["error": "Your session changed."])
        }
        switch outcome {
        case .forecast(let text, let credit):
            if fromIsland {
                var card = ToolCard(kind: .weather, line1: name ?? "Local weather", line2: text, iconName: "cloud.sun.fill")
                card.attributionURL = credit.legalURL
                LiveActivityService.shared.showToolCard(card)
            }
            return encodeResult(["forecast": text, "source": "Apple Weather", "attributionURL": credit.legalURL.absoluteString])
        case .locationUnavailable:
            return encodeResult(["error": "I couldn’t find that location. Name a city and country or allow Max to use your location in Settings."])
        case .weatherUnavailable:
            return encodeResult(["error": "Apple Weather is unavailable for that location right now."])
        }
    }

    // MARK: - RSS Parser

    private func parseRSSHeadlines(data: Data, limit: Int) -> [String] {
        let parser = RSSParser()
        let xmlParser = XMLParser(data: data)
        xmlParser.delegate = parser
        xmlParser.parse()
        return Array(parser.headlines.prefix(limit))
    }

    // MARK: - URL Helper

    @discardableResult
    private func openURL(_ urlString: String) async -> Bool {
        guard let url = URL(string: urlString) else { return false }
        return await MainActor.run {
            UIApplication.shared.canOpenURL(url) ? (UIApplication.shared.open(url), true).1 : false
        }
    }

    // MARK: - Encoding Helper

    private func encodeResult(_ dict: [String: Any]) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: dict, options: [.prettyPrinted]),
              let string = String(data: data, encoding: .utf8) else {
            return "{\"error\": \"Encoding failed\"}"
        }
        return string
    }
}

// MARK: - RSS Parser Helper

private final class RSSParser: NSObject, XMLParserDelegate {
    var headlines: [String] = []

    private var currentElement = ""
    private var currentText = ""
    private var insideItem = false
    private var channelTitleSkipped = false

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
        currentElement = elementName
        currentText = ""
        if elementName == "item" { insideItem = true }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        currentText += string
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?,
                qualifiedName qName: String?) {
        if elementName == "title" {
            let text = currentText.trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty {
                if !channelTitleSkipped && !insideItem {
                    // Skip the feed-level channel title
                    channelTitleSkipped = true
                } else if insideItem {
                    headlines.append(text)
                }
            }
        }
        if elementName == "item" { insideItem = false }
        currentText = ""
    }
}

