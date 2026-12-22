import Foundation

/// What the weather was, hour by hour, in past years near home (weather-aware runs, Phase B): whether airports reported
/// a clear sky. Built from NOAA's public hourly reports by `tools/weather/build_clear_hours.py` and shipped in the app,
/// so no location goes anywhere. It describes past weather and is never a forecast.
public struct TypicalWeather: Sendable {
    /// The record speaks for sites within this many kilometres of its airport.
    public static let reach = 100.0
    /// A past stretch is replayed only when at least this share of its dark hours has a report.
    static let enoughReports = 0.9

    public let source: String
    public let firstYear: Int
    public let lastYear: Int
    let latitude: Double
    let longitude: Double
    /// The first hour, and how many follow, in UTC.
    let start: Date
    let hours: Int
    private let known: [UInt8]
    private let clear: [UInt8]

    private struct Header: Decodable {
        let source: String, start: Date, hours: Int, firstYear: Int, lastYear: Int, latitude: Double, longitude: Double
    }

    /// nil when the data is not such a record or is cut short.
    public init?(data: Data) {
        let bytes = [UInt8](data)
        guard bytes.count > 8, Array(bytes[0..<4]) == Array("CLR1".utf8) else { return nil }
        let length = (0..<4).reduce(0) { $0 | Int(bytes[4 + $1]) << (8 * $1) }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard bytes.count >= 8 + length, let h = try? decoder.decode(Header.self, from: Data(bytes[8..<8 + length])) else { return nil }
        let row = (h.hours + 7) / 8, at = 8 + length
        guard h.hours > 0, bytes.count == at + 2 * row else { return nil }
        source = h.source
        firstYear = h.firstYear
        lastYear = h.lastYear
        latitude = h.latitude
        longitude = h.longitude
        start = h.start
        hours = h.hours
        known = Array(bytes[at..<at + row])
        clear = Array(bytes[(at + row)...])
    }

    /// Whether the record speaks for a site. Elsewhere the app has no typical weather, and says so.
    public func covers(_ site: Site) -> Bool {
        let degrees = AstroMath.separation(lon1: site.observer.longitude, lat1: site.observer.latitude, lon2: longitude, lat2: latitude)
        return degrees * 111.2 <= Self.reach
    }

    /// Clear or not at a moment, by the nearest full hour; nil without a report.
    func isClear(at date: Date) -> Bool? {
        let i = Int((date.timeIntervalSince(start) / 3600).rounded())
        guard i >= 0, i < hours, known[i / 8] >> (i % 8) & 1 == 1 else { return nil }
        return clear[i / 8] >> (i % 8) & 1 == 1
    }

    /// The share of dark hours that is clear around each night's date: every past year, two weeks to either side.
    static func clearShares(_ years: [PastYear], nights count: Int) -> [Double] {
        let clear = (0..<count).map { k in years.reduce(0) { $0 + $1.clear[k].count { $0 } } }
        let dark = (0..<count).map { k in years.reduce(0) { $0 + $1.clear[k].count } }
        return (0..<count).map { k in
            let near = max(k - 14, 0)...min(k + 14, count - 1)
            return Double(clear[near].reduce(0, +)) / Double(max(dark[near].reduce(0, +), 1))
        }
    }

    /// One past year's weather laid over the coming nights: which dark steps were clear on the same dates.
    struct PastYear: Sendable {
        /// The year the first night falls in.
        let year: Int
        /// Per night and dark step of the season sky. An hour without a report is not clear.
        let clear: [[Bool]]
    }

    /// The past years whose record covers at least the first `needed` of the sky's first `count` nights. Nights past the
    /// record's end take the same dates a year earlier.
    func pastYears(over sky: SeasonSky, nights count: Int, needed: Int) -> [PastYear] {
        guard let first = sky.nights.first?.noon else { return [] }
        var local = Calendar(identifier: .gregorian), utc = Calendar(identifier: .gregorian)
        local.timeZone = sky.site.timeZone
        utc.timeZone = TimeZone(identifier: "UTC")!
        let day = local.dateComponents([.year, .month, .day], from: first)
        guard let here = utc.date(from: day), let year = day.year else { return [] }
        let end = start.addingTimeInterval(Double(hours) * 3600), nights = sky.nights.prefix(count)
        return (firstYear...lastYear).compactMap { y in
            var then = day
            then.year = y
            if day.month == 2, day.day == 29 { then.day = 28 }
            guard y < year, let there = utc.date(from: then) else { return nil }
            let back = here.timeIntervalSince(there)
            let covered = nights.prefix { $0.noon.addingTimeInterval(86_400 - back) <= end }.count
            guard covered >= min(needed, nights.count) else { return nil }
            var dark = 0, reported = 0
            let clear = nights.enumerated().map { k, n in
                let back = k < covered ? back : back + 365 * 86_400
                return n.lst.indices.map { i in
                    let was = isClear(at: n.time(step: i)!.addingTimeInterval(SeasonSky.stepMinutes * 30 - back))
                    dark += 1
                    if was != nil { reported += 1 }
                    return was ?? false
                }
            }
            return Double(reported) >= Self.enoughReports * Double(dark) ? PastYear(year: y, clear: clear) : nil
        }
    }
}

/// The past years laid over the coming year of one site: what `RunFinish` replays and `SeasonPressure` counts on. Built once
/// a day for a site, beside its season sky.
public struct TypicalNights: Sendable {
    /// A past year must reach this many nights ahead in the record.
    static let neededNights = 180

    public let sky: SeasonSky
    let years: [TypicalWeather.PastYear]
    /// `TypicalWeather.clearShares`, per night of the sky.
    let clearShares: [Double]

    /// nil where the record has nothing to say.
    public init?(_ typical: TypicalWeather, sky: SeasonSky) {
        guard typical.covers(sky.site) else { return nil }
        years = typical.pastYears(over: sky, nights: sky.nights.count, needed: Self.neededNights)
        guard !years.isEmpty else { return nil }
        self.sky = sky
        clearShares = TypicalWeather.clearShares(years, nights: sky.nights.count)
    }
}
