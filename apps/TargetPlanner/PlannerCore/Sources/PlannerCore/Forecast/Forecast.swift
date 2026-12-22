import Foundation

/// The Astrospheric v2 variables the app requests. The raw value is both the name sent in
/// `Variables` and the key of that variable in each `HourlyForecast` entry.
public enum ForecastField: String, CaseIterable, Sendable, Codable {
    case cloudCover = "Cloud"                  // % 0–100
    case transparency = "Transparency"         // ~0 best … >27 cloudy (includes smoke)
    case seeing = "Seeing"                     // 1 poor … 5 excellent; 0 = none (cloud). Confirmed 2026-12-13
    case temperature = "Temperature"           // kelvin
    case dewPoint = "DewPoint"                 // kelvin
    case windSpeed = "Wind"                    // m/s
    case windDirection = "WindDirection"       // degrees, 0 = north
}

/// One decoded forecast. Hour n of every series is `utcStart + n hours`.
public struct Forecast: Sendable, Codable, Equatable {
    public var utcStart: Date
    public var modelTime: String?
    /// When the forecast model ran, from Astrospheric's "2026121312" (year, month, day, hour in UTC). Nil when the
    /// text has another shape.
    public var modelRunDate: Date? { modelTime.flatMap(Self.runDate) }

    static func runDate(_ text: String) -> Date? {
        let digits = Array(text.utf8)
        guard digits.count == 10, digits.allSatisfy({ $0 >= 0x30 && $0 <= 0x39 }) else { return nil }
        func number(_ range: Range<Int>) -> Int { range.reduce(0) { $0 * 10 + Int(digits[$1] - 0x30) } }
        let (year, month, day, hour) = (number(0..<4), number(4..<6), number(6..<8), number(8..<10))
        guard (1...12).contains(month), (1...31).contains(day), hour < 24 else { return nil }
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(identifier: "UTC")!
        guard let date = utc.date(from: DateComponents(year: year, month: month, day: day, hour: hour)),
              utc.component(.day, from: date) == day else { return nil }
        return date
    }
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

    /// Seeing on Astrospheric's scale, higher = better (checked against its app, 2026-12-13).
    /// 0 comes with heavy cloud and means "no seeing forecast", so it reads as nil.
    public func seeing(hour: Int) -> Double? {
        value(.seeing, hour: hour).flatMap { $0 > 0 ? $0 : nil }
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

extension Forecast {
    /// Hours of the forecast before that are kept in front of a new one: enough for a whole night and the evening
    /// before it.
    public static let earlierHoursKept = 36

    /// This forecast with the hours just before it taken from `earlier`. Astrospheric answers from about three hours
    /// after its model run, so a download in the night no longer holds the evening. Only an unbroken run of hours
    /// with a cloud value that ends where this forecast starts is taken: a hole would read as an hour with nothing
    /// against it.
    public func extended(with earlier: Forecast, keeping limit: Int = Forecast.earlierHoursKept) -> Forecast {
        let gap = utcStart.timeIntervalSince(earlier.utcStart) / 3600
        let offset = Int(gap.rounded())
        guard offset > 0, abs(gap - Double(offset)) < 1.0 / 60 else { return self }
        var first = offset
        while first > 0, offset - first < limit, earlier.value(.cloudCover, hour: first - 1) != nil { first -= 1 }
        guard first < offset else { return self }
        func joined<T>(_ old: [String: [T?]], _ new: [String: [T?]]) -> [String: [T?]] {
            var out: [String: [T?]] = [:]
            for key in Set(old.keys).union(new.keys) {
                let before = old[key] ?? []
                out[key] = (first..<offset).map { $0 < before.count ? before[$0] : nil } + (new[key] ?? [])
            }
            return out
        }
        var out = self
        out.utcStart = earlier.date(ofHour: first)
        out.series = joined(earlier.series, series)
        out.colors = joined(earlier.colors, colors)
        return out
    }
}

/// Forecast hours that fall on one local calendar day.
public struct ForecastDay: Sendable, Equatable, Identifiable {
    public var day: Date
    public var hours: [Int]
    public var id: Date { day }
}

extension Forecast {
    /// The first `limit` hours grouped by local calendar day, for day breaks in the hourly list (audit B19).
    public func hoursByDay(timeZone: TimeZone, limit: Int = .max) -> [ForecastDay] {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = timeZone
        var out: [ForecastDay] = []
        for hour in 0..<min(hourCount, limit) {
            let day = cal.startOfDay(for: date(ofHour: hour))
            if out.last?.day == day { out[out.count - 1].hours.append(hour) } else { out.append(ForecastDay(day: day, hours: [hour])) }
        }
        return out
    }
}
