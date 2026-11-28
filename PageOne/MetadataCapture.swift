import CoreLocation
import Foundation
import PageOneCore
import WeatherKit

/// Looks up where the user is and the weather there, for a new entry.
/// Every step is optional: no permission, no signal, or no WeatherKit entitlement just means less metadata.
@MainActor
enum MetadataCapture {
    private static let manager = CLLocationManager()

    static func capture(location wantLocation: Bool, weather wantWeather: Bool) async -> (EntryLocation?, EntryWeather?) {
        guard wantLocation || wantWeather, let location = await currentLocation() else { return (nil, nil) }
        async let place = wantLocation ? placeDetails(for: location) : nil
        async let conditions = wantWeather ? weather(at: location) : nil
        return await (place, conditions)
    }

    // MARK: Location

    private static func currentLocation() async -> CLLocation? {
        switch manager.authorizationStatus {
        case .notDetermined:
            manager.requestWhenInUseAuthorization()
            // Wait for the user's answer (up to a minute).
            for _ in 0..<120 {
                try? await Task.sleep(for: .milliseconds(500))
                if manager.authorizationStatus != .notDetermined { break }
            }
        case .denied, .restricted:
            return nil
        default:
            break
        }
        guard isAuthorized else { return nil }
        if let recent = manager.location, recent.timestamp.timeIntervalSinceNow > -300, recent.horizontalAccuracy < 500 {
            return recent
        }
        return await withTaskGroup(of: CLLocation?.self) { group in
            group.addTask {
                do {
                    for try await update in CLLocationUpdate.liveUpdates() {
                        if let location = update.location, location.horizontalAccuracy < 200 { return location }
                    }
                } catch {}
                return nil
            }
            group.addTask {
                try? await Task.sleep(for: .seconds(15))
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first ?? manager.location
        }
    }

    private static var isAuthorized: Bool {
        #if os(macOS)
        manager.authorizationStatus == .authorizedAlways || manager.authorizationStatus == .authorized
        #else
        manager.authorizationStatus == .authorizedWhenInUse || manager.authorizationStatus == .authorizedAlways
        #endif
    }

    private static func placeDetails(for location: CLLocation) async -> EntryLocation {
        var result = EntryLocation(latitude: location.coordinate.latitude, longitude: location.coordinate.longitude)
        if let placemark = try? await CLGeocoder().reverseGeocodeLocation(location).first {
            result.name = placemark.areasOfInterest?.first ?? placemark.name
            result.locality = placemark.locality
            result.region = placemark.administrativeArea
            result.country = placemark.country
        }
        return result
    }

    // MARK: Weather

    /// Needs the WeatherKit capability on a signed build; returns nil otherwise.
    private static func weather(at location: CLLocation) async -> EntryWeather? {
        guard let current = try? await WeatherService.shared.weather(for: location, including: .current) else { return nil }
        return EntryWeather(temperatureCelsius: (current.temperature.converted(to: .celsius).value * 10).rounded() / 10,
                            conditions: current.condition.description,
                            code: current.symbolName,
                            humidity: (current.humidity * 100).rounded() / 100,
                            windKPH: (current.wind.speed.converted(to: .kilometersPerHour).value * 10).rounded() / 10)
    }
}
