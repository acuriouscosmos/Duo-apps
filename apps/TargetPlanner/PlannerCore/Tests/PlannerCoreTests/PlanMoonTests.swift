import Foundation
import Testing
@testable import PlannerCore

/// Run planner, Phase B: every plan obeys the Moon rules, order chosen each night, and the look-ahead.
@Suite struct PlanMoonTests {
    static let sky = MoonRuleTests.sky
    static let options = PlanNightOptions()

    static func target(_ id: String) throws -> Target { try #require(MoonRuleTests.catalog.target(id: id), "\(id)") }

    static func entry(_ id: String, _ f: ImagingFilter) -> PlanEntry { PlanEntry(targetID: id, targetName: id, filter: f) }

    static func plan(_ entries: [PlanEntry], each: Bool = true, nights: Int = 30) -> Plan {
        Plan(name: "Run", rigID: "FRA400", entries: entries, firstNight: sky.nights[0].noon, nights: nights, orderEachNight: each)
    }

    static func schedule(_ plan: Plan, nights: Int = 30, options: PlanNightOptions = options) throws -> RunSchedule {
        var tracks: [String: SkyTrack] = [:], q: [String: Double] = [:]
        for e in plan.entries {
            let t = try target(e.targetID)
            tracks[t.id] = SkyTrack(target: t, sky: sky, nights: nights)
            q[t.id] = PlanWeight.standingQuality(t, rig: .fra400, site: .home)
        }
        return RunSchedule(plan: plan, tracks: tracks, options: options, qualities: q)
    }

    static func night(_ plan: Plan, _ k: Int, options: PlanNightOptions = options) throws -> (PlanNight, NightContext) {
        let c = NightContext(site: .home, day: sky.nights[k].noon)
        var targets: [String: Target] = [:]
        for e in plan.entries { targets[e.targetID] = try target(e.targetID) }
        return (PlanNight(plan: plan, targets: targets, context: c, options: options), c)
    }

    // MARK: Tonight's plan

    /// No block of any plan holds a step its filter's rule forbids.
    @Test func blocksKeepToTheRules() throws {
        for each in [true, false] {
            let plan = Self.plan([Self.entry("LDN1622", .uvIRCut), Self.entry("IC443", .d2), Self.entry("M81", .irPass)], each: each)
            for k in stride(from: 0, to: 30, by: 3) {
                let (n, c) = try Self.night(plan, k)
                for (e, t) in zip(plan.entries, n.timings) {
                    guard let s = t.start, let end = t.end else { continue }
                    let rule = MoonRule.standard(for: e.filter)
                    for p in NightTracks.curve(for: try Self.target(e.targetID), in: c) where p.date >= s && p.date < end {
                        #expect(rule.allows(moonUp: p.moonAltitude > 0, lit: c.moonIllumination, separation: p.moonSeparation),
                                "\(e.targetID) night \(k) at \(p.date)")
                    }
                }
            }
        }
    }

    /// Decision 2's promise: D1 and D2 targets farther from the Moon than the rule time exactly as before the rules.
    @Test func narrowbandFarFromTheMoonIsUnchanged() throws {
        let plan = Self.plan([Self.entry("NGC7000", .d1), Self.entry("IC1805", .d2), Self.entry("NGC2237", .d1)], each: false)
        var checked = 0
        for k in 5..<26 {
            let targets = try plan.entries.map { try Self.target($0.targetID) }
            let c = NightContext(site: .home, day: Self.sky.nights[k].noon)
            let far = targets.allSatisfy { t in
                NightTracks.curve(for: t, in: c).allSatisfy { $0.moonAltitude <= 0 || $0.moonSeparation >= 30 }
            }
            guard far else { continue }
            checked += 1
            // As the app timed it before Phase B: no rules, no filters named.
            let before = plan.timings(tracks: NightTracks.planTracks(for: targets, filters: plan.entries.map(\.filter), in: c),
                                      steps: c.steps, config: Self.options.config)
            var after = try Self.night(plan, k).0.timings
            for i in after.indices { after[i].filter = nil }
            #expect(after == before, "night \(k)")
        }
        #expect(checked >= 8, "only \(checked) nights far from the Moon")
    }

    @Test func droppedForTheMoonSaysSo() throws {
        // Night 1 (2026-12-23): the Moon is nearly full and up from dusk to dawn.
        let (n, _) = try Self.night(Self.plan([Self.entry("LDN1622", .uvIRCut), Self.entry("IC1805", .d1)], each: false), 1)
        #expect(n.timings[0].dropped == .moon && n.timings[0].filter == .uvIRCut)
        #expect(n.timings[1].dropped == nil && n.timings[1].filter == .d1)
    }

    /// Replaces "narrowband first with the Moon over half lit": the rule decides (was B12's test).
    @Test func filterOfTheNightFollowsTheRules() throws {
        var e = Self.entry("IC1805", .d1)
        e.setGoal(10, for: .d1)
        e.setGoal(10, for: .uvIRCut)
        e.setHours(6, on: Date(timeIntervalSince1970: 0), filter: .d1)
        let plan = Self.plan([e], each: false)
        let newMoon = try #require(Self.sky.nights.indices.min { Self.sky.nights[$0].moonIllumination < Self.sky.nights[$1].moonIllumination })
        #expect(try Self.night(plan, newMoon).0.filters["IC1805"] == .uvIRCut)   // most left to do, and allowed
        #expect(try Self.night(plan, 1).0.filters["IC1805"] == .d1)              // full Moon: only D1 is allowed
    }

    @Test func filterChoice() {
        let night = Array(repeating: 1.0, count: 100), evening = Array(repeating: 1.0, count: 8) + Array(repeating: 0, count: 92)
        // Equal time: the one furthest from its goal, the first on a tie.
        #expect(FilterChoice.pick([(.d1, 0.4, night), (.d2, 0.9, night)]) == .d2)
        #expect(FilterChoice.pick([(.d1, 0.5, night), (.d2, 0.5, night)]) == .d1)
        // Moon-down time goes to the filter that needs it, unless the Moon leaves it next to nothing.
        #expect(FilterChoice.pick([(.d1, 0.9, night), (.uvIRCut, 0.6, night)]) == .uvIRCut)
        #expect(FilterChoice.pick([(.d1, 0.9, night), (.uvIRCut, 1, evening)]) == .d1)
        #expect(FilterChoice.pick([(.d1, 1, [0, 0]), (.uvIRCut, 1, [0, 0])]) == nil)
    }

    // MARK: Order each night

    @Test func orderFlipsWithTheMoon() throws {
        // Listed the wrong way round for half the month; blocks are always disjoint, and both orders appear.
        let plan = Self.plan([Self.entry("IC1805", .d1), Self.entry("LDN1622", .uvIRCut)])
        var firsts: Set<String> = []
        for n in try Self.schedule(plan).nights where n.blocks.count == 2 { firsts.insert(n.blocks[0].targetID) }
        #expect(firsts.count == 2, "\(firsts)")
    }

    @Test func othersFirstIsSaid() {
        // Two targets up at the same hours: the better one takes the night, and the reason says so.
        let plan = Self.plan([Self.entry("A", .d1), Self.entry("B", .d1)])
        let tracks = [PlannerTests.track("A", 0, 60), PlannerTests.track("B", 0, 60)]
        let steps = (0..<60).map { Date(timeIntervalSince1970: Double($0) * 300) }
        let t = plan.timings(tracks: tracks, steps: steps, config: Self.options.config, bias: EntryBias(qualities: ["A": 0.4, "B": 1]))
        #expect(t[0].dropped == .othersFirst && t[1].dropped == nil)
    }

    // MARK: Look-ahead

    /// The framework's sample run. Its prototype gave LDN 1622 84 hours, IC 443 100 and Sh2-240 32, 216 in all; here
    /// 92, 96 and 20, 209 in all: the ceilings agree, the sharing differs by a few hours since blocks here come from
    /// the app's planner (an hour at least, its rank weights).
    static func sample() throws -> RunSchedule {
        try schedule(plan([entry("LDN1622", .uvIRCut), entry("IC443", .d2), entry("Sh2-240", .d2)]))
    }

    @Test func sampleRun() throws {
        let s = try Self.sample()
        // Around each full Moon all three are within 30 degrees of it.
        #expect(s.emptyNights == [0, 1, 2, 27, 28, 29])
        #expect(s.nights[1].emptyReason == "Every target is too near the Moon" || s.nights[1].emptyReason == "Too much Moon for every target that is up")
        #expect(s.projects[0].hours > 70)       // not starved by the better-ranked D2 targets
        #expect(s.projects[1].hours > 80 && s.projects[2].hours > 15)
        #expect(abs(s.hours - 216) < 12)
        #expect(abs(s.darkHours - 340) < 1.5)
    }

    @Test func blocksNeverOverlapAndFitTheDark() throws {
        for s in [try Self.sample(), try Self.schedule(Self.plan([Self.entry("IC1805", .d1), Self.entry("M81", .irPass)], each: false))] {
            for n in s.nights {
                #expect(n.hours <= n.darkHours + 1e-9)
                for (a, b) in zip(n.blocks, n.blocks.dropFirst()) { #expect(a.end <= b.start) }
                for b in n.blocks { #expect(b.hours <= b.end.timeIntervalSince(b.start) / 3600 + 1e-6 && b.hours > 0) }
            }
        }
    }

    @Test func neverMoreThanTheSkyAllows() throws {
        for s in [try Self.sample(), try Self.schedule(Self.plan([Self.entry("IC1805", .d1), Self.entry("M81", .irPass), Self.entry("NGC7000", .d2)]))] {
            for p in s.projects { for t in p.totals { #expect(t.hours <= t.ceiling + 1e-9, "\(p.targetID)") } }
        }
        // The ceilings are the target page's.
        for (p, h) in zip(try Self.sample().projects, [107.0, 214, 213]) { #expect(abs(p.totals[0].ceiling - h) <= 1.5) }
    }

    /// Alone, a target gets its ceiling less setup and flip time on every night with an hour or more.
    @Test func aRunOfOneGetsItsCeiling() throws {
        for (id, f) in [("LDN1622", ImagingFilter.uvIRCut), ("IC443", .d2), ("M81", .irPass)] {
            let s = try Self.schedule(Self.plan([Self.entry(id, f)]))
            let sky = SkyHours(track: try MoonRuleTests.track(id), rule: .standard(for: f))
            for (n, a) in zip(s.nights, sky.nights) {
                if a.hours >= 1 {
                    let lost = a.hours - n.hours
                    #expect(lost > 0.16 && lost < 0.34, "\(id) \(n.night): \(n.hours) of \(a.hours)")
                } else {
                    #expect(n.hours <= a.hours)
                }
            }
        }
    }

    @Test func goalsStopAndHandTheTimeOn() throws {
        var a = Self.entry("IC443", .d2), b = Self.entry("Sh2-240", .d2)
        a.setGoal(12, for: .d2)
        let s = try Self.schedule(Self.plan([a, b]))
        #expect(abs(s.projects[0].hours - 12) < 1e-9 && s.projects[0].goalReached != nil)
        #expect(s.projects[1].goalReached == nil && !s.projects[1].hasGoals)
        let without = try Self.schedule(Self.plan([Self.entry("IC443", .d2), b]))
        #expect(s.projects[1].hours > without.projects[1].hours + 20)
        // Several filters: none goes past its own goal.
        b.setGoal(20, for: .d2)
        b.setGoal(6, for: .uvIRCut)
        let two = try Self.schedule(Self.plan([b]))
        for t in two.projects[0].totals { #expect(t.hours <= b.hourGoals![t.filter.rawValue]! + 1e-9) }
        #expect(two.projects[0].goalReached != nil)
        #expect(try #require(two.nights.last).emptyReason == "Every target has reached its hours")
    }

    /// Several filters without goals (Jake, 2026-12-22): both get their share of the run, each inside its own rule.
    @Test func chosenFiltersEvenOut() throws {
        var remnant = Self.entry("IC443", .d1), dark = Self.entry("LDN1622", .uvIRCut)
        remnant.chosenFilters = [.d2, .d1]
        dark.chosenFilters = [.uvIRCut, .irPass]
        #expect(remnant.plannedFilters == [.d1, .d2] && remnant.openFilters == [.d1, .d2] && !remnant.goalsMet)
        let alone = try Self.schedule(Self.plan([remnant])).projects[0]
        #expect(alone.totals.map(\.filter) == [.d1, .d2])
        #expect(abs(alone.totals[0].hours - alone.totals[1].hours) < 12)
        let run = try Self.schedule(Self.plan([remnant, dark]))
        for p in run.projects {
            for t in p.totals { #expect(t.hours > 10 && t.hours <= t.ceiling + 1e-9, "\(p.name) \(t.filter) \(t.hours)") }
        }
        // One filter alone and two of the same rule take the same time off the mount.
        let single = try Self.schedule(Self.plan([Self.entry("IC443", .d1), dark]))
        #expect(abs(single.hours - run.hours) < 5)
    }

    /// Hours from before the run don't count against a filter; hours in it do.
    @Test func filterWithFewestHoursOfTheRunGoesFirst() {
        var e = Self.entry("IC443", .d1)
        e.chosenFilters = [.d1, .d2]
        var p = Self.plan([e])
        let before = p.firstNight.addingTimeInterval(-20 * 86400)
        p.entries[0].logs = [HourLog(night: before, hours: 30, filter: .d1)]
        #expect(p.share(p.entries[0], filter: .d1) == p.share(p.entries[0], filter: .d2))
        p.entries[0].logs.append(HourLog(night: p.firstNight, hours: 4, filter: .d1))
        #expect(p.share(p.entries[0], filter: .d2) == 1 && p.share(p.entries[0], filter: .d1) == 0.2)
    }

    /// The chosen filters limit the goals shot in the run; the others stay for the target's record.
    /// The first goal set on a run's entry must not stop its other filter; taking the goals away keeps both.
    @Test func firstGoalCoversEveryFilter() {
        var e = Self.entry("IC443", .d1)
        e.chosenFilters = [.d1, .d2]
        e.startGoals(with: .d1) { $0 == .d1 ? 40 : 10 }
        #expect(e.plannedFilters == [.d1, .d2])
        #expect(e.hourGoals == ["D1": 40, "D2": 10])
        e.setGoal(15, for: .d2)
        e.clearGoals()
        #expect(e.goals.isEmpty && e.plannedFilters == [.d1, .d2])
        // One filter: its own stays beside the new one, and can then be switched off.
        var one = Self.entry("M81", .uvIRCut)
        one.startGoals(with: .irPass) { _ in 10 }
        #expect(one.plannedFilters == [.uvIRCut, .irPass])
        one.setGoal(nil, for: .uvIRCut)
        one.clearGoals()
        #expect(one.plannedFilters == [.irPass] && one.filter == .irPass)
    }

    /// A running plan keeps its hour goals through a save, a new run on the same target, and being made active again.
    @Test func goalsSurviveRuns() throws {
        let goals = ["D1": 6.0, "D2": 24, "UV/IR cut": 12, "IR pass": 12]
        var e = Self.entry("LBN797", .d1)
        e.hourGoals = goals
        var old = Self.plan([e], each: false)
        old.keepUntilGoals = true
        old.orderEachNight = nil
        var log = UserLog()
        log.plans = [old]
        // As the file is written: none of the newer fields is in it.
        let data = try JSONEncoder().encode(log)
        let text = String(decoding: data, as: UTF8.self)
        for key in ["filterNames", "standby", "orderEachNight"] { #expect(!text.contains(key)) }
        log = try JSONDecoder().decode(UserLog.self, from: data)
        #expect(log.plans[0].entries[0].hourGoals == goals)

        var shot = Self.entry("LBN797", .d2), spare = Self.entry("NGC7000", .d1)
        shot.chosenFilters = [.d2]
        spare.standby = true
        let run = Self.plan([shot, spare])
        log.plans.append(run)
        log.activate(run.id)
        #expect(log.plans[0].status == .paused && log.plans[0].entries[0].hourGoals == goals)
        #expect(log.plans[0].entries[0].goals.count == 4)
        log.setHours(2, slot: HourLog(night: old.firstNight, hours: 2, filter: .d2), target: "LBN797")
        log.activate(old.id)
        log = try JSONDecoder().decode(UserLog.self, from: try JSONEncoder().encode(log))
        #expect(log.plans[0].status == .active && log.plans[0].entries[0].hourGoals == goals)
        #expect(log.rememberedGoals(for: "LBN797", rigID: "FRA400", mosaic: nil) == goals)
    }

    @Test func chosenFiltersLimitTheGoals() throws {
        var e = Self.entry("IC443", .d1)
        e.hourGoals = ["D1": 10, "D2": 8, "IR pass": 4]
        e.chosenFilters = [.d1, .d2]
        #expect(e.goals.map { $0.filter } == [.d1, .d2] && e.goalProgress.goal == 18 && e.hourGoals?.count == 3)
        e.logs = [HourLog(night: Self.sky.nights[0].noon, hours: 10, filter: .d1), HourLog(night: Self.sky.nights[0].noon, hours: 8, filter: .d2)]
        #expect(e.goalsMet)
        // Asking for another filter adds it; dropping one takes it out.
        e.setGoal(4, for: .irPass)
        #expect(e.plannedFilters == [.d1, .d2, .irPass] && e.openFilters == [.irPass])
        e.setGoal(nil, for: .d2)
        #expect(e.plannedFilters == [.d1, .irPass])
        // Goals for none of the chosen filters: shot without goals.
        var other = Self.entry("IC443", .d2)
        other.hourGoals = ["D1": 10]
        other.chosenFilters = [.d2]
        #expect(other.goals.isEmpty && other.openFilters == [.d2])
        let back = try JSONDecoder().decode(PlanEntry.self, from: JSONEncoder().encode(e))
        #expect(back == e)
        #expect(Self.entry("A", .d1).chosenFilters == nil && Self.entry("A", .d1).plannedFilters == [.d1])
    }

    /// Without the half weight the dark nebula gets nothing beside a better-ranked D2 target (framework finding).
    @Test func moonDownTimeGoesToTheFilterThatNeedsIt() throws {
        let both = try Self.schedule(Self.plan([Self.entry("IC443", .d2), Self.entry("LDN1622", .uvIRCut)]))
        #expect(both.projects[1].hours > 60)
    }

    /// "Build tonight's best plan" shows the hand-off times the saved plan will have.
    @Test func builtTimesGiveWayToo() {
        let tracks = [PlannerTests.track("Dark", 0, 40), PlannerTests.track("Line", 20, 60)]
        let given = Planner.givingWay(tracks, filters: [.uvIRCut, .d2], config: Self.options.config)
        #expect(given[0] == tracks[0])
        #expect(given[1].value[30] == tracks[1].value[30] / 2 && given[1].value[50] == tracks[1].value[50])
        // All narrowband: nothing changes.
        #expect(Planner.givingWay(tracks, filters: [.d1, .d2], config: Self.options.config) == tracks)
    }

    @Test func nightsAheadOfAPlan() {
        var p = Self.plan([Self.entry("A", .d1)], nights: 10)
        let tz = Site.home.timeZone
        #expect(p.nightsAhead(from: Self.sky.nights[0].noon, timeZone: tz) == 10)
        #expect(p.nightsAhead(from: Self.sky.nights[4].noon, timeZone: tz) == 6)
        #expect(p.nightsAhead(from: Self.sky.nights[20].noon, timeZone: tz) == 0)
        p.keepUntilGoals = true
        #expect(p.nightsAhead(from: Self.sky.nights[4].noon, timeZone: tz) == 30)
    }

    // MARK: Saving

    @Test func plansFromBeforeKeepTheirOrder() throws {
        for name in ["userlog-71", "userlog-97", "userlog-120", "userlog-pkg5", "userlog-record", "userlog-skymap-f"] {
            let url = try Fixture.url("saved/\(name).json")
            let log = UserLog.loadSafely(from: url, keepIn: .temporaryDirectory).value
            #expect(log.plans.allSatisfy { !$0.choosesOrder }, "\(name)")
        }
        let p = Self.plan([Self.entry("A", .d1)])
        #expect(try JSONDecoder().decode(Plan.self, from: JSONEncoder().encode(p)).choosesOrder)
    }
}
