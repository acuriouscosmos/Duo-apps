import Foundation

/// The Astrospheric fields the app uses (spec, "Response fields used").
public enum ForecastField: String, CaseIterable, Sendable, Codable {
    case cloudCover = "RDPS_CloudCover"                  // % 0–100
    case transparency = "Astrospheric_Transparency"      // ~0 best … >27 cloudy
    case seeing = "Astrospheric_Seeing"                  // 0–5 (direction confirmed in Phase 1)
    case temperature = "RDPS_Temperature"                // kelvin
    case dewPoint = "RDPS_DewPoint"                      // kelvin
    case windSpeed = "RDPS_WindVelocity"                 // m/s
    case windDirection = "RDPS_WindDirection"            // degrees, 0 = north
}

/// One decoded forecast. Hour n of every series is `utcStart + n hours`.
public struct Forecast: Sendable, Codable, Equatable {
    public var utcStart: Date
    public var modelTime: String?
    public var creditsUsedToday: Int?
    /// Values by field raw name; nil = no data for that hour.
    public var series: [String: [Double?]]
    /// ValueColor strings by field raw name, kept for the seeing-direction check and display.
    public var colors: [String: [String?]]

    public init(utcStart: Date, modelTime: String? = nil, creditsUsedToday: Int? = nil,
                series: [String: [Double?]] = [:], colors: [String: [String?]] = [:]) {
        self.utcStart = utcStart
        self.modelTime = modelTime
        self.creditsUsedToday = creditsUsedToday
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
