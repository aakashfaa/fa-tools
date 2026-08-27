//
//  LocationWeatherService.swift
//  FA Tools
//
//  Best-effort GPS + weather prefill for new reports. Never blocks report
//  creation: if there's no signal or no fix yet, callers just get nil and the
//  weather field stays blank for manual entry (offline-first).
//

import CoreLocation
import Foundation
import Observation

@Observable
final class LocationWeatherService: NSObject, CLLocationManagerDelegate {
    static let shared = LocationWeatherService()

    private let manager = CLLocationManager()
    private(set) var lastLocation: CLLocation?

    private override init() {
        super.init()
        manager.desiredAccuracy = kCLLocationAccuracyHundredMeters
        manager.delegate = self
    }

    func requestLocation() {
        manager.requestWhenInUseAuthorization()
        manager.requestLocation()
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        lastLocation = locations.last
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        print("LocationWeatherService: location error \(error)")
    }

    func fetchWeatherSummary() async -> String? {
        guard let location = lastLocation else { return nil }
        // Skip the attempt entirely when there's no interface at all, rather
        // than waiting out the request's own timeout - keeps the "never
        // blocks report creation" contract fast, not just eventually true.
        guard SyncService.shared.isOnline else { return nil }
        let lat = location.coordinate.latitude
        let lon = location.coordinate.longitude
        guard let url = URL(
            string: "https://api.open-meteo.com/v1/forecast?latitude=\(lat)&longitude=\(lon)&current=temperature_2m,weather_code&temperature_unit=fahrenheit"
        ) else { return nil }

        do {
            // Short, explicit timeout: URLSession.shared's default
            // (60s) would let a degraded-but-not-fully-offline connection
            // (e.g. Wi-Fi joined but no internet) stall report creation for
            // a long time despite the "never blocks" contract above. A dead
            // interface (airplane mode) already fails near-instantly with
            // its own error and isn't affected by this.
            var request = URLRequest(url: url)
            request.timeoutInterval = 5
            let (data, _) = try await URLSession.shared.data(for: request)
            let decoded = try JSONDecoder().decode(OpenMeteoResponse.self, from: data)
            let temp = Int(decoded.current.temperature2m.rounded())
            let condition = Self.condition(forCode: decoded.current.weatherCode)
            return "\(condition), \(temp)\u{00B0}F"
        } catch {
            return nil
        }
    }

    private struct OpenMeteoResponse: Decodable {
        struct Current: Decodable {
            let temperature2m: Double
            let weatherCode: Int
            enum CodingKeys: String, CodingKey {
                case temperature2m = "temperature_2m"
                case weatherCode = "weather_code"
            }
        }
        let current: Current
    }

    private static func condition(forCode code: Int) -> String {
        switch code {
        case 0: return "Clear"
        case 1, 2, 3: return "Partly Cloudy"
        case 45, 48: return "Foggy"
        case 51, 53, 55, 56, 57: return "Drizzle"
        case 61, 63, 65, 66, 67: return "Rain"
        case 71, 73, 75, 77: return "Snow"
        case 80, 81, 82: return "Showers"
        case 85, 86: return "Snow Showers"
        case 95, 96, 99: return "Thunderstorm"
        default: return "Unknown"
        }
    }
}
