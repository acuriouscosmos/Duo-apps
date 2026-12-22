import Foundation
import Testing
@testable import PlannerCore

/// A forecast downloaded in the night starts in the middle of it (Jake, 2026-12-22, 6:30 AM: "NO-GO, clear from
/// 4:03 AM" after a night he imaged through; the download began at 4:00 AM and the evening counted as cloudy).
@Suite struct ForecastNightTests {
    static let t = Thresholds()
    static let night = VerdictTests.night
    static var iso: ISO8601DateFormatter { ISO8601DateFormatter() }

    /// Monday 21 December, 1 PM at home (18:00 UTC), and Tuesday 4 AM (09:00 UTC).
    static let afternoon = iso.date(from: "2026-12-21T18:00:00Z")!
    static let morning = iso.date(from: "2026-12-22T09:00:00Z")!

    static func forecast(from start: Date, hours: Int = 82, cloud: (Int) -> Double? = { _ in 0 }) -> Forecast {
        let h = Array(0..<hours)
        return Forecast(utcStart: start, modelTime: "x", series: [
            "Cloud": h.map(cloud), "Transparency": h.map { _ in 10 }, "Seeing": h.map { _ in 3 },
            "Temperature": h.map { _ in 280 }, "DewPoint": h.map { _ in 270 }, "Wind": h.map { _ in 1 },
            "WindDirection": h.map { _ in 292.5 },
        ], colors: ["Seeing": h.map { _ in "#00ff00" }])
    }

    static func verdict(_ f: Forecast) -> NightVerdict {
        Verdict.evaluate(context: VerdictTests.context(f), forecast: f, rig: .fra400, thresholds: t)
    }

    static func time(_ d: Date) -> String { NightFormatter(timeZone: VerdictTests.est).time(d) }

    // MARK: The hours before a new download

    @Test func aMorningDownloadKeepsTheEvening() throws {
        let f = Self.forecast(from: Self.morning).extended(with: Self.forecast(from: Self.afternoon))
        #expect(f.utcStart == Self.afternoon)
        #expect(f.hourCount == 15 + 82)
        let v = Self.verdict(f)
        #expect(v.level == .go)
        #expect(v.forecastFrom == nil)
        #expect(VerdictText.clear(v.clear, time: Self.time) == "Clear all night")
        // Every hour of the dark window has its bar: 5 PM (dusk 5:58 PM) to 5 AM.
        #expect(v.hours.count == 13)
        #expect(abs(v.goodHours - Self.night.darkHours) < 0.01)
    }

    @Test func theNewDownloadWinsWhereBothHaveAnHour() {
        let f = Self.forecast(from: Self.morning, cloud: { _ in 90 }).extended(with: Self.forecast(from: Self.afternoon))
        #expect(f.value(.cloudCover, at: Self.morning.addingTimeInterval(-60)) == 0)
        #expect(f.value(.cloudCover, at: Self.morning) == 90)
        #expect(f.color(.seeing, hour: 0) == "#00ff00")
        #expect(f.modelTime == "x")
        #expect(VerdictText.clear(Self.verdict(f).clear, time: Self.time) == "Clear until 4:03 AM")
    }

    @Test func onlyAnUnbrokenRunIsKeptAndOnlySoFarBack() {
        let new = Self.forecast(from: Self.morning)
        // The older download ended before the new one starts: a hole would read as good hours.
        #expect(new.extended(with: Self.forecast(from: Self.afternoon, hours: 10)) == new)
        // A missing hour ends the run: hours 9 to 14 stay.
        let holed = new.extended(with: Self.forecast(from: Self.afternoon, cloud: { $0 == 8 ? nil : 0 }))
        #expect(holed.utcStart == Self.afternoon.addingTimeInterval(9 * 3600))
        // Two days back: only the last 36 hours.
        let old = Self.forecast(from: Self.morning.addingTimeInterval(-48 * 3600))
        #expect(new.extended(with: old).utcStart == Self.morning.addingTimeInterval(-36 * 3600))
        // The same start, or a later one, adds nothing.
        #expect(new.extended(with: new) == new)
        #expect(Self.forecast(from: Self.afternoon).extended(with: new) == Self.forecast(from: Self.afternoon))
    }

    // MARK: Nothing kept from before

    @Test func unknownEveningIsNoVerdictInsteadOfNoGo() {
        let v = Self.verdict(Self.forecast(from: Self.morning))
        #expect(v.level == nil)
        #expect(v.clear == nil)
        #expect(v.bestWindow == nil)
        #expect(v.forecastFrom == Self.morning)
        #expect(VerdictText.partial(v, time: Self.time) == "Forecast starts at 4:00 AM; the hours before are unknown")
        // The hours it does have are drawn.
        #expect(v.hours.map(\.start) == [Self.morning, Self.morning.addingTimeInterval(3600)])
    }

    @Test func theKnownHoursStillDecideWhenTheyCan() {
        // From 10 PM: clear for the rest of the night is GO, and the gap is named.
        let late = Self.forecast(from: Self.afternoon.addingTimeInterval(9 * 3600))
        let v = Self.verdict(late)
        #expect(v.level == .go)
        #expect(v.forecastFrom == late.utcStart)
        // A forecast from a few minutes after dusk (6 PM, dusk 5:58) hides nothing worth naming.
        let atDusk = Self.verdict(Self.forecast(from: Self.afternoon.addingTimeInterval(5 * 3600), cloud: { _ in 90 }))
        #expect(atDusk.level == .noGo)
        #expect(atDusk.forecastFrom == nil)
    }

    @Test func aForecastThatEndsInTheNightDrawsItsHours() {
        // Ends at 11 PM: the bars up to there, and NO-GO or better only from what is known, as before.
        let v = Self.verdict(Self.forecast(from: Self.afternoon, hours: 10))
        #expect(v.hours.count == 6)
        #expect(v.forecastFrom == nil)
        #expect(v.level == .go)
    }

    @Test func verdictsWrittenBeforeThisStillRead() throws {
        var v = Self.verdict(Self.forecast(from: Self.morning))
        v.forecastFrom = nil
        let data = try JSONEncoder().encode(v)
        #expect(!String(decoding: data, as: UTF8.self).contains("forecastFrom"))
        #expect(try JSONDecoder().decode(NightVerdict.self, from: data) == v)
    }

    // MARK: The cache

    static func response(from start: Date, hours: Int = 82, cloud: Int) throws -> Data {
        let rows = (0..<hours).map { h -> [String: Any] in
            ["UTCForecastHour": iso.string(from: start.addingTimeInterval(Double(h) * 3600)), "HourOffset": h,
             "Cloud": ["ActualValue": cloud, "ValueColor": "#000000"], "Transparency": ["ActualValue": 10]]
        }
        return try JSONSerialization.data(withJSONObject: ["HourlyForecast": rows])
    }

    static func cache() -> ForecastCache {
        ForecastCache(directory: FileManager.default.temporaryDirectory.appending(path: "ForecastNightTests-\(UUID().uuidString)"))
    }

    @Test func theCacheKeepsTheEveningAcrossDownloadsAndLaunches() throws {
        let cache = Self.cache(), home = Sites.eastProvidence
        let late = Self.iso.date(from: "2026-12-22T03:00:00Z")!     // 10 PM
        try _ = cache.store(raw: Self.response(from: Self.afternoon, cloud: 5), fetchedAt: Self.afternoon, site: home)
        try _ = cache.store(raw: Self.response(from: late, cloud: 10), fetchedAt: late, site: home)
        let entry = try cache.store(raw: Self.response(from: Self.morning, cloud: 60), fetchedAt: Self.morning, site: home)
        #expect(entry.latest.utcStart == Self.morning)
        #expect(entry.latest.hourCount == 82)
        #expect(entry.forecast.utcStart == Self.afternoon)
        #expect(entry.forecast.value(.cloudCover, at: late.addingTimeInterval(-3600)) == 5)
        #expect(entry.forecast.value(.cloudCover, at: late) == 10)
        #expect(entry.forecast.value(.cloudCover, at: Self.morning) == 60)
        #expect(cache.load() == entry)
        // The same model run again changes nothing.
        let again = try cache.store(raw: Self.response(from: Self.morning, cloud: 60), fetchedAt: Self.morning, site: home)
        #expect(again.forecast == entry.forecast)
    }

    @Test func anotherSitesHoursAreNeverUsed() throws {
        let cache = Self.cache()
        try _ = cache.store(raw: Self.response(from: Self.afternoon, cloud: 5), fetchedAt: Self.afternoon, site: Sites.eastProvidence)
        let away = Observer(latitude: 44, longitude: -71.37, elevation: 0)
        let entry = try cache.store(raw: Self.response(from: Self.morning, cloud: 60), fetchedAt: Self.morning, site: away)
        #expect(entry.forecast == entry.latest)
        // Back home: none of the other site's hours are in front.
        let home = try cache.store(raw: Self.response(from: Self.morning, cloud: 7), fetchedAt: Self.morning, site: Sites.eastProvidence)
        #expect(home.forecast.value(.cloudCover, at: Self.morning) == 7)
        #expect(home.forecast.value(.cloudCover, at: Self.morning.addingTimeInterval(-60)) != 60)
    }
}
