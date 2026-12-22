import Foundation
import Testing
@testable import PlannerCore

/// Weather-aware runs, Phase A: the outlook labels, six nights of weather in a run, two targets and a standby.
@Suite struct WeatherRunTests {
    static let sky = MoonRuleTests.sky
    static let noon = sky.nights[0].noon
    static let options = PlanNightOptions(settings: PlannerSettings())

    /// The National Weather Service's hours from tonight's noon, each night's sky cover by its number (nil: no value).
    static func service(nights: Int = 8, cover: (Int) -> Double?) -> PrecipForecast {
        PrecipForecast(fetchedAt: noon, hours: (0..<nights * 24).map { h in
            .init(start: noon.addingTimeInterval(Double(h) * 3600), chance: 0, amountMM: nil, kind: nil, skyCover: cover(h / 24))
        })
    }

    static func weather(cloud: @escaping (Int) -> Double? = { _ in 0 }, hours: Int = 82, cover: @escaping (Int) -> Double? = { _ in 20 }) -> RunWeather {
        RunWeather(site: .home, limit: .astronomical, firstNight: noon,
                   forecast: hours > 0 ? ForecastNightTests.forecast(from: noon, hours: hours, cloud: cloud) : nil,
                   precipitation: service(cover: cover))
    }

    static func schedule(_ plan: Plan, weather: RunWeather?, nights: Int = 30) throws -> RunSchedule {
        var tracks: [String: SkyTrack] = [:], q: [String: Double] = [:], targets: [String: Target] = [:]
        for e in plan.entries {
            let t = try PlanMoonTests.target(e.targetID)
            targets[t.id] = t
            tracks[t.id] = SkyTrack(target: t, sky: sky, nights: nights)
            q[t.id] = PlanWeight.standingQuality(t, rig: .fra400, site: .home)
        }
        return RunSchedule(plan: plan, tracks: tracks, options: options, qualities: q, weather: weather, targets: targets)
    }

    static func pair(standby: String? = nil) -> Plan {
        var entries = [PlanMoonTests.entry("LDN1622", .uvIRCut), PlanMoonTests.entry("IC443", .d2)]
        if let standby {
            var s = PlanMoonTests.entry(standby, .d1)
            s.standby = true
            entries.append(s)
        }
        return PlanMoonTests.plan(entries)
    }

    // MARK: Labels

    @Test func labelEdges() {
        for (cover, label) in [(0.0, NightOutlook.Label.likely), (30, .likely), (30.4, .likely), (30.6, .open), (31, .open), (70, .open),
                               (71, .unlikely), (100, .unlikely)] {
            #expect(NightOutlook(cover: cover).label == label, "\(cover)")
        }
    }

    @Test func meanOverTheDarkHoursOnly() throws {
        let start = Self.noon
        func hour(_ i: Int, _ c: Double?) -> PrecipForecast.Hour {
            .init(start: start.addingTimeInterval(Double(i) * 3600), chance: 0, amountMM: nil, kind: nil, skyCover: c)
        }
        // Dark from 1:30 to 4:00: half of the hour at 1, all of 2 and 3; the hours outside don't count.
        let dark = TimeWindow(start: start.addingTimeInterval(1.5 * 3600), end: start.addingTimeInterval(4 * 3600))
        let p = PrecipForecast(fetchedAt: start, hours: [hour(0, 100), hour(1, 100), hour(2, 20), hour(3, 30), hour(4, 100)])
        #expect(try #require(NightOutlook(p, dark: dark)).cover == 40)      // (50 + 20 + 30) / 2.5
        // A missing hour or value: no label, not a guess from the rest.
        #expect(NightOutlook(PrecipForecast(fetchedAt: start, hours: [hour(1, 0), hour(2, nil), hour(3, 0)]), dark: dark) == nil)
        #expect(NightOutlook(PrecipForecast(fetchedAt: start, hours: [hour(1, 0), hour(2, 0)]), dark: dark) == nil)
        #expect(NightOutlook(nil, dark: dark) == nil)
        #expect(NightOutlook(p, dark: TimeWindow(start: dark.end, end: dark.start)) == nil)
    }

    /// The real file fetched by the nws-sample workflow: later nights have a label, one past its end has none.
    @Test func realFileGivesLabels() throws {
        let p = try NWSDecoder.forecast(fromGrid: Fixture.data("nws/grid-sky.json"), fetchedAt: .now)
        let first = ISO8601DateFormatter().date(from: "2026-12-19T17:00:00Z")!
        let w = RunWeather(site: .home, limit: .astronomical, firstNight: first, forecast: nil, precipitation: p)
        #expect(w.nights.count == RunWeather.nights)
        // The file ends at 1 AM of the night of the 26th.
        let late = NightContext(site: .home, day: first.addingTimeInterval(7 * 86_400))
        #expect(NightOutlook(p, dark: TimeWindow(start: late.darkStart!, end: late.darkEnd!)) == nil)
    }

    // MARK: Which source speaks for a night

    @Test func threeNightsOfTimesThenThreeLabels() throws {
        let run = try Self.schedule(Self.pair(), weather: Self.weather())
        #expect(run.weatherNights == 6 && run.nights.count == 30)
        for (k, n) in run.nights.enumerated() {
            switch n.weather {
            case .forecast(let clear): #expect(k < 3 && abs(clear - n.darkHours) < 0.2, "night \(k)")
            case .outlook(let o): #expect((3..<6).contains(k) && o.label == .likely, "night \(k)")
            case .none: #expect(k >= 6)
            }
        }
        // Without the Astrospheric forecast every one of the six has a label; without either there is no weather.
        #expect(try Self.schedule(Self.pair(), weather: Self.weather(hours: 0)).nights.prefix(6).allSatisfy { if case .outlook = $0.weather { true } else { false } })
        let none = RunWeather(site: .home, limit: .astronomical, firstNight: Self.noon, forecast: nil, precipitation: nil)
        let plan = Self.pair()
        #expect(try Self.schedule(plan, weather: none).nights == Self.schedule(plan, weather: nil).nights)
        // A hole in the service's file ends the weather there.
        #expect(try Self.schedule(Self.pair(), weather: Self.weather(cover: { $0 == 4 ? nil : 20 })).weatherNights == 4)
    }

    /// A download made at 4 AM starts in the middle of tonight: tonight is still a forecast night, its evening unknown.
    @Test func aDownloadInTheNightStillCoversIt() {
        let f = ForecastNightTests.forecast(from: Self.noon.addingTimeInterval(16 * 3600))
        let w = RunWeather(site: .home, limit: .astronomical, firstNight: Self.noon, forecast: f, precipitation: nil)
        guard case .forecast(let c)? = w.nights.first else { Issue.record("no forecast tonight"); return }
        #expect(abs(c.clearHours(clearCloud: 20) - c.darkHours) < 1e-9)
    }

    /// Tonight in the look ahead is the Plan tab's plan, to the minute.
    @Test func tonightIsThePlanTabsTonight() throws {
        let cloud: (Int) -> Double? = { (9...11).contains($0) ? 90 : 5 }      // cloudy from 9 PM to midnight
        for plan in [Self.pair(), Self.pair(standby: "NGC7000")] {
            let w = Self.weather(cloud: cloud)
            let run = try Self.schedule(plan, weather: w)
            guard case .forecast(let c) = w.nights[0] else { Issue.record("no forecast"); return }
            var targets: [String: Target] = [:], bias = EntryBias()
            for e in plan.entries {
                let t = try PlanMoonTests.target(e.targetID)
                targets[t.id] = t
                bias.qualities[t.id] = PlanWeight.standingQuality(t, rig: .fra400, site: .home)
                bias.ceilings[t.id] = SkyHours(track: SkyTrack(target: t, sky: Self.sky, nights: 30), rule: .standard(for: e.filter)).total
            }
            let night = PlanNight(plan: plan, targets: targets, context: c, options: Self.options, bias: bias)
            let timed = night.timings.filter { $0.start != nil }.sorted { $0.start! < $1.start! }
            #expect(timed.map(\.entryID) == run.nights[0].blocks.map(\.entryID))
            for (t, b) in zip(timed, run.nights[0].blocks) {
                #expect(abs(t.start!.timeIntervalSince(b.start)) < 1 && abs(t.end!.timeIntervalSince(b.end)) < 1 && t.filter == b.filter)
            }
        }
    }

    // MARK: What weather does to the run

    @Test func aCloudyNightGivesNothingAndSaysWhy() throws {
        // Both are far from the nearly full Moon of these nights, so only cloud can stop them.
        let plan = PlanMoonTests.plan([PlanMoonTests.entry("NGC7000", .d1), PlanMoonTests.entry("IC1805", .d2)])
        let clear = try Self.schedule(plan, weather: Self.weather())
        let cloudy = try Self.schedule(plan, weather: Self.weather(cloud: { _ in 90 }))
        for k in 0..<3 {
            #expect(!clear.nights[k].blocks.isEmpty && cloudy.nights[k].blocks.isEmpty)
            #expect(cloudy.nights[k].emptyReason == "Too little clear sky for any target")
            #expect(cloudy.nights[k].weather == .forecast(clearHours: 0) && !cloudy.nights[k].isEmptyBySky)
        }
        #expect(cloudy.emptyNights == [])
        #expect(cloudy.hours < clear.hours)
        // What the sky allows is about the Moon and the horizon, not tonight's clouds.
        #expect(cloudy.projects.map { $0.totals.map(\.ceiling) } == clear.projects.map { $0.totals.map(\.ceiling) })
    }

    /// An Unlikely night gives no hours, so its work is still wanted on the next one.
    @Test func unlikelyNightsMoveTheirWorkOn() throws {
        var a = PlanMoonTests.entry("NGC7000", .d1)
        a.setGoal(6, for: .d1)
        let plan = PlanMoonTests.plan([a])
        // Astrospheric covers nothing; nights 0 to 3 Unlikely, 4 Open, 5 Likely.
        let run = try Self.schedule(plan, weather: Self.weather(hours: 0) { $0 < 4 ? 90 : $0 == 4 ? 50 : 10 })
        for k in 0..<4 {
            let n = run.nights[k]
            #expect(n.isUnlikely && n.blocks.isEmpty && n.hours == 0 && n.ifClear.map(\.targetID) == ["NGC7000"])
        }
        #expect(run.nights[4].blocks.count == 1 && run.nights[4].ifClear.isEmpty)
        let reached = try #require(run.projects[0].goalReached)
        #expect(reached >= run.nights[4].night && abs(run.projects[0].hours - 6) < 1e-9)
        #expect(run.nights[0].emptyReason == "Too little allowed time for any target" || run.nights[0].emptyReason == "Unlikely to be clear")
    }

    // MARK: Two targets and a standby

    /// The pair is timed exactly as without a standby, and the standby never holds a step one of them can use.
    @Test func aStandbyTakesNothingFromThePair() throws {
        var filled = 0
        for id in ["NGC7000", "IC1805", "Sh2-240"] {
            for each in [true, false] {
                var plan = Self.pair(standby: id), alone = Self.pair()
                plan.orderEachNight = each
                alone.orderEachNight = each
                alone.entries = Array(plan.entries.prefix(2))
                for k in stride(from: 0, to: 30, by: 3) {
                    let (with, c) = try PlanMoonTests.night(plan, k), (without, _) = try PlanMoonTests.night(alone, k)
                    #expect(Array(with.timings.prefix(2)) == without.timings, "\(id) night \(k)")
                    let s = with.timings[2]
                    guard let start = s.start, let end = s.end else {
                        #expect(s.dropped != nil)
                        continue
                    }
                    filled += 1
                    for (i, d) in c.steps.enumerated() where d >= start && d < end {
                        for t in without.tracks where t.usableMinutes >= 30 { #expect(t.usable[i] == 0, "\(id) night \(k) step \(i)") }
                    }
                    for t in without.timings { if let a = t.start, let b = t.end { #expect(end <= a || start >= b) } }
                    // The order it is shot in, for the widget and the ASIAIR text.
                    let order = plan.shootingOrder(with.timings).compactMap { e in with.timings.first { $0.entryID == e.id }?.start }
                    #expect(order == order.sorted())
                }
            }
        }
        #expect(filled > 10, "only \(filled) nights with a standby block")
    }

    @Test func aRunWithAStandbyKeepsThePairsHours() throws {
        let with = try Self.schedule(Self.pair(standby: "NGC7000"), weather: nil), without = try Self.schedule(Self.pair(), weather: nil)
        #expect(with.projects.prefix(2).map(\.totals) == without.projects.map(\.totals))
        #expect(with.projects[2].isStandby && with.projects[2].hours > 5 && !with.projects[0].isStandby)
        #expect(with.nights.map(\.wanting) == without.nights.map(\.wanting))
        for n in with.nights { for (a, b) in zip(n.blocks, n.blocks.dropFirst()) { #expect(a.end <= b.start) } }
    }

    @Test func aStandbyThatIsNotNeededSaysSo() throws {
        // Same place, same rule: every hour it could use the pair can use too.
        var plan = PlanMoonTests.plan([PlanMoonTests.entry("IC1805", .d1)])
        var s = PlanMoonTests.entry("IC1848", .d1)
        s.standby = true
        plan.entries.append(s)
        let (n, _) = try PlanMoonTests.night(plan, 14)
        #expect(n.timings[0].dropped == nil)
        #expect(n.timings[1].dropped == .standby || n.timings[1].start != nil)
        let tracks = [PlannerTests.track("A", 0, 60), PlannerTests.track("B", 0, 60)]
        var p = PlanMoonTests.plan([PlanMoonTests.entry("A", .d1), PlanMoonTests.entry("B", .d1)])
        p.entries[1].standby = true
        let steps = (0..<60).map { Date(timeIntervalSince1970: Double($0) * 300) }
        #expect(p.timings(tracks: tracks, steps: steps, config: Self.options.config)[1].dropped == .standby)
        // With the pair done the standby has the night; alone in a plan it is an ordinary target.
        p.entries[0].setGoal(1, for: .d1)
        p.entries[0].logs = [HourLog(night: p.firstNight, hours: 1, filter: .d1)]
        #expect(p.timings(tracks: tracks, steps: steps, config: Self.options.config)[1].start != nil)
        #expect(p.mainEntries.count == 1 && p.isStandby(p.entries[1]))
        p.entries.removeFirst()
        #expect(!p.isStandby(p.entries[0]) && p.mainEntries.count == 1)
    }

    @Test func aStandbyDoesNotHoldAPlanOpen() {
        var p = Self.pair(standby: "NGC7000")
        p.keepUntilGoals = true
        for i in 0..<2 {
            p.entries[i].setGoal(1, for: p.entries[i].filter)
            p.entries[i].logs = [HourLog(night: p.firstNight, hours: 1, filter: p.entries[i].filter)]
        }
        #expect(p.isOver(at: p.firstNight, timeZone: Site.home.timeZone))
    }

    // MARK: Saved plans

    @Test func aPlanWithFourTargetsLoadsUnchanged() throws {
        var plan = PlanMoonTests.plan(["LDN1622", "IC443", "Sh2-240", "NGC7000"].map { PlanMoonTests.entry($0, .d1) })
        let old = try JSONEncoder().encode(plan)
        #expect(!String(decoding: old, as: UTF8.self).contains("standby"))      // as builds before this wrote it
        let back = try JSONDecoder().decode(Plan.self, from: old)
        #expect(back == plan && back.entries.count == Plan.maxEntries && back.mainEntries.count == 4)
        plan.entries[3].standby = true
        #expect(try JSONDecoder().decode(Plan.self, from: JSONEncoder().encode(plan)).isStandby(plan.entries[3]))
        for name in ["userlog-71", "userlog-120", "userlog-record", "userlog-skymap-f"] {
            let log = UserLog.loadSafely(from: try Fixture.url("saved/\(name).json"), keepIn: .temporaryDirectory).value
            #expect(log.plans.allSatisfy { p in p.mainEntries == p.entries }, "\(name)")
        }
    }

    /// Hour goals on a standby (Jake, 2026-12-22): it stops at them, and they hold neither the plan nor its end.
    @Test func standbyStopsAtItsGoal() throws {
        var plan = Self.pair(standby: "NGC7000")
        let i = 2, free = try Self.schedule(plan, weather: nil).projects[i].hours
        #expect(free > 3)
        plan.entries[i].startGoals(with: .d1) { _ in 3 }
        let run = try Self.schedule(plan, weather: nil)
        #expect(abs(run.projects[i].hours - 3) < 0.01 && run.projects[i].goalReached != nil)
        #expect(run.projects[0].hours == (try Self.schedule(Self.pair(), weather: nil)).projects[0].hours)
        plan.keepUntilGoals = true
        for k in 0..<2 { plan.entries[k].startGoals(with: plan.entries[k].filter) { _ in 1 } }
        for k in 0..<2 { plan.entries[k].logs = [HourLog(night: Self.noon, hours: 1, filter: plan.entries[k].filter)] }
        #expect(plan.isOver(at: Self.noon, timeZone: Site.home.timeZone))
    }
}
