import Foundation
import Testing
@testable import PlannerCore

/// Feature audit FS3 and FS4 (2026-12-21): the Shortlist status, status following the work, and the project watch.
@Suite struct ProjectWatchTests {
    static let eastern = TimeZone(identifier: "America/New_York")!
    static let night0 = ISO8601DateFormatter().date(from: "2026-12-15T17:00:00Z")!
    static func night(_ k: Int) -> Date { NightMath.noon(night0, addingNights: k, timeZone: eastern) }

    /// A season of `count` nights: in season (3 hours up) on the nights in `on`, with the Moon down on `moonless`.
    static func season(count: Int = 120, on: Range<Int>, moonless: Range<Int> = 0..<0) -> Season {
        Season(nights: (0..<count).map { k in
            SeasonNight(night: night(k), darkHours: 10, upHours: on.contains(k) ? 3 : 0.5,
                        moonlessHours: on.contains(k) && moonless.contains(k) ? 3 : 0, moonIllumination: 0.5)
        })
    }

    static func plan(_ targets: [String], rig: String = "FRA400", status: PlanStatus = .active,
                     goals: [String: Double]? = ["D1": 10]) -> Plan {
        Plan(name: "P", rigID: rig, entries: targets.map { id in
            var e = PlanEntry(targetID: id, targetName: "Name \(id)", filter: .d1)
            e.hourGoals = goals
            return e
        }, created: Date(timeIntervalSince1970: 0), firstNight: night0, status: status, keepUntilGoals: goals != nil)
    }

    static func log(_ log: inout UserLog, _ id: String, _ k: Int, _ hours: Double, _ filter: ImagingFilter = .d1,
                    rig: String = "FRA400") {
        log.saveLog(HourLog(night: night(k), hours: hours, filter: filter, rigID: rig), replacing: nil, target: id, name: id)
    }

    // MARK: FS3

    @Test func shortlistIsAStatusThatChangesNoScore() throws {
        #expect(TargetFlag.allCases == [.shortlist, .inProgress, .done, .skip])
        #expect(TargetFlag.shortlist.label == "Shortlist")
        // Saved and read back by name.
        var s = PlannerSettings()
        s.flags = ["M42": .shortlist, "M31": .done]
        let back = try JSONDecoder().decode(PlannerSettings.self, from: JSONEncoder().encode(s))
        #expect(back.flags == s.flags)
        #expect(back.seasonAlertOn)
        // The score with Shortlist equals the score with no status, and the row is not hidden.
        let t = Target(id: "N", kind: .emission, raDeg: 314.75, decDeg: 44.3, majArcmin: 120, minArcmin: 100)
        func score(_ flag: TargetFlag?) -> ScoredTarget {
            Scorer.score(t, track: ScorerFactorTests.track(), rig: .fra400, flag: flag, moonIllumination: 0)
        }
        #expect(score(.shortlist).score == score(nil).score)
        #expect(score(.shortlist).hidden == score(nil).hidden)
        #expect(score(.inProgress).score > score(nil).score)
        #expect(score(.done).hidden == .done)
    }

    @Test func statusFollowsLoggedHoursButNeverOverridesDoneOrSkip() {
        #expect(TargetStatus.afterLogging(nil) == .inProgress)
        #expect(TargetStatus.afterLogging(.shortlist) == .inProgress)
        #expect(TargetStatus.afterLogging(.inProgress) == .inProgress)
        #expect(TargetStatus.afterLogging(.done) == .done)
        #expect(TargetStatus.afterLogging(.skip) == .skip)
    }

    // MARK: FS4

    @Test func seasonNoteCountsNightsLeftAndPicksTheSoonestBestWeek() {
        let inSeason = ProjectWatch.SeasonNote(Self.season(on: 0..<18, moonless: 5..<12))
        #expect(inSeason.kind == .inSeason)
        #expect(inSeason.nightsLeft == 18)
        #expect(inSeason.ends == Self.night(18))
        #expect(inSeason.weekStart == Self.night(5))
        #expect(inSeason.weekMoonlessHours == 21)
        let later = ProjectWatch.SeasonNote(Self.season(on: 40..<100, moonless: 50..<57))
        #expect(later.kind == .later)
        #expect(later.starts == Self.night(40))
        #expect(later.ends == Self.night(100))
        #expect(later.nightsLeft == nil)
        #expect(later.weekStart == Self.night(50))
        #expect(ProjectWatch.SeasonNote(Self.season(on: 0..<120)).kind == .allYear)
        #expect(ProjectWatch.SeasonNote(Self.season(on: 0..<0)).kind == .never)
    }

    @Test func itemsShowHoursAgainstTheGoalOfTheRightProject() {
        var log = UserLog()
        log.plans = [Self.plan(["A"], goals: ["D1": 10, "D2": 4])]
        Self.log(&log, "A", 0, 6)
        Self.log(&log, "A", 1, 5, .d2)
        Self.log(&log, "A", 1, 2, .d1, rig: "RC6")            // another rig: in the total, not toward the goal
        Self.log(&log, "B", 0, 1.5)
        let flags: [String: TargetFlag] = ["A": .inProgress, "B": .shortlist, "C": .shortlist, "D": .done]
        let items = ProjectWatch.items(flags: flags, log: log, activeRigID: "FRA400",
                                       names: { $0 == "C" ? "Catalog C" : nil }, seasons: [:])
        #expect(items.map(\.targetID) == ["A", "B", "C"])      // in progress first, then shortlisted by name; Done left out
        let a = items[0]
        #expect(a.name == "Name A")                              // the name the plan entry holds
        #expect(a.rigID == "FRA400")
        #expect(a.filters.map(\.filter) == [.d1, .d2])
        #expect(a.filters.map(\.logged) == [6, 5])
        #expect(a.goal == 14)
        #expect(a.logged == 10)                                 // D2 counts up to its goal of 4
        #expect(a.hoursToGo == 4)
        #expect(!a.goalsMet)
        #expect(a.totalHours == 13)
        // No goal anywhere: total hours only.
        #expect(items[1].goal == nil)
        #expect(items[1].totalHours == 1.5)
        #expect(items[1].hoursToGo == nil)
        #expect(items[2].name == "Catalog C")
        #expect(items[2].totalHours == 0)
    }

    @Test func aTargetOutOfEveryPlanUsesTheGoalsLastSetWithTheActiveRig() {
        var log = UserLog()
        log.plans = [Self.plan(["A"], goals: ["D1": 8]), Self.plan(["A"], rig: "RC6", status: .paused, goals: ["D1": 20])]
        Self.log(&log, "A", 0, 3)
        Self.log(&log, "A", 0, 7, .d1, rig: "RC6")
        // In the active plan: that plan's rig and goal.
        var p = ProjectWatch.project(for: "A", log: log, activeRigID: "RC6")
        #expect(p?.rigID == "FRA400")
        #expect(p?.goals == ["D1": 8])
        // Plans gone: the record remembers both; the active rig's wins.
        log.plans = []
        p = ProjectWatch.project(for: "A", log: log, activeRigID: "RC6")
        #expect(p?.rigID == "RC6")
        #expect(p?.goals == ["D1": 20])
        #expect(p?.logs.map(\.hours) == [7])
        p = ProjectWatch.project(for: "A", log: log, activeRigID: "FRA400")
        #expect(p?.rigID == "FRA400")
        #expect(p?.logs.map(\.hours) == [3])
        // A rig with no goals falls back to one that has them.
        p = ProjectWatch.project(for: "A", log: log, activeRigID: "Other")
        #expect(p?.rigID == "FRA400")
        #expect(ProjectWatch.project(for: "Z", log: log, activeRigID: "FRA400") == nil)
    }

    @Test func itemsSortBySeasonEndAndGoalsMetIsReported() {
        var log = UserLog()
        log.plans = [Self.plan(["A", "B", "C"], goals: ["D1": 2])]
        Self.log(&log, "C", 0, 2)
        let flags: [String: TargetFlag] = ["A": .inProgress, "B": .inProgress, "C": .inProgress]
        let seasons = ["A": Self.season(on: 0..<60), "B": Self.season(on: 0..<12), "C": Self.season(on: 0..<120)]
        let items = ProjectWatch.items(flags: flags, log: log, activeRigID: "FRA400", names: { _ in nil }, seasons: seasons)
        #expect(items.map(\.targetID) == ["B", "A", "C"])
        #expect(items.map(\.endingSoon) == [true, false, false])
        #expect(items[2].goalsMet)
    }

    @Test func alertOncePerSeasonOnlyInProgressWithHoursToGo() {
        var log = UserLog()
        log.plans = [Self.plan(["A", "B", "C", "D"], goals: ["D1": 10])]
        Self.log(&log, "A", 0, 3.5)
        Self.log(&log, "B", 0, 10)                              // goal met
        let flags: [String: TargetFlag] = ["A": .inProgress, "B": .inProgress, "C": .shortlist, "D": .inProgress]
        let soon = Self.season(on: 0..<18)
        let seasons = ["A": soon, "B": soon, "C": soon, "D": Self.season(on: 0..<40)]
        let items = ProjectWatch.items(flags: flags, log: log, activeRigID: "FRA400", names: { _ in nil }, seasons: seasons)
        let alerts = ProjectWatch.alerts(items, sent: [:], timeZone: Self.eastern)
        #expect(alerts.map(\.targetID) == ["A"])
        #expect(alerts[0].title == "Name A: 18 nights left this season")
        #expect(alerts[0].body == "3.50 of 10.0 hours logged with FRA400, 6.50 to go. Its season ends about 2 Jan.")
        #expect(alerts[0].ends == Self.night(18))
        // Already alerted for this season, also when the end moved by a few nights; next year's season alerts again.
        #expect(ProjectWatch.alerts(items, sent: ["A": Self.night(18)], timeZone: Self.eastern).isEmpty)
        #expect(ProjectWatch.alerts(items, sent: ["A": Self.night(25)], timeZone: Self.eastern).isEmpty)
        #expect(ProjectWatch.alerts(items, sent: ["A": Self.night(18 - 365)], timeZone: Self.eastern).count == 1)
    }

    // MARK: The map

    @Test func myTargetsAlwaysDrawOnTheMapAfterThePlans() {
        func target(_ id: String) -> Target {
            Target(id: id, kind: .emission, raDeg: 314.75, decDeg: 44.3, majArcmin: 60, minArcmin: 60)
        }
        let size = SIMD2<Double>(466, 678)
        let v = SkyCamera(ra: 314.75, dec: 44.3, degreesPerPoint: 10 / size.x).view(size: size)
        let input = MapOverlay.Input(set: .off, selected: target("s"), planned: [target("p")], ranked: [target("r")],
                                     mine: [target("m"), target("p")])
        let c = MapOverlay.candidates(input, index: nil, view: v)
        #expect(c.map(\.target.id) == ["s", "p", "m"])
        #expect(c.map(\.tier) == [.selected, .planned, .mine])
        #expect(MapTargetTier.planned < .mine && MapTargetTier.mine < .ranked)
    }
}
