import CoreLocation
import MapKit
import UIKit

/// Bound both network waits and foreground-only snapshot delivery. Finishing
/// the stream also releases the caller if MapKit never calls back on cancel.
@MainActor
enum NavigationRequest {
    static func run<Value>(seconds: TimeInterval, start: (@escaping (Value?) -> Void) -> Void,
                           cancel: () -> Void) async -> Value? {
        guard seconds > 0, !Task.isCancelled else { return nil }
        let (results, output) = AsyncStream<Value>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let timeout = Task {
            do { try await Task.sleep(for: .seconds(seconds)) } catch { return }
            output.finish()
        }
        defer {
            timeout.cancel()
            output.finish()
            cancel()
        }
        start { value in
            if let value { output.yield(value) }
            output.finish()
        }
        for await result in results { return Task.isCancelled ? nil : result }
        return nil
    }
}

/// A short-lived driving preview. Apple Maps owns the actual trip after a tap.
/// Nothing here stores a visited place, starts background tracking or sends a
/// location to Max's model provider.
@MainActor
final class NavigationPreviewService: NSObject, CLLocationManagerDelegate {
    static let shared = NavigationPreviewService()

    struct Preview {
        let title: String
        let url: URL
        let estimate: String?

        // Speech can use a cloud provider. Keep the destination, origin and
        // maneuver out of its input and out of reusable voice history.
        var spoken: String { "I found it. Tap for directions in Apple Maps." }
    }

    enum Issue: String, Error {
        case invalid = "Give me a destination or a full address."
        case unavailable = "I couldn’t look up that location. Try a full address."
        case location = "I couldn’t get a recent location. Check location access in Max or give me an address."
        case nearby = "No nearby match within 10 km. Try a neighborhood or full address."
        case ambiguous = "More than one place matches. Include the city or full address."
        case changed = "That directions request is no longer active."
    }

    private let location = CLLocationManager()
    private var requestID: UUID?
    private var usesLocation = false
    private var requiresPreciseLocation = false
    private var updates: Task<Void, Never>?

    private override init() {
        super.init()
        location.delegate = self
    }

    private var authorized: Bool {
        location.authorizationStatus == .authorizedAlways || location.authorizationStatus == .authorizedWhenInUse
    }

    private var canRoute: Bool { authorized && location.accuracyAuthorization == .fullAccuracy }

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        Task { @MainActor [weak self] in
            guard let self, self.usesLocation, let id = self.requestID,
                  !self.authorized || (self.requiresPreciseLocation && !self.canRoute) else { return }
            self.updates?.cancel()
            self.requestID = nil
            LiveActivityService.shared.clearNavigation(id)
        }
    }

    private func valid(_ id: UUID, scope: String) -> Bool {
        !Task.isCancelled && requestID == id && scope != "signed-out" && scope == StorageService.shared.accountScope
    }

    func preview(_ destination: String, requestPermission: Bool = false) async -> Result<Preview, Issue> {
        let query = destination.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty, query.count <= 250 else { return .failure(.invalid) }
        let scope = StorageService.shared.accountScope
        guard !Task.isCancelled, scope != "signed-out" else { return .failure(.changed) }
        let activity = LiveActivityService.shared
        updates?.cancel()
        if let old = requestID { activity.clearNavigation(old) }
        let id = UUID()
        requestID = id
        usesLocation = false

        // A voice intent in the background must never present a permission prompt.
        if requestPermission, location.authorizationStatus == .notDetermined,
           UIApplication.shared.applicationState == .active {
            _ = await LocationAccessService.shared.authorize()
        }
        guard valid(id, scope: scope) else { return .failure(.changed) }
        let search = MKLocalSearch.Request()
        var origin: CLLocation?
        search.naturalLanguageQuery = query
        if let nearby = ToolsService.nearbySearchTerm(query) {
            guard authorized, let here = await CurrentWeatherService.deviceLocation(),
                  (0...3000).contains(here.horizontalAccuracy), authorized,
                  valid(id, scope: scope) else { return .failure(.location) }
            origin = here
            search.naturalLanguageQuery = nearby
            search.region = MKCoordinateRegion(center: here.coordinate, latitudinalMeters: 12000, longitudinalMeters: 12000)
        }
        let lookup = MKLocalSearch(request: search)
        let response: MKLocalSearch.Response? = await NavigationRequest.run(seconds: 6, start: { done in
            lookup.start { match, _ in done(match) }
        }, cancel: lookup.cancel)
        guard let items = response?.mapItems, !items.isEmpty else {
            return .failure(.unavailable)
        }
        guard valid(id, scope: scope) else { return .failure(.changed) }
        let item: MKMapItem
        if let origin {
            guard authorized else { return .failure(.location) }
            let matches = items.compactMap { candidate -> (MKMapItem, CLLocationDistance)? in
                guard let distance = candidate.placemark.location?.distance(from: origin),
                      (0...10000).contains(distance) else { return nil }
                return (candidate, distance)
            }
            guard let closest = matches.min(by: { $0.1 < $1.1 }) else { return .failure(.nearby) }
            item = closest.0
        } else {
            guard let index = Self.uniqueIndex(for: query, in: items.map(\.name)) else { return .failure(.ambiguous) }
            item = items[index]
        }
        guard let url = Self.directionsURL(to: item.placemark.coordinate) else { return .failure(.unavailable) }
        let title = item.name ?? query
        var card = ToolCard(kind: .directions, line1: String(title.prefix(100)),
                            line2: String((item.placemark.title ?? title).prefix(150)), iconName: "map.fill")
        card.navigationID = id
        card.navigationURL = url
        requiresPreciseLocation = canRoute
        usesLocation = origin != nil || requiresPreciseLocation
        if activity.hasActiveIsland { activity.showToolCard(card) }

        // Publish a tappable destination immediately. If location or routing is
        // unavailable, retain a destination-only map without a made-up route.
        let route = await drivingRoute(to: item, card: &card)
        guard valid(id, scope: scope) else { return .failure(.changed) }
        if activity.isShowingNavigation(id) {
            activity.updateNavigation(card)
            updates = Task { [weak self] in
                await self?.refresh(id: id, scope: scope, destination: item, initial: card, route: route)
            }
        }
        return .success(Preview(title: title, url: url, estimate: card.routeSummary))
    }

    // An exact unique place like "Apple Park" takes priority over related
    // search results like its visitor center. Never guess between namesakes.
    static func uniqueIndex(for query: String, in names: [String?]) -> Int? {
        if names.count == 1 { return 0 }
        let exact = names.indices.filter { names[$0]?.localizedCaseInsensitiveCompare(query) == .orderedSame }
        return exact.count == 1 ? exact[0] : nil
    }

    static func directionsURL(to coordinate: CLLocationCoordinate2D) -> URL? {
        guard CLLocationCoordinate2DIsValid(coordinate) else { return nil }
        var components = URLComponents()
        components.scheme = "https"
        components.host = "maps.apple.com"
        components.path = "/"
        components.queryItems = [
            URLQueryItem(name: "daddr", value: "\(coordinate.latitude),\(coordinate.longitude)"),
            URLQueryItem(name: "dirflg", value: "d")
        ]
        return components.url
    }

    private func drivingRoute(to destination: MKMapItem, card: inout ToolCard) async -> MKRoute? {
        guard canRoute, !Task.isCancelled else { return nil }
        let request = MKDirections.Request()
        request.source = .forCurrentLocation()
        request.destination = destination
        request.transportType = .automobile
        let departure = Date()
        request.departureDate = departure
        let planner = MKDirections(request: request)
        let response: MKDirections.Response? = await NavigationRequest.run(seconds: 5, start: { done in
            planner.calculate { answer, _ in done(answer) }
        }, cancel: planner.cancel)
        guard let route = response?.routes.first,
              canRoute, !Task.isCancelled,
              let summary = Self.summary(seconds: route.expectedTravelTime, meters: route.distance) else { return nil }
        card.routeSummary = summary
        card.routeAsOf = departure
        card.routeArrival = departure.addingTimeInterval(route.expectedTravelTime)
        card.routeInstruction = Self.upcomingStep(route.steps.map { ($0.distance, $0.instructions) })
        return route
    }

    static func summary(seconds: TimeInterval, meters: CLLocationDistance) -> String? {
        guard seconds.isFinite, seconds > 0, seconds <= 365 * 86400, meters.isFinite, meters > 0 else { return nil }
        let duration = Duration.seconds(ceil(seconds / 60) * 60)
            .formatted(.units(allowed: [.hours, .minutes], width: .abbreviated))
        let distance = Measurement(value: meters, unit: UnitLength.meters)
            .formatted(.measurement(width: .abbreviated, usage: .road))
        return "\(duration) · \(distance)"
    }

    static func upcomingStep(_ steps: [(CLLocationDistance, String)]) -> String? {
        for (distance, instruction) in steps where distance.isFinite && distance > 0 {
            let text = instruction.trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty { return String(text.prefix(125)) }
        }
        return nil
    }

    private func refresh(id: UUID, scope: String, destination: MKMapItem, initial: ToolCard, route: MKRoute?) async {
        let activity = LiveActivityService.shared
        func visible() -> Bool { valid(id, scope: scope) && activity.isShowingNavigation(id) }
        var card = initial
        var current = route
        // No long-running location stream. At most two additional foreground
        // estimates within the original 90-second card, with no expiry extension.
        for pass in 0...2 {
            if pass > 0 {
                do { try await Task.sleep(for: .seconds(30)) } catch { return }
            }
            guard visible() else { return }
            // MKMapSnapshotter can defer delivery until the next foreground.
            // Never await its image on the voice or chat response path.
            let resumed = UIApplication.shared.applicationState != .active
            if resumed {
                var observation: NSObjectProtocol?
                let active: Bool? = await NavigationRequest.run(seconds: 90 - Double(pass) * 30, start: { done in
                    observation = NotificationCenter.default.addObserver(
                        forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main
                    ) { _ in done(true) }
                }, cancel: {
                    if let observation { NotificationCenter.default.removeObserver(observation) }
                })
                guard active == true, visible() else { return }
            }
            guard UIApplication.shared.applicationState == .active else { continue }
            if (pass > 0 || resumed), requiresPreciseLocation, canRoute {
                card.routeSummary = nil
                card.routeArrival = nil
                card.routeInstruction = nil
                card.routeAsOf = nil
                current = await drivingRoute(to: destination, card: &card)
                guard visible() else { return }
                if current == nil { card.navigationPreview = nil }
                activity.updateNavigation(card)
            }
            guard let image = await NavigationSnapshot.image(destination: destination.placemark.coordinate,
                                                             route: current?.polyline),
                  visible(), UIApplication.shared.applicationState == .active,
                  current == nil || canRoute,
                  let preview = NavigationSnapshot.store(image) else { continue }
            card.navigationPreview = preview
            activity.updateNavigation(card)
            if !usesLocation || !canRoute { return }
        }
    }
}
