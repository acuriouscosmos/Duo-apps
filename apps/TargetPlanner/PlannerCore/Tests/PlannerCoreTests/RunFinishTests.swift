import Foundation
import Testing
@testable import PlannerCore

/// Weather-aware runs, Phase B: past weather near home, and when a run's hour goals are likely reached.
@Suite struct RunFinishTests {
    static let typical: TypicalWeather = {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appending(path: "Resources/Weather/clear-hours.bin")
        return TypicalWeather(data: try! Data(contentsOf: url))!
    }()
    static let sky = SeasonSky(site: .home, limit: .astronomical, firstNight: MoonRuleTests.firstNight, nights: 365)

    static func day(_ y: Int, _ m: Int, _ d: Int) -> Date {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = Site.home.timeZone
        return c.date(from: DateComponents(year: y, month: m, day: d, hour: 12))!
    }

    static func quantile(_ v: [Double], _ q: Double) -> Double {
        let s = v.sorted(), x = q * Double(s.count - 1), i = Int(x)
        return i + 1 < s.count ? s[i] + (x - Double(i)) * (s[i + 1] - s[i]) : s[i]
    }

    static var options: PlanNightOptions { WeatherRunTests.options }

    /// A year from the first of a month of 2027.
    static func year(_ month: Int) -> SeasonSky { SeasonSky(site: .home, limit: .astronomical, firstNight: day(2027, month, 1), nights: 365) }

    /// The catalog target nearest to a place `off` degrees east of the meridian at midnight on night `k`.
    static func target(_ sky: SeasonSky, night k: Int, off: Double, dec: Double) throws -> Target {
        let lst = AstroMath.norm360(AstroTime(sky.nights[k].noon.addingTimeInterval(12 * 3600)).gmst + Site.home.observer.longitude)
        func distance(_ t: Target) -> Double { AstroMath.separation(lon1: t.raDeg, lat1: t.decDeg, lon2: lst + off, lat2: dec) }
        return try #require(MoonRuleTests.catalog.targets.min { distance($0) < distance($1) })
    }

    /// A dark-sky target and a moonlight one with the same hour goal, from the sky's first night.
    static func pair(_ a: Target, _ b: Target, goal: Double?, sky: SeasonSky) -> Plan {
        var plan = PlanMoonTests.plan([PlanMoonTests.entry(a.id, .uvIRCut), PlanMoonTests.entry(b.id, .d2)], nights: 60)
        plan.firstNight = sky.nights[0].noon
        if let goal { for i in plan.entries.indices { plan.entries[i].setGoal(goal, for: plan.entries[i].filter) } }
        return plan
    }

    static func finish(_ plan: Plan, _ targets: [Target], _ typical: TypicalNights, share: Double = 1, weather: RunWeather? = nil,
                       pressed: Bool = true) throws -> RunFinish {
        try #require(RunFinish(plan: plan, targets: Dictionary(targets.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a }), nightsLeft: 60,
                               options: options, qualities: [:], weather: weather, typical: typical, nightsShot: share, pressed: pressed))
    }

    /// The night each replay had both goals, counted from 1.
    static func both(_ f: RunFinish) -> [Double] { zip(f.replays[0], f.replays[1]).map { Double(max($0 ?? 998, $1 ?? 998) + 1) } }

    // MARK: The record

    /// Clear dark hours in 30 nights from the 1st of each month, 10, 50 and 90% of the years, as the framework worked them
    /// out from the airport files, over the years with nine in ten hours known.
    @Test func monthlyTable() {
        let table: [[Double]] = [[91, 102.5, 132.5], [75.5, 101, 114], [66, 85, 124.5], [53.8, 78, 85.6], [25.2, 41, 64.8], [31.6, 39, 55.4],
                                 [35.2, 51, 60.6], [53.2, 72, 95.2], [67, 94, 125.5], [82, 108, 146.5], [103.8, 130, 162.4], [73, 98, 135.6]]
        for m in 1...12 {
            let sky = SeasonSky(site: .home, limit: .astronomical, firstNight: Self.day(2027, m, 1), nights: 30, moon: false)
            let sums = Self.typical.pastYears(over: sky, nights: 30, needed: 30).map { $0.clear.reduce(0) { $0 + SeasonSky.hours($1) } }
            #expect((15...17).contains(sums.count), "month \(m)")
            // Ten-minute steps here, whole hours there: a few percent more, since dusk and dawn count in full.
            for (q, want) in zip([0.1, 0.5, 0.9], table[m - 1]) {
                let got = Self.quantile(sums, q)
                #expect(abs(got - want) < max(0.1 * want, 5), "month \(m), \(q): \(got) against \(want)")
            }
        }
    }

    @Test func onlyNearHome() {
        var far = Site.home
        far.observer = Observer(latitude: 31.68, longitude: -110.93)
        #expect(Self.typical.covers(.home))
        #expect(!Self.typical.covers(far))
        #expect(TypicalNights(Self.typical, sky: SeasonSky(site: far, limit: .astronomical, firstNight: Self.day(2027, 1, 1), nights: 3)) == nil)
    }

    @Test func aBrokenRecordIsRefused() {
        #expect(TypicalWeather(data: Data()) == nil)
        #expect(TypicalWeather(data: Data("CLR1".utf8) + Data([200, 0, 0, 0, 1])) == nil)
        #expect(TypicalWeather(data: Data(repeating: 7, count: 40)) == nil)
    }

    // MARK: The range

    /// The framework's pair: 15 hour goals and every clear night used give a range near nights 14 to 24.
    @Test func fifteenHourPair() throws {
        var low: [Double] = [], high: [Double] = [], later: [Double] = []
        for m in 1...12 {
            let sky = Self.year(m), a = try Self.target(sky, night: 30, off: 0, dec: 35), b = try Self.target(sky, night: 30, off: 60, dec: 35)
            let typical = try #require(TypicalNights(Self.typical, sky: sky))
            let nights = Self.both(try Self.finish(Self.pair(a, b, goal: 15, sky: sky), [a, b], typical, pressed: false))
            low.append(Self.quantile(nights, 0.1))
            high.append(Self.quantile(nights, 0.9))
            let ta = SkyTrack(target: a, sky: sky, nights: 365), tb = SkyTrack(target: b, sky: sky, nights: 365)
            let plain = typical.years.map { Double(Self.plainReplay(dark: ta, moonlight: tb, goal: 15, clear: $0.clear) + 1) }
            later.append(Self.quantile(nights, 0.5) - Self.quantile(plain, 0.5))
        }
        #expect(abs(Self.quantile(low, 0.5) - 14) <= 2)
        #expect(abs(Self.quantile(high, 0.5) - 24) <= 2)
        // On the same targets the app's planner, with setup, flips and hour-long blocks, needs a few nights more.
        #expect((0...4).contains(Self.quantile(later, 0.5)), "\(later)")
    }

    /// The framework's own replay, written out: each clear step goes to the target with the most weight (a dark-sky
    /// target ahead of a moonlight one at half), with no setup time, flips or shortest block. Nights until both are done.
    static func plainReplay(dark: SkyTrack, moonlight: SkyTrack, goal: Double, clear: [[Bool]]) -> Int {
        let rules = options.moonRules, all = goal * 60 / SeasonSky.stepMinutes
        var left = [all, all]
        for k in 0..<365 {
            let a = dark.allowed(rules[.uvIRCut], night: k), b = moonlight.allowed(rules[.d2], night: k)
            for i in a.indices where clear[k][i] {
                let first = a[i] && left[0] > 0, second = b[i] && left[1] > 0
                let w0 = first ? 0.5 + 0.5 * left[0] / all : -1, w1 = second ? (0.5 + 0.5 * left[1] / all) * (first ? 0.5 : 1) : -1
                if max(w0, w1) > 0 { left[w0 >= w1 ? 0 : 1] -= 1 }
            }
            if left[0] <= 0, left[1] <= 0 { return k }
        }
        return 998
    }

    @Test func fewerNightsTakeLonger() throws {
        let sky = Self.year(1), typical = try #require(TypicalNights(Self.typical, sky: sky))
        let a = try Self.target(sky, night: 30, off: 0, dec: 35), b = try Self.target(sky, night: 30, off: 60, dec: 35)
        let middles = try [1, 0.75, 0.5, 0.25].map { share in
            Self.quantile(Self.both(try Self.finish(Self.pair(a, b, goal: 15, sky: sky), [a, b], typical, share: share)), 0.5)
        }
        #expect(middles == middles.sorted() && middles[0] < middles[3], "\(middles)")
    }

    /// The nights skipped hang on the calendar date, so tomorrow's range is worked out from the same draws.
    @Test func theRangeDoesNotJitter() throws {
        let values = (0..<4000).map { RunFinish.chance(year: 2010 + $0 % 16, draw: $0 % 4, day: 20_000 + $0) }
        #expect(abs(Double(values.count { $0 < 0.5 }) / 4000 - 0.5) < 0.03)
        let sky = Self.year(1), typical = try #require(TypicalNights(Self.typical, sky: sky))
        let a = try Self.target(sky, night: 30, off: 0, dec: 35), b = try Self.target(sky, night: 30, off: 60, dec: 35)
        let plan = Self.pair(a, b, goal: 15, sky: sky)
        #expect(try Self.finish(plan, [a, b], typical, share: 0.5) == Self.finish(plan, [a, b], typical, share: 0.5))
    }

    @Test func noGoalNoRange() throws {
        let sky = Self.year(1), typical = try #require(TypicalNights(Self.typical, sky: sky))
        let a = try Self.target(sky, night: 30, off: 0, dec: 35), b = try Self.target(sky, night: 30, off: 60, dec: 35)
        var plan = Self.pair(a, b, goal: nil, sky: sky)
        let none = try Self.finish(plan, [a, b], typical)
        #expect(none.finishes.isEmpty)
        let clear = try #require(none.clearHours)
        #expect(clear.low < clear.middle && clear.middle < clear.high)
        plan.entries[1].setGoal(10, for: .d2)
        #expect(try Self.finish(plan, [a, b], typical).finishes.map(\.targetID) == [b.id])
        // A standby's hours are never promised, and a goal already reached needs no range.
        plan.entries[1].standby = true
        #expect(try Self.finish(plan, [a, b], typical).finishes.isEmpty)
        plan.entries[1].standby = nil
        plan.entries[1].logs = [HourLog(night: sky.nights[0].noon, hours: 10, filter: .d2)]
        #expect(try Self.finish(plan, [a, b], typical).finishes.isEmpty)
    }

    /// The first nights follow the forecast: six cloudy ones push the finish back by about their share.
    @Test func theForecastCounts() throws {
        let sky = Self.sky, typical = try #require(TypicalNights(Self.typical, sky: sky))
        let ids = ["LDN1622", "IC443"], targets = try ids.map(PlanMoonTests.target)
        let plan = Self.pair(targets[0], targets[1], goal: 10, sky: sky)
        let clear = try Self.finish(plan, targets, typical, weather: WeatherRunTests.weather(cloud: { _ in 0 }, cover: { _ in 10 }))
        let cloudy = try Self.finish(plan, targets, typical, weather: WeatherRunTests.weather(cloud: { _ in 100 }, cover: { _ in 95 }))
        #expect(Self.quantile(Self.both(clear), 0.5) + 2 <= Self.quantile(Self.both(cloudy), 0.5))
        #expect(Self.quantile(Self.both(cloudy), 0) > 6)
        #expect(try #require(clear.clearHours).low > #require(cloudy.clearHours).low + 30)
    }

    // MARK: Seasons

    @Test func seasonEndAfterTheYearComesRound() throws {
        let sky = Self.year(1)
        // Setting in the evening: over by spring although it is back in season when the year comes round.
        let track = SkyTrack(target: try Self.target(sky, night: 0, off: -45, dec: 25), sky: sky, nights: 365)
        let end = try #require(track.seasonEnd)
        #expect((30...110).contains(end))
        #expect(SeasonSky.hours(track.nights[364].up) > SeasonSky.usableHours)
        // Not up yet: the season that counts is the coming one.
        let later = SkyTrack(target: try Self.target(sky, night: 180, off: 0, dec: 25), sky: sky, nights: 365)
        #expect(try #require(later.seasonEnd) > 180)
    }

    @Test func aGoalPastItsSeasonSaysSo() throws {
        let sky = Self.year(1), typical = try #require(TypicalNights(Self.typical, sky: sky))
        let a = try Self.target(sky, night: 0, off: 20, dec: 30), b = try Self.target(sky, night: 0, off: -75, dec: 25)
        let f = try Self.finish(Self.pair(a, b, goal: 80, sky: sky), [a, b], typical, share: 0.5)
        let ending = try #require(f.finishes.last)
        #expect(ending.late == nil && ending.middle == nil)
        #expect(ending.words(day: { _ in "March 3" }) == "Unlikely to reach its hours before its season ends on March 3")
    }

    /// A moonlight target whose season is ending goes first, and both goals are reached more often for it.
    @Test func anEndingSeasonGoesFirst() throws {
        #expect(SeasonPressure.weight(left: 0, expected: 10) == 1)
        #expect(SeasonPressure.weight(left: 10, expected: 10) == 5)
        #expect(SeasonPressure.weight(left: 10, expected: 100) < 1.5)
        #expect(SeasonPressure.weight(left: 30, expected: 10) == 1)
        let sky = Self.year(1), typical = try #require(TypicalNights(Self.typical, sky: sky))
        let a = try Self.target(sky, night: 0, off: -20, dec: 30), b = try Self.target(sky, night: 0, off: -45, dec: 25)
        let plan = Self.pair(a, b, goal: 60, sky: sky), byID = [a.id: a, b.id: b]
        let pressure = SeasonPressure(plan: plan, targets: byID, sky: sky, options: Self.options, typical: typical, nightsShot: 0.5)
        let tonight = pressure.urgency(plan, night: 0)
        #expect(Set(tonight.keys) == [b.id] && tonight[b.id]! > 1)
        let tracks = byID.mapValues { SkyTrack(target: $0, sky: sky, nights: 60) }
        func hours(_ p: SeasonPressure) -> Double {
            RunSchedule(plan: plan, tracks: tracks, options: Self.options, pressure: p).nights.prefix(6).reduce(0) {
                $0 + $1.blocks.filter { $0.targetID == b.id }.reduce(0) { $0 + $1.hours }
            }
        }
        #expect(hours(pressure) > hours(.none))
        // The listed order of a hand-made plan is left alone.
        var listed = plan
        listed.orderEachNight = false
        #expect(SeasonPressure(plan: listed, targets: byID, sky: sky, options: Self.options, typical: typical, nightsShot: 0.5).urgency(listed, night: 0).isEmpty)
    }

    @Test func words() {
        func w(_ early: Double?, _ middle: Double?, _ late: Double?, end: Double? = 90) -> String {
            func d(_ v: Double?) -> Date? { v.map { Date(timeIntervalSince1970: $0) } }
            return RunFinish.Finish(id: UUID(), targetID: "a", name: "A", early: d(early), middle: d(middle), late: d(late), seasonEnd: d(end))
                .words { "day \(Int($0.timeIntervalSince1970))" }
        }
        #expect(w(3, 5, 9) == "Likely done between day 3 and day 9")
        #expect(w(3, 3, 3) == "Likely done around day 3")
        #expect(w(3, 5, nil) == "Could be done from day 3 on, but in some years not before its season ends on day 90")
        #expect(w(3, nil, nil) == "Unlikely to reach its hours before its season ends on day 90")
        #expect(w(nil, nil, nil, end: nil) == "Unlikely to reach its hours within a year")
    }

    /// Forecast nights and later ones follow a target down to the same horizon limit: only cloud trims a block.
    @Test func lowHoursCountOnForecastNightsToo() {
        func track(_ cloud: [Double]) -> PlanTrack {
            let up: [Double] = [1, 1, 0.6, 0.3, 0.1, 0]
            return PlanTrack(targetID: "a", value: up, usable: zip(up, cloud).map(*), up: up)
        }
        func end(_ cloud: [Double]) -> Int {
            Planner.trimmed(PlanOption(order: [0], blocks: [PlanBlock(track: 0, start: 0, end: 6, value: 1)], value: 1), tracks: [track(cloud)]).blocks[0].end
        }
        #expect(end([1, 1, 1, 1, 1, 1]) == 5)
        #expect(end([1, 1, 1, 0.2, 0.2, 1]) == 3)
    }
    /// Sh2-174 circles the pole low over the horizon limit: a clear forecast night gives it the hours a later night does.
    @Test func aClearForecastNightEqualsALaterOne() throws {
        let plan = PlanMoonTests.plan([PlanMoonTests.entry("Sh2-174", .d2)], nights: 3)
        let timed = try WeatherRunTests.schedule(plan, weather: WeatherRunTests.weather(), nights: 3)
        let clear = try WeatherRunTests.schedule(plan, weather: nil, nights: 3)
        #expect(clear.nights[0].hours > 10)
        #expect(abs(timed.nights[0].hours - clear.nights[0].hours) < 0.4, "\(timed.nights[0].hours) against \(clear.nights[0].hours)")
    }
}
