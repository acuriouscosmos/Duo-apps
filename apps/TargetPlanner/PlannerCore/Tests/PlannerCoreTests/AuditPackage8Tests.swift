import Foundation
import Testing
@testable import PlannerCore

/// Audit package 8 (sky conditions): F11 second opinion from the National Weather Service (sky cover, gusts, fog),
/// F12 finer change alerts, F16 moonlight per emission line.
@Suite struct AuditPackage8Tests {
    // MARK: F11 Weather Service grid

    /// The real grid from the nws-sample workflow (East Providence, fetched 2026-12-19 12:44 UTC).
    @Test func skyCoverGustsAndWindDecode() throws {
        let p = try NWSDecoder.forecast(fromGrid: Fixture.data("nws/grid-sky.json"), fetchedAt: .now)
        let f = ISO8601DateFormatter()
        let six = try #require(p.hour(at: f.date(from: "2026-12-19T06:30:00Z")!))
        #expect(six.skyCover == 9)
        #expect(abs((six.gust ?? 0) - 9.26 / 3.6) < 1e-6)        // km/h → m/s
        #expect(abs((six.windSpeed ?? 0) - 3.704 / 3.6) < 1e-6)
        // Tonight (19/20 December, after 23:00 UTC) is mixed: 36% to 78%.
        let night = p.hours.filter { $0.start >= f.date(from: "2026-12-19T23:00:00Z")! && $0.start < f.date(from: "2026-12-20T06:00:00Z")! }
        #expect(night.compactMap(\.skyCover) == [36, 68, 61, 78, 75, 50, 54])
        // Multi-hour gust intervals fill every hour they cover; no fog in this sample.
        #expect(p.hours.filter { $0.gust != nil }.count > 100)
        #expect(p.hours.allSatisfy { $0.fog == nil })
        // The rain fixture without these layers still decodes, with none of them.
        let old = try NWSDecoder.forecast(fromGrid: Fixture.data("nws/grid.json"), fetchedAt: .now)
        #expect(old.hours.allSatisfy { $0.skyCover == nil && $0.gust == nil })
    }

    static func grid(weather: [[String: Any]], skyCover: [(String, Double)] = []) throws -> Data {
        let props: [String: Any] = [
            "probabilityOfPrecipitation": ["uom": "wmoUnit:percent", "values": [["validTime": "2026-12-21T20:00:00+00:00/PT12H", "value": 5]]],
            "weather": ["values": weather],
            "skyCover": ["uom": "wmoUnit:percent", "values": skyCover.map { ["validTime": $0.0, "value": $0.1] }],
        ]
        return try JSONSerialization.data(withJSONObject: ["properties": props])
    }

    @Test func fogAlert() throws {
        let data = try Self.grid(weather: [
            ["validTime": "2026-12-21T20:00:00+00:00/PT6H", "value": [["coverage": NSNull(), "weather": NSNull()]]],
            ["validTime": "2026-12-22T02:00:00+00:00/PT3H",
             "value": [["coverage": "patchy", "weather": "fog", "intensity": NSNull()]]],
            ["validTime": "2026-12-22T05:00:00+00:00/PT4H", "value": [["coverage": NSNull(), "weather": NSNull()]]],
        ])
        let p = try NWSDecoder.forecast(fromGrid: data, fetchedAt: .now)
        let f = ISO8601DateFormatter()
        let alert = try #require(Fog.alert(p, from: f.date(from: "2026-12-21T21:30:00Z")!, to: f.date(from: "2026-12-22T12:00:00Z")!))
        #expect(alert.words == "patchy fog")
        #expect(alert.from == f.date(from: "2026-12-22T02:00:00Z")! && alert.until == f.date(from: "2026-12-22T05:00:00Z")!)
        let text = VerdictText.fog(alert) { f.string(from: $0) }
        #expect(text.hasPrefix("Patchy fog from 2026-12-22T02:00:00Z to "))
        #expect(NWSDecoder.fogWords(kind: "freezing_fog", coverage: "areas") == "areas of freezing fog")
        #expect(NWSDecoder.fogWords(kind: "fog", coverage: "likely") == "fog likely")
        #expect(Fog.alert(p, from: f.date(from: "2026-12-21T21:30:00Z")!, to: f.date(from: "2026-12-22T01:00:00Z")!) == nil)
    }

    /// Weather Service hours over the test night with one sky cover and gust for every hour.
    static func nws(cover: (Int) -> Double, gust: Double? = nil, fog: String? = nil) -> PrecipForecast {
        let night = VerdictTests.night
        let first = Date(timeIntervalSince1970: floor(night.darkStart!.timeIntervalSince1970 / 3600) * 3600 - 3 * 3600)
        return PrecipForecast(fetchedAt: first, hours: (0..<24).map { i in
            PrecipForecast.Hour(start: first.addingTimeInterval(Double(i) * 3600), chance: 0, amountMM: 0, kind: nil,
                                skyCover: cover(i), windSpeed: 2, gust: gust, fog: fog)
        })
    }

    @Test func forecastsAgreeOrDisagree() throws {
        let clear = VerdictTests.forecast(cloud: { _ in 5 })
        let c = VerdictTests.context(clear)
        // Astrospheric clear all night; the Weather Service mostly cloudy: the card says they disagree.
        let mixed = Verdict.evaluate(context: c, forecast: clear, rig: .fra400, thresholds: VerdictTests.t,
                                     precipitation: Self.nws(cover: { $0 % 4 == 0 ? 20 : 70 }))
        let a = try #require(mixed.agreement)
        #expect(!a.agree && a.hours >= 10)
        #expect(a.weatherServiceClear < a.astrosphericClear)
        #expect(VerdictText.agreement(a).hasPrefix("Forecasts disagree: the National Weather Service has"))
        // Both clear: they agree. The level is Astrospheric's either way.
        let same = Verdict.evaluate(context: c, forecast: clear, rig: .fra400, thresholds: VerdictTests.t,
                                    precipitation: Self.nws(cover: { _ in 10 }))
        #expect(try #require(same.agreement).agree)
        #expect(same.level == mixed.level)
        // No Weather Service sky cover (outside the United States, or an old cache): no line.
        let none = Verdict.evaluate(context: c, forecast: clear, rig: .fra400, thresholds: VerdictTests.t)
        #expect(none.agreement == nil)
    }

    @Test func gustsJoinTheWindAlert() throws {
        let f = VerdictTests.forecast(cloud: { _ in 5 }, wind: { _ in 1 })
        let c = VerdictTests.context(f)
        // Calm sustained wind, gusts to 20 m/s (45 mph): a caution that names the gusts.
        let gusty = Verdict.evaluate(context: c, forecast: f, rig: .fra400, thresholds: VerdictTests.t,
                                     precipitation: Self.nws(cover: { _ in 5 }, gust: 20))
        let w = try #require(gusty.wind)
        #expect(w.level == .caution && w.gust == 20)
        #expect(VerdictText.wind(w) { _ in "9 PM" }.hasSuffix("gusts to 45 miles per hour"))
        // Gusts under the rig's no-go speed with calm wind: no alert.
        let light = Verdict.evaluate(context: c, forecast: f, rig: .fra400, thresholds: VerdictTests.t,
                                     precipitation: Self.nws(cover: { _ in 5 }, gust: 4))
        #expect(light.wind == nil)
        // A windy night keeps its own alert and gains the gust.
        let windy = VerdictTests.forecast(cloud: { _ in 5 }, wind: { _ in 10 })
        let both = Verdict.evaluate(context: VerdictTests.context(windy), forecast: windy, rig: .fra400,
                                    thresholds: VerdictTests.t, precipitation: Self.nws(cover: { _ in 5 }, gust: 15))
        #expect(both.wind?.level == .noGo && both.wind?.gust == 15)
    }

    @Test func fogInTheVerdict() throws {
        let f = VerdictTests.forecast(cloud: { _ in 5 })
        let v = Verdict.evaluate(context: VerdictTests.context(f), forecast: f, rig: .fra400, thresholds: VerdictTests.t,
                                 precipitation: Self.nws(cover: { _ in 5 }, fog: "fog likely"))
        #expect(v.fog?.words == "fog likely")
        #expect(v.fog?.until == nil)       // all night
    }

    // MARK: F12 change alerts

    @Test func changeAlerts() {
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        func w(_ a: Double, _ b: Double) -> TimeWindow { TimeWindow(start: t0.addingTimeInterval(a * 3600), end: t0.addingTimeInterval(b * 3600)) }
        let old = VerdictSnapshot(level: .go, window: w(0, 4), rain: nil)
        // First look at a night: nothing to compare.
        #expect(ChangeAlert.changes(from: nil, to: old).isEmpty)
        // The same night an hour later: no alert.
        #expect(ChangeAlert.changes(from: old, to: VerdictSnapshot(level: .go, window: w(1, 5), rain: .possible)).isEmpty)
        // Window moved two hours: an alert even though the level held.
        let moved = ChangeAlert.changes(from: old, to: VerdictSnapshot(level: .go, window: w(2, 6), rain: nil))
        #expect(moved == [.window(from: w(0, 4), to: w(2, 6))])
        #expect(ChangeAlert.title(moved, rigName: "FRA400") == "Tonight's clear window moved")
        // The end alone moving two hours counts too.
        #expect(ChangeAlert.changes(from: old, to: VerdictSnapshot(level: .go, window: w(0, 2), rain: nil)).count == 1)
        // Rain became likely.
        let wet = ChangeAlert.changes(from: old, to: VerdictSnapshot(level: .go, window: w(0, 4), rain: .likely, rainKind: "snow"))
        #expect(wet == [.rainLikely(kind: "snow")])
        #expect(ChangeAlert.title(wet, rigName: "FRA400") == "Snow now likely tonight")
        // Still likely on the next update: no repeat.
        let wetOld = VerdictSnapshot(level: .go, window: w(0, 4), rain: .likely)
        #expect(ChangeAlert.changes(from: wetOld, to: wetOld).isEmpty)
        // Level change leads; every change gets a line.
        let all = ChangeAlert.changes(from: old, to: VerdictSnapshot(level: .marginal, window: w(3, 5), rain: .likely))
        #expect(all.count == 3)
        #expect(ChangeAlert.title(all, rigName: "FRA400") == "Tonight on FRA400 is now MARGINAL")
        let lines = ChangeAlert.lines(all) { _ in "W" }
        #expect(lines == ["Was GO.", "Best window now W (was W).", "Rain or snow now likely."])
    }

    // MARK: F16 moonlight by line

    @Test func moonlightIsBluer() {
        #expect(abs(MoonLines.factor(nm: 550) - 1) < 1e-12)
        let o = MoonLines.factor(nm: MoonLines.oxygenNM), h = MoonLines.factor(nm: MoonLines.hydrogenAlphaNM)
        let s = MoonLines.factor(nm: MoonLines.sulfurNM)
        #expect(o / h > 2 && o / h < 3, "\(o / h)")
        #expect(abs(o - 1.41) < 0.01 && abs(h - 0.53) < 0.01 && abs(s - 0.49) < 0.01)
        // Through D1, a pure hydrogen-alpha target feels the Moon at hydrogen-alpha's strength; an oxygen-rich one more.
        let ha = TargetSignal(haR: 100, oiiiRatio: 0, siiRatio: 0)
        #expect(abs(SNRModel.moonFactor(.d1, signal: ha) - h) < 1e-9)
        let oxygen = TargetSignal(haR: 100, oiiiRatio: 1, siiRatio: 0)
        #expect(SNRModel.moonFactor(.d1, signal: oxygen) > 1)
        #expect(SNRModel.moonFactor(.uvIRCut, signal: ha) == 1)
        // A target with no line signal: the bands' own sky shares (D1 about 1.12 overall).
        let d1 = SNRModel.moonFactor(.d1, signal: TargetSignal(muV: 22))
        #expect(d1 > 1 && d1 < 1.15, "\(d1)")
    }

    @Test func perLineMoonInTheModel() throws {
        let sig = TargetSignal(haR: 50, oiiiRatio: 0.3, siiRatio: 0.2)
        func hours(_ f: ImagingFilter, moon: Double?) throws -> Double {
            try #require(SNRModel.hours(level: .clean, rig: .fra400, filter: f, majorArcmin: 60, signal: sig, skyMu: 18.5,
                                        moonSkyMu: moon))
        }
        // A Moon far fainter than the sky changes nothing; a moon as bright as the whole sky leaves D1 within 15% of
        // the V-band answer (its bands average about 1.12) while broadband ignores the split.
        #expect(abs(try hours(.d1, moon: 30) / hours(.d1, moon: nil) - 1) < 1e-4)
        #expect(abs(try hours(.d1, moon: 18.5) / hours(.d1, moon: nil) - 1) < 0.15)
        #expect(try hours(.uvIRCut, moon: 18.5) == hours(.uvIRCut, moon: nil))
    }

    @Test func moonSummary() {
        let e = MoonLineEffect(ratios: [("oxygen", 0.9), ("hydrogen-alpha", 0.1), ("sulfur", 0.08)])
        #expect(e.summary == "Moon tonight: oxygen hit hard, hydrogen-alpha and sulfur mild")
        #expect(MoonLineEffect(ratios: [("oxygen", 0), ("hydrogen-alpha", 0), ("sulfur", 0)]).summary
                == "Moon tonight: down while it is dark")
        // On the test night (21/22 Dec 2026, Moon about 90% lit), oxygen gets about 2.7 times hydrogen-alpha's share.
        let tonight = VerdictTests.night.moonLineEffect(scale: 0.25)
        let o = tonight.ratios[0].ratio, h = tonight.ratios[1].ratio
        if h > 0 { #expect(abs(o / h - 2.66) < 0.05, "\(o / h)") }
    }
}
