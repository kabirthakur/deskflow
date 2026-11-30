import Foundation

/// Current weather for the phone page, from Open-Meteo, which needs no account for
/// personal use. Only the configured place is sent.
actor Weather {
    struct Report: Codable, Sendable {
        var place: String
        var temperature: Double
        var code: Int
        var isDay: Bool
        var high: Double
        var low: Double
        /// Today's chance of rain or snow, in percent.
        var rain: Double?
    }

    private struct Place {
        var latitude: Double
        var longitude: Double
        var name: String
    }

    private struct Forecast: Decodable {
        struct Current: Decodable {
            let temperature_2m: Double
            let weather_code: Int
            let is_day: Int
        }
        struct Daily: Decodable {
            let temperature_2m_max: [Double]
            let temperature_2m_min: [Double]
            let precipitation_probability_max: [Double?]?
        }
        let current: Current
        let daily: Daily
    }

    private var saved: Report?
    private var fetchedAt = Date.distantPast
    private var attemptedAt = Date.distantPast

    /// The latest report, fetched again after ten minutes.
    func current() async -> Report? {
        let now = Date()
        guard now.timeIntervalSince(fetchedAt) > 600, now.timeIntervalSince(attemptedAt) > 20 else { return saved }
        attemptedAt = now
        do {
            saved = try await Self.fetch(Self.place())
            fetchedAt = Date()
        } catch {
            log("weather unavailable: \(error.localizedDescription)")
        }
        return saved
    }

    private static func place() -> Place {
        if let text = try? String(contentsOf: Config.weatherPlaceFile, encoding: .utf8) {
            let parts = text.trimmingCharacters(in: .whitespacesAndNewlines)
                .split(separator: ",", maxSplits: 2)
                .map { $0.trimmingCharacters(in: .whitespaces) }
            if parts.count == 3, let latitude = Double(parts[0]), let longitude = Double(parts[1]) {
                return Place(latitude: latitude, longitude: longitude, name: parts[2])
            }
        }
        return Place(latitude: 40.71, longitude: -74.01, name: "New York")
    }

    private static func fetch(_ place: Place) async throws -> Report {
        var components = URLComponents(string: "https://api.open-meteo.com/v1/forecast")!
        components.queryItems = [
            URLQueryItem(name: "latitude", value: String(place.latitude)),
            URLQueryItem(name: "longitude", value: String(place.longitude)),
            URLQueryItem(name: "current", value: "temperature_2m,weather_code,is_day"),
            URLQueryItem(name: "daily", value: "temperature_2m_max,temperature_2m_min,precipitation_probability_max"),
            URLQueryItem(name: "temperature_unit", value: "fahrenheit"),
            URLQueryItem(name: "timezone", value: "auto"),
            URLQueryItem(name: "forecast_days", value: "1")
        ]
        let request = URLRequest(url: components.url!, timeoutInterval: 6)
        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            throw Failure("The weather service did not answer.")
        }
        let forecast = try JSONDecoder().decode(Forecast.self, from: data)
        guard let high = forecast.daily.temperature_2m_max.first,
              let low = forecast.daily.temperature_2m_min.first
        else { throw Failure("The weather service sent no forecast.") }
        return Report(
            place: place.name,
            temperature: forecast.current.temperature_2m,
            code: forecast.current.weather_code,
            isDay: forecast.current.is_day == 1,
            high: high,
            low: low,
            rain: forecast.daily.precipitation_probability_max?.first ?? nil
        )
    }
}
