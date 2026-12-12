import CoreLocation
import OSLog
import WeatherKit

@MainActor
enum CurrentWeatherService {
    enum Outcome {
        case forecast(String, WeatherCredit)
        case locationUnavailable
        case weatherUnavailable
    }

    private static let logger = Logger(subsystem: "com.gindausd.max", category: "WeatherKit")

    static func deviceLocation() async -> CLLocation? {
        let request = WeatherLocationRequest()
        defer { withExtendedLifetime(request) {} }
        return await request.locate()
    }

    static func lookup(requestPermission: Bool = true) async -> Outcome {
        if !requestPermission {
            let status = CLLocationManager().authorizationStatus
            guard status == .authorizedAlways || status == .authorizedWhenInUse else { return .locationUnavailable }
        }
        guard let location = await deviceLocation(), !Task.isCancelled else {
            return .locationUnavailable
        }
        do {
            let service = WeatherService.shared
            async let credit = weatherCredit(using: service)
            let current = try await service.weather(for: location, including: .current)
            let attribution = try await credit
            let temperature = current.temperature.formatted(.measurement(width: .wide, usage: .weather))
            return .forecast("Right now, it’s \(temperature) near you. Conditions: \(current.condition.description).", attribution)
        } catch {
            if !Task.isCancelled {
                let failure = error as NSError
                logger.error("Current weather failed (\(failure.domain, privacy: .public), code \(failure.code, privacy: .public))")
            }
            return .weatherUnavailable
        }
    }

    enum Period: String { case current, today, tomorrow }

    static func forecast(period: Period, name: String?, savedPlace: PlaceVisit?, requestPermission: Bool) async -> Outcome {
        let location: CLLocation
        var calendar = Calendar.current
        let label: String
        if let name, !name.isEmpty {
            guard name.count <= 180 else { return .locationUnavailable }
            let geocoder = CLGeocoder()
            do {
                let results: [CLPlacemark]
                if let lat = savedPlace?.latitude, let lon = savedPlace?.longitude {
                    location = CLLocation(latitude: lat, longitude: lon)
                    results = (try? await geocoder.reverseGeocodeLocation(location)) ?? []
                } else {
                    results = try await geocoder.geocodeAddressString(name)
                    guard results.count == 1, let resolved = results.first?.location else { return .locationUnavailable }
                    location = resolved
                }
                if let zone = results.first?.timeZone { calendar.timeZone = zone }
                label = results.first?.locality ?? name
            } catch { return .locationUnavailable }
        } else {
            let status = CLLocationManager().authorizationStatus
            guard requestPermission || status == .authorizedAlways || status == .authorizedWhenInUse,
                  let current = await deviceLocation() else { return .locationUnavailable }
            location = current
            label = "your location"
        }
        guard !Task.isCancelled else { return .locationUnavailable }
        do {
            let service = WeatherService.shared
            async let source = weatherCredit(using: service)
            let weather: String
            switch period {
            case .current:
                let current = try await service.weather(for: location, including: .current)
                weather = "\(current.temperature.formatted(.measurement(width: .abbreviated, usage: .weather))), \(current.condition.description) in \(label)."
            case .today, .tomorrow:
                let days = try await service.weather(for: location, including: .daily)
                let offset = period == .today ? 0 : 1
                guard let target = calendar.date(byAdding: .day, value: offset, to: Date()),
                      let day = days.first(where: { calendar.isDate($0.date, inSameDayAs: target) }) else { return .weatherUnavailable }
                let low = day.lowTemperature.formatted(.measurement(width: .abbreviated, usage: .weather))
                let high = day.highTemperature.formatted(.measurement(width: .abbreviated, usage: .weather))
                weather = "\(period == .today ? "Today" : "Tomorrow") in \(label): \(day.condition.description), high \(high), low \(low)."
            }
            return .forecast(weather, try await source)
        } catch { return .weatherUnavailable }
    }

    private static var lastCredit: WeatherCredit?

    private static func weatherCredit(using service: WeatherService) async throws -> WeatherCredit {
        do {
            let source = try await service.attribution
            let credit = WeatherCredit(legalURL: source.legalPageURL,
                                       lightMarkURL: source.combinedMarkLightURL,
                                       darkMarkURL: source.combinedMarkDarkURL)
            lastCredit = credit
            return credit
        } catch {
            let failure = error as NSError
            logger.error("Weather attribution failed (\(failure.domain, privacy: .public), code \(failure.code, privacy: .public))")
            if let lastCredit { return lastCredit }
            throw error
        }
    }


}

@MainActor
private final class WeatherLocationRequest: NSObject, CLLocationManagerDelegate {
    private let manager = CLLocationManager()
    private var result: CheckedContinuation<CLLocation?, Never>?
    private var timeout: Task<Void, Never>?

    func locate() async -> CLLocation? {
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                guard !Task.isCancelled else { continuation.resume(returning: nil); return }
                result = continuation
                manager.desiredAccuracy = kCLLocationAccuracyKilometer
                manager.delegate = self
                advance()
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.finish(nil) }
        }
    }

    private func advance() {
        guard result != nil else { return }
        switch manager.authorizationStatus {
        case .notDetermined:
            manager.requestWhenInUseAuthorization()
        case .authorizedAlways, .authorizedWhenInUse:
            guard timeout == nil else { return }
            timeout = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(12)) } catch { return }
                self?.finish(nil)
            }
            manager.startUpdatingLocation()
        default:
            finish(nil)
        }
    }

    private func finish(_ location: CLLocation?) {
        let continuation = result
        result = nil
        timeout?.cancel()
        timeout = nil
        manager.delegate = nil
        manager.stopUpdatingLocation()
        continuation?.resume(returning: location)
    }

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        Task { @MainActor [weak self] in
            guard let self, self.manager.authorizationStatus != .notDetermined else { return }
            self.advance()
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        let recent = locations.last(where: {
            $0.horizontalAccuracy >= 0 && abs($0.timestamp.timeIntervalSinceNow) <= 120
        })
        guard let recent else { return }
        Task { @MainActor [weak self] in self?.finish(recent) }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        if (error as? CLError)?.code == .locationUnknown { return }
        Task { @MainActor [weak self] in self?.finish(nil) }
    }
}
