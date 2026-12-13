import Foundation

/// The Astrospheric v2 variables the app requests. The raw value is both the name sent in
/// `Variables` and the key of that variable in each `HourlyForecast` entry.
public enum ForecastField: String, CaseIterable, Sendable, Codable {
    case cloudCover = "Cloud"                  // % 0–100
    case transparency = "Transparency"         // ~0 best … >27 cloudy (includes smoke)
    case seeing = "Seeing"                     // 0–5 (direction confirmed on device)
    case temperature = "Temperature"           // kelvin
    case dewPoint = "DewPoint"                 // kelvin
    case windSpeed = "Wind"                    // m/s
    case windDirection = "WindDirection"       // degrees, 0 = north
}

/// One decoded forecast. Hour n of every series is `utcStart + n hours`.
public struct Forecast: Sendable, Codable, Equatable {
    public var utcStart: Date
    public var modelTime: String?
    /// Credits this call cost, and credits left, as the server reported them.
    public var creditCost: Int?
    public var creditsRemaining: Int?
    /// Values by field raw name; nil = no data for that hour.
    public var series: [String: [Double?]]
    /// Colour strings by field raw name (if the API sends them), for the seeing check and display.
    public var colors: [String: [String?]]

    public init(utcStart: Date, modelTime: String? = nil, creditCost: Int? = nil, creditsRemaining: Int? = nil,
                series: [String: [Double?]] = [:], colors: [String: [String?]] = [:]) {
        self.utcStart = utcStart
        self.modelTime = modelTime
        self.creditCost = creditCost
        self.creditsRemaining = creditsRemaining
        self.series = series
        self.colors = colors
    }

    /// Number of hours covered by the longest series.
    public var hourCount: Int { series.values.map(\.count).max() ?? 0 }

    public func value(_ field: ForecastField, hour: Int) -> Double? {
        guard let values = series[field.rawValue], hour >= 0, hour < values.count else { return nil }
        return values[hour]
    }

    public func color(_ field: ForecastField, hour: Int) -> String? {
        guard let values = colors[field.rawValue], hour >= 0, hour < values.count else { return nil }
        return values[hour]
    }

    /// The hour index that contains `date`, or nil outside the forecast.
    public func hourIndex(for date: Date) -> Int? {
        let h = Int(floor(date.timeIntervalSince(utcStart) / 3600))
        return h >= 0 && h < hourCount ? h : nil
    }

    public func value(_ field: ForecastField, at date: Date) -> Double? {
        hourIndex(for: date).flatMap { value(field, hour: $0) }
    }

    public func date(ofHour hour: Int) -> Date { utcStart.addingTimeInterval(Double(hour) * 3600) }
}
