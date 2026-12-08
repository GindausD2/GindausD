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
