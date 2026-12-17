import Foundation
import Testing
@testable import PlannerCore

@Suite struct VerdictTests {
    static let t = Thresholds()
    static let est = TimeZone(identifier: "America/New_York")!

    /// 21/22 Dec 2026 at home: astronomical dark 17:58 to 05:29 EST.
    static let night = NightContext(site: .home, day: {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = est
        return cal.date(from: DateComponents(year: 2026, month: 12, day: 21, hour: 12))!
    }())

    /// Forecast starting 3 hours before the hour that contains dusk, `hours` long.
    static func forecast(hours: Int = 24, cloud: (Int) -> Double = { _ in 0 }, transparency: (Int) -> Double = { _ in 10 },
                         wind: (Int) -> Double = { _ in 1 }, temperature: (Int) -> Double = { _ in 280 },
                         depression: (Int) -> Double = { _ in 10 }) -> Forecast {
        let dusk = night.darkStart!
        let hourStart = Date(timeIntervalSince1970: floor(dusk.timeIntervalSince1970 / 3600) * 3600)
        let start = hourStart.addingTimeInterval(-3 * 3600)
        let h = Array(0..<hours)
        return Forecast(utcStart: start, series: [
            "Cloud": h.map { cloud($0) }, "Transparency": h.map { transparency($0) }, "Seeing": h.map { _ in 3 },
            "Temperature": h.map { temperature($0) }, "DewPoint": h.map { temperature($0) - depression($0) },
            "Wind": h.map { wind($0) }, "WindDirection": h.map { _ in 292.5 },
        ])
    }

    /// First forecast hour that lies wholly inside the dark window (dusk falls inside hour 3).
    static let firstFull = 4

    static func context(_ f: Forecast) -> NightContext {
        NightContext(site: .home, day: night.times.sunset!.addingTimeInterval(-3600), forecast: f)
    }

    @Test func hourClassesAtTheThresholds() {
        func c(_ cloud: Double, _ tr: Double, _ w: Double, _ rig: Rig = .fra400) -> HourClass {
            Verdict.classify(cloud: cloud, transparency: tr, wind: w, rig: rig, thresholds: Self.t)
        }
        #expect(c(20, 15, 6.6) == .good)
        #expect(c(20.5, 15, 1) == .fair)
        #expect(c(0, 16, 1) == .fair)
        #expect(c(40, 22, 1) == .fair)
        #expect(c(41, 0, 1) == .bad)
        #expect(c(0, 23, 1) == .bad)
        #expect(c(0, 0, 6.7) == .fair)          // FRA400 caution
        #expect(c(0, 0, 9) == .bad)             // FRA400 no-go
        #expect(c(0, 0, 4.5, .rc6) == .fair)    // RC6 caution
        #expect(c(0, 0, 7, .rc6) == .bad)       // RC6 no-go
        #expect(c(0, 0, 4.4, .rc6) == .good)
    }

    @Test func levelsExactlyAtTheRunLengths() {
        let g = HourClass.good, f = HourClass.fair, b = HourClass.bad
        #expect(Verdict.level(Array(repeating: g, count: 24), stepMinutes: 5, thresholds: Self.t) == .go)
        #expect(Verdict.level(Array(repeating: g, count: 23) + [b], stepMinutes: 5, thresholds: Self.t) == .marginal)
        #expect(Verdict.level(Array(repeating: f, count: 12), stepMinutes: 5, thresholds: Self.t) == .marginal)
        #expect(Verdict.level(Array(repeating: f, count: 11) + [b] + Array(repeating: f, count: 11),
                              stepMinutes: 5, thresholds: Self.t) == .noGo)
        // Best window: higher summed quality wins (6 Good beat 10 Fair = 5).
        let best = Verdict.bestRun(Array(repeating: f, count: 10) + [b] + Array(repeating: g, count: 6))
        #expect(best == 11..<17)
    }

    @Test func clearNightIsGoForTheWholeDarkWindow() throws {
        let ctx = Self.context(Self.forecast())
        let v = Verdict.evaluate(context: ctx, forecast: Self.forecast(), rig: .fra400, thresholds: Self.t)
        #expect(v.level == .go)
        let w = try #require(v.bestWindow)
        #expect(w.start == ctx.darkStart)
        #expect(abs(w.end.timeIntervalSince(ctx.darkEnd!)) < 300)
        #expect(abs(v.goodHours - ctx.darkHours) < 0.01)
        #expect(v.dew.isEmpty && v.wind == nil)
    }

    @Test func syntheticGoMarginalNoGo() throws {
        let a = Self.firstFull
        // Two Good hours in a cloudy night: GO, window exactly those hours.
        let go = Self.forecast(cloud: { $0 == a || $0 == a + 1 ? 0 : 80 })
        let vGo = Verdict.evaluate(context: Self.context(go), forecast: go, rig: .fra400, thresholds: Self.t)
        #expect(vGo.level == .go)
        // The window follows the 5-minute grid, so its edges sit within one step of the hour marks.
        let w = try #require(vGo.bestWindow)
        #expect(abs(w.start.timeIntervalSince(go.date(ofHour: a))) < 300)
        #expect(abs(w.end.timeIntervalSince(go.date(ofHour: a + 2))) < 300)
        #expect(abs(vGo.goodHours - 2) < 1e-9)

        // One Good hour then one Fair hour: MARGINAL.
        let marginal = Self.forecast(cloud: { $0 == a ? 0 : $0 == a + 1 ? 30 : 80 })
        #expect(Verdict.evaluate(context: Self.context(marginal), forecast: marginal, rig: .fra400,
                                 thresholds: Self.t).level == .marginal)

        // A single Fair hour (60 minutes) is still MARGINAL.
        let fairHour = Self.forecast(transparency: { $0 == a + 3 ? 20 : 25 })
        #expect(Verdict.evaluate(context: Self.context(fairHour), forecast: fairHour, rig: .fra400,
                                 thresholds: Self.t).level == .marginal)

        // Nothing usable: NO-GO, no window.
        let cloudy = Self.forecast(cloud: { _ in 90 })
        let vNo = Verdict.evaluate(context: Self.context(cloudy), forecast: cloudy, rig: .fra400, thresholds: Self.t)
        #expect(vNo.level == .noGo && vNo.bestWindow == nil && vNo.goodHours == 0)

        // Wind that only troubles the RC6: Good hours on the FRA400, Fair on the RC6.
        let breezy = Self.forecast(wind: { _ in 5 })
        #expect(Verdict.evaluate(context: Self.context(breezy), forecast: breezy, rig: .fra400, thresholds: Self.t).level == .go)
        #expect(Verdict.evaluate(context: Self.context(breezy), forecast: breezy, rig: .rc6, thresholds: Self.t).level == .marginal)
    }

    @Test func dewTimesAreTheFirstQualifyingHour() {
        // Depression falls 1 °C an hour from 8; the air drops below freezing from hour 6.
        let f = Self.forecast(temperature: { $0 >= 6 ? 272.15 : 278.15 }, depression: { max(8 - Double($0), 1) })
        let alerts = Verdict.dew(forecast: f, from: f.utcStart, to: f.date(ofHour: 24), thresholds: Self.t)
        #expect(alerts == [DewAlert(level: .watch, from: f.date(ofHour: 3)),
                           DewAlert(level: .warning, from: f.date(ofHour: 5)),
                           DewAlert(level: .frost, from: f.date(ofHour: 6))])
        // Starting later skips the earlier hours.
        let later = Verdict.dew(forecast: f, from: f.date(ofHour: 4), to: f.date(ofHour: 24), thresholds: Self.t)
        #expect(later.first == DewAlert(level: .watch, from: f.date(ofHour: 4)))
    }

    @Test func windAlertKeepsTheFirstHourAndWorstLevel() throws {
        let a = Self.firstFull
        let f = Self.forecast(wind: { $0 == a + 2 ? 7 : $0 == a + 4 ? 10 : 1 })
        let w = try #require(Verdict.wind(forecast: f, from: f.date(ofHour: a), to: f.date(ofHour: a + 8),
                                          rig: .fra400, thresholds: Self.t))
        #expect(w.from == f.date(ofHour: a + 2) && w.level == .noGo && w.speed == 7)
        #expect(VerdictText.wind(w, time: { _ in "9 PM" })
                == "Wind too strong to image: from the west-northwest at 16 miles per hour from 9 PM")
    }

    @Test func astronomyOnlyNightHasAWindowButNoVerdict() throws {
        let v = Verdict.evaluate(context: Self.night, forecast: nil, rig: .fra400, thresholds: Self.t)
        #expect(v.level == nil)
        let w = try #require(v.bestWindow)
        #expect(w.hours > 1)
    }

    @Test func realForecastEvaluates() throws {
        let f = try ForecastDecoder.decode(Fixture.data("forecast/v2-real-2026-12-13.json"))
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = Self.est
        let ctx = NightContext(site: .home, day: cal.date(from: DateComponents(year: 2026, month: 12, day: 13, hour: 12))!,
                               forecast: f)
        let v = Verdict.evaluate(context: ctx, forecast: f, rig: .fra400, thresholds: Self.t)
        #expect(v.level != nil)
        #expect(!v.hours.isEmpty)
        #expect(v.dew.map(\.level) == v.dew.map(\.level).sorted())
    }

    /// Jake, 2026-12-16: dew warnings off by default (heaters always on); the Settings toggle brings them back.
    @Test func dewWarningsOffByDefault() throws {
        let f = try ForecastDecoder.decode(Fixture.data("forecast/v2-real-2026-12-13.json"))
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = Self.est
        let ctx = NightContext(site: .home, day: cal.date(from: DateComponents(year: 2026, month: 12, day: 13, hour: 12))!,
                               forecast: f)
        #expect(!Thresholds().dewWarnings)
        #expect(Verdict.evaluate(context: ctx, forecast: f, rig: .fra400, thresholds: Self.t).dew.isEmpty)
        var on = Thresholds()
        on.dewWarnings = true
        let night = Verdict.evaluate(context: ctx, forecast: f, rig: .fra400, thresholds: on)
        let direct = Verdict.dew(forecast: f, from: try #require(ctx.times.sunset), to: try #require(ctx.times.sunrise), thresholds: on)
        #expect(night.dew == direct)
        let saved = try JSONEncoder().encode(on)
        #expect(try JSONDecoder().decode(Thresholds.self, from: saved).dewWarnings)
        #expect(try !JSONDecoder().decode(Thresholds.self, from: Data("{}".utf8)).dewWarnings)
    }

    /// Jake, 2026-12-16: say in words when the sky is clear (app and widgets).
    @Test func clearSpellsInWords() throws {
        let a = Self.firstFull
        let fmt = NightFormatter(timeZone: Self.est)
        // Clear all night.
        let clear = Self.forecast()
        let all = Verdict.evaluate(context: Self.context(clear), forecast: clear, rig: .fra400, thresholds: Self.t)
        let spells = try #require(all.clear)
        #expect(spells.count == 1 && spells[0].fromDark && spells[0].untilDawn)
        #expect(VerdictText.clear(all.clear, time: fmt.time) == "Clear all night")

        // Two clear hours in a cloudy night: "Clear <hour a> to <hour a + 2>".
        let two = Self.forecast(cloud: { $0 == a || $0 == a + 1 ? 5 : 80 })
        let v2 = Verdict.evaluate(context: Self.context(two), forecast: two, rig: .fra400, thresholds: Self.t)
        let s2 = try #require(v2.clear)
        #expect(s2.count == 1 && !s2[0].fromDark && !s2[0].untilDawn)
        #expect(abs(s2[0].window.start.timeIntervalSince(two.date(ofHour: a))) < 300)
        #expect(abs(s2[0].window.end.timeIntervalSince(two.date(ofHour: a + 2))) < 300)
        #expect(VerdictText.clear(v2.clear, time: fmt.time)
                == "Clear \(fmt.time(s2[0].window.start)) to \(fmt.time(s2[0].window.end))")

        // Cloudy from hour a + 2 on: "Clear until …". Clearing at hour a + 4: "… then from …".
        let breaks = Self.forecast(cloud: { $0 == a + 2 || $0 == a + 3 ? 90 : 0 })
        let v3 = Verdict.evaluate(context: Self.context(breaks), forecast: breaks, rig: .fra400, thresholds: Self.t)
        let s3 = try #require(v3.clear)
        #expect(s3.count == 2 && s3[0].fromDark && s3[1].untilDawn)
        #expect(VerdictText.clear(v3.clear, time: fmt.time)
                == "Clear until \(fmt.time(s3[0].window.end)), then from \(fmt.time(s3[1].window.start))")

        // Thin cloud (Fair, 30%) is not clear; cloud-level transparency is not clear either.
        let thin = Self.forecast(cloud: { _ in 30 })
        let opaque = Self.forecast(transparency: { _ in 27 })
        for f in [thin, opaque] {
            let v = Verdict.evaluate(context: Self.context(f), forecast: f, rig: .fra400, thresholds: Self.t)
            #expect(v.clear == [])
            #expect(VerdictText.clear(v.clear, time: fmt.time) == "No clear spells after dark")
        }

        // Without a forecast there's nothing to say.
        let none = Verdict.evaluate(context: Self.night, forecast: nil, rig: .fra400, thresholds: Self.t)
        #expect(none.clear == nil && VerdictText.clear(none.clear, time: fmt.time) == nil)
        // Old feeds without the field still decode.
        var old = all
        old.clear = nil
        let data = try JSONEncoder().encode(old)
        #expect(try JSONDecoder().decode(NightVerdict.self, from: data).clear == nil)
    }

    @Test func wordsNotAbbreviations() {
        #expect(VerdictText.compass(0) == "north")
        #expect(VerdictText.compass(292.5) == "west-northwest")
        #expect(VerdictText.compass(350) == "north")
        #expect(VerdictText.mph(5.36) == 12)
        let d = DewAlert(level: .warning, from: .now)
        #expect(VerdictText.dew(d, time: { _ in "11:20 PM" }) == "Dew likely from 11:20 PM; heaters high")
    }
}
