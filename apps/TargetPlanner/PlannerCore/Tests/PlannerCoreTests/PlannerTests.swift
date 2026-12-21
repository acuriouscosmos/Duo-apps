import Foundation
import Testing
@testable import PlannerCore

@Suite struct EstimateTests {
    static func target(_ id: String, kind: TargetKind, ha: Double?, aliases: [String] = []) -> Target {
        Target(id: id, aliases: aliases, kind: kind, raDeg: 0, decDeg: 40, majArcmin: 20, haR: ha, oiiiRatio: 0.3, siiRatio: 0.1)
    }

    @Test func siiFirstMatchWins() {
        let crescent = Self.target("NGC6888", kind: .emission, ha: 300)
        // Without survey data, the published value.
        #expect(SIIRatio.resolve(crescent).source == .literature)
        #expect(abs(SIIRatio.resolve(crescent).ratio - 0.15) < 1e-9)
        // An alias finds the published value (Simeis 147 is Sh2-240).
        #expect(SIIRatio.resolve(Self.target("X1", kind: .emission, ha: 120, aliases: ["Sh2-240"])).source == .literature)
        // Class defaults.
        #expect(SIIRatio.typeDefault(Self.target("Sh2-1", kind: .emission, ha: 300)) == 0.1)
        #expect(SIIRatio.typeDefault(Self.target("Sh2-2", kind: .emission, ha: 120)) == 0.25)
        #expect(SIIRatio.typeDefault(Self.target("G1", kind: .snr, ha: 60)) == 0.7)
        #expect(SIIRatio.typeDefault(Self.target("P1", kind: .pn, ha: 30)) == 0.1)
        #expect(SIIRatio.typeDefault(Self.target("NGC2359", kind: .emission, ha: 300)) == 0.3)
    }

    @Test func surveySIIComesBeforeLiterature() {
        func crescent(sii: Double, siiSNR: Double, haSNR: Double = 40) -> Target {
            Target(id: "NGC6888", kind: .emission, raDeg: 303, decDeg: 38.4, majArcmin: 20, haR: 150,
                   oiiiRatio: 0.3, confidence: "measured",
                   survey: SurveyEmission(source: .nsns, haR: 150, oiiiR: 40, siiR: sii, haSNR: haSNR,
                                          oiiiSNR: 12, siiSNR: siiSNR))
        }
        // Survey well measured: it wins over the published 0.15 (Jake, 2026-12-17).
        let measured = SIIRatio.resolve(crescent(sii: 30, siiSNR: 10))
        #expect(measured.source == .survey)
        #expect(abs(measured.ratio - 0.2 * SurveyEmission.siiCalibration) < 1e-9)
        // Weak [SII]: back to the published value.
        #expect(SIIRatio.resolve(crescent(sii: 30, siiSNR: 2)).source == .literature)
        // Weak Hα no longer drops measured sulfur (sulfur options A, 2026-12-20): sulfur over the catalog's Hα.
        let weakHa = SIIRatio.resolve(crescent(sii: 30, siiSNR: 10, haSNR: 4))
        #expect(weakHa.source == .survey && abs(weakHa.ratio - 0.2) < 1e-9)
        // Finkbeiner has no [SII].
        let south = Target(id: "G9", kind: .snr, raDeg: 120, decDeg: -40, majArcmin: 60, haR: 20,
                           survey: SurveyEmission(source: .finkbeiner, haR: 20))
        #expect(SIIRatio.resolve(south).source == .typeDefault)
        #expect(south.survey?.oiiiRatio == nil)
    }

    @Test func siiRichTargetsFavourD2More() throws {
        let snr = Self.target("G2", kind: .snr, ha: 120)
        let rich = Target(id: "G2", kind: .snr, raDeg: 0, decDeg: 40, majArcmin: 20, haR: 120, oiiiRatio: 0.3,
                          survey: SurveyEmission(source: .nsns, haR: 120, siiR: 180, haSNR: 40, siiSNR: 20))   // SII/Hα 1.5
        let a = SNRModel.hoursByFilter(level: .clean, rig: .fra400, target: snr, skyMu: 18.7, options: EstimateOptions())
        let b = SNRModel.hoursByFilter(level: .clean, rig: .fra400, target: rich, skyMu: 18.7, options: EstimateOptions())
        #expect(try #require(b[.d2]) < (try #require(a[.d2])))
        #expect(b[.d1] == a[.d1])
        #expect(Set(a.keys) == [.d1, .d2, .uvIRCut, .lQuad])
    }

    @Test func framesKeptScalesHours() throws {
        let sig = TargetSignal(haR: 300, oiiiRatio: 1.0 / 3)
        let spec = try #require(SNRModel.hours(level: .clean, rig: .fra400, filter: .d1, majorArcmin: 20, signal: sig, skyMu: 18.7))
        let all = try #require(SNRModel.hours(level: .clean, rig: .fra400, filter: .d1, majorArcmin: 20, signal: sig, skyMu: 18.7,
                                              framesKept: 1))
        #expect(abs(all / spec - SNRModel.defaultFramesKept) < 1e-9)
        #expect(abs(spec - 2.90783) < 0.01)          // the default is still the spec's reference row
    }

    /// The ranking model uses the typical (median) brightness (Jake, 2026-12-17).
    @Test func typicalBrightness() throws {
        func survey(mean: Double, median: Double) -> SurveyEmission {
            SurveyEmission(source: .nsns, haR: mean, siiR: mean * 0.7, haSNR: 1000, siiSNR: 500, haMedianR: median)
        }
        // A large, faint, filamentary remnant: the median, not 40% of the mean, sets the hours.
        let faint = Target(id: "S", kind: .snr, raDeg: 85, decDeg: 28, majArcmin: 180, haR: 16, oiiiRatio: 0.17,
                           confidence: "measured", survey: survey(mean: 16, median: 13.6))
        #expect(faint.typicalHaR == 13.6)
        let sig = faint.signal(options: EstimateOptions())
        #expect(sig.typical && sig.haR == 13.6 && sig.elementArcsec == nil)
        // What the app shows: outline means with their sources.
        let l = try #require(faint.lineIntensities)
        #expect(l.haR == 16 && l.haSource == .survey && l.siiSource == .survey && abs(l.siiR - 16 * 0.7) < 1e-9)
        #expect(faint.brightnessPhrase == "hydrogen-alpha 16 rayleighs (survey)")
        let h = SNRModel.hoursByFilter(level: .clean, rig: .fra400, target: faint, skyMu: 18.7, options: EstimateOptions())
        let clean = try #require(h[.d1])
        #expect(clean > 35 && clean < 70, "clean \(clean)")
        let deep = try #require(SNRModel.hoursByFilter(level: .deep, rig: .fra400, target: faint, skyMu: 18.7,
                                                       options: EstimateOptions())[.d1])
        #expect(abs(deep / clean - 4) < 0.05)
        // Catalog-only targets: the mean scaled by the survey's typical median-to-mean ratio.
        #expect(Self.target("X", kind: .emission, ha: 100).typicalHaR == 100 * SNRModel.typicalOverMean)
    }

    /// Calibration and own SII measurements were removed (Jake, 2026-12-17): files saved by older builds
    /// still load, and their entries are dropped.
    @Test func olderFilesStillLoad() throws {
        let log = #"{"plans":[],"calibration":[{"id":"6F9619FF-8B86-D011-B42D-00C04FC964FF","date":0,"targetID":"T","targetName":"T","rigID":"FRA400","filter":"D1","hours":4,"level":"clean","modelHours":2}],"manualHours":{"NGC7000":2.5}}"#
        let decoded = try JSONDecoder().decode(UserLog.self, from: Data(log.utf8))
        #expect(decoded.records["NGC7000"]?.undatedHours == 2.5)
        let settings = #"{"framesKept":0.9,"faintStructureR":40,"meridianFlipLoss":false,"measuredSII":{"NGC6888":0.4}}"#
        #expect(try JSONDecoder().decode(PlannerSettings.self, from: Data(settings.utf8)).meridianFlipLoss == false)
        #expect(decoded.results.isEmpty)
    }

    /// Integration results (Jake, 2026-12-17): stored with target, rig, filter and hours; CSV for export.
    @Test func integrationResultsRoundTrip() throws {
        var log = UserLog()
        let day = Date(timeIntervalSince1970: 1_797_000_000)
        log.results.append(IntegrationResult(date: day, targetID: "Sh2-240", targetName: "Sh2-240", rigID: "FRA400",
                                             filter: .d1, snrDB: 31.25, hours: 50, note: "300 s, gain 100"))
        let back = try JSONDecoder().decode(UserLog.self, from: JSONEncoder().encode(log))
        #expect(back == log)
        let csv = log.resultsCSV(timeZone: TimeZone(identifier: "UTC")!).split(separator: "\n")
        #expect(csv.count == 2 && csv[0] == "date,target,name,rig,filter,snr_db,hours,note")
        #expect(csv[1].hasSuffix(",FRA400,D1,31.25,50.00,\"300 s, gain 100\""), "\(csv[1])")
    }
}

@Suite struct PlannerTests {
    /// A target up (value 1) from step `from` to step `to`, on a night of `steps` steps.
    static func track(_ id: String, _ from: Int, _ to: Int, steps: Int = 120, value: Double = 1, transit: Int? = nil) -> PlanTrack {
        let v = (0..<steps).map { $0 >= from && $0 < to ? value : 0 }
        return PlanTrack(targetID: id, value: v, usable: v.map { $0 > 0 ? 1 : 0 }, transitStep: transit)
    }

    static let config = PlannerConfig(meridianFlip: false)

    @Test func fixedOrderHandOff() throws {
        // A sets at step 60, B rises at step 50: the hand-off falls between them.
        let tracks = [Self.track("A", 0, 60), Self.track("B", 50, 120)]
        let o = try #require(Planner.time(order: [0, 1], tracks: tracks, minimumBlock: 12, config: Self.config))
        #expect(o.blocks.count == 2)
        #expect(o.blocks[0].start == 0 && o.blocks[1].end == 120)
        #expect(o.blocks[0].end >= 48 && o.blocks[0].end <= 60)
        #expect(o.blocks[0].end == o.blocks[1].start)
        // Value: everything minus two 10-minute setups, and no step lost to a gap.
        #expect(abs(o.value - (120 - 4)) < 1e-9)
        // Blocks honour the minimum length.
        #expect(o.blocks.allSatisfy { $0.steps >= 12 })
    }

    @Test func blocksDontFit() {
        let tracks = (0..<4).map { Self.track("T\($0)", 0, 30, steps: 30) }
        #expect(Planner.time(order: [0, 1, 2], tracks: tracks, minimumBlock: 12, config: Self.config) == nil)
    }

    @Test func meridianFlipCostsTenMinutes() throws {
        let flip = PlannerConfig(meridianFlip: true)
        let tracks = [Self.track("A", 0, 120, transit: 60)]
        let o = try #require(Planner.time(order: [0], tracks: tracks, minimumBlock: 12, config: flip))
        #expect(abs(o.value - (120 - 2 - 2)) < 1e-9)
    }

    @Test func buildGivesBestAndTwoAlternatives() throws {
        let tracks = [Self.track("East", 40, 120), Self.track("West", 0, 70), Self.track("Low", 30, 50, value: 0.5),
                      Self.track("Late", 80, 120)]
        let options = Planner.build(tracks: tracks, config: Self.config)
        #expect(options.count == 3)
        let best = try #require(options.first)
        #expect(best.order == [1, 0])                         // west first, then east
        #expect(Set(options.map { $0.order[0] }).count == 3)  // different first targets
        #expect(options.allSatisfy { $0.value <= best.value })
    }

    /// Spec, Phase 4: a plan kept for 5 nights keeps its order and re-times hand-offs each night; an
    /// entry under 30 usable minutes is dropped for that night only.
    @Test func fiveNightsKeepOrderDropOneNight() throws {
        let tz = TimeZone(identifier: "America/New_York")!
        let night0 = Date(timeIntervalSince1970: 1_797_440_400)      // 2026-12-16 17:00 UTC (noon local)
        let entries = ["A", "B", "C"].map { PlanEntry(targetID: $0, targetName: $0, filter: .d1) }
        let plan = Plan(name: "Test", rigID: "FRA400", entries: entries, firstNight: night0, nights: 5)
        var handOffs: [Date] = []
        for n in 0..<5 {
            // Targets drift earlier by 4 steps (20 minutes) a night; on night 2, B is clouded out but for 25 minutes.
            let shift = 4 * n
            let b = n == 2 ? Self.track("B", 40, 45) : Self.track("B", 30 - shift, 100 - shift)
            let tracks = [Self.track("C", 50 - shift, 120), b, Self.track("A", 0, 60 - shift)]
            let steps = (0..<120).map { night0.addingTimeInterval(Double(n) * 86_400 + 5 * 3600 + Double($0) * 300) }
            let t = plan.timings(tracks: tracks, steps: steps, config: Self.config)
            #expect(t.map(\.entryID) == entries.map(\.id))              // order kept
            if n == 2 {
                #expect(t[1].dropped == .notUp || t[1].dropped == .tooShort)
                #expect(t[0].dropped == nil && t[2].dropped == nil)
                #expect(try #require(t[0].end) <= (try #require(t[2].start)))
            } else {
                #expect(t.allSatisfy { $0.dropped == nil })
                let starts = t.compactMap(\.start)
                #expect(starts == starts.sorted())                       // A then B then C
                handOffs.append(try #require(t[1].start).addingTimeInterval(-Double(n) * 86_400))
            }
            #expect(plan.nightNumber(of: night0.addingTimeInterval(Double(n) * 86_400), timeZone: tz) == n + 1)
        }
        // Re-timed: the A→B hand-off moves earlier as the targets drift.
        #expect(handOffs.first! > handOffs.last!)
        #expect(plan.isOver(at: night0.addingTimeInterval(5 * 86_400), timeZone: tz))
    }

    @Test func shortEntryDroppedWhenSqueezed() {
        // B fits in 30 usable minutes only if A and C give way; the program keeps it at exactly that.
        let tracks = [Self.track("A", 0, 60), Self.track("B", 0, 120), Self.track("C", 60, 120)]
        let r = Planner.retime(order: [0, 1, 2], tracks: tracks, config: Self.config)
        #expect(r.dropped.isEmpty)
        let blocks = r.option!.blocks
        #expect(blocks.allSatisfy { Planner.usableMinutes($0, tracks: tracks, config: Self.config) >= 30 })
    }

    @Test func userLogRollsUpHours() throws {
        var entry = PlanEntry(targetID: "NGC6888", targetName: "NGC 6888", filter: .d1)
        let night = Date(timeIntervalSince1970: 1_797_440_400)
        entry.setHours(2.5, on: night)
        entry.setHours(1.25, on: night.addingTimeInterval(86_400))
        entry.setHours(3, on: night)                                     // replaces that night's value
        #expect(entry.loggedHours == 4.25)
        // In a user log the hours belong to the target's record (FS1); the plan's entry reads them from there.
        var log = UserLog()
        log.plans = [Plan(name: "P", rigID: "FRA400", entries: [PlanEntry(targetID: "NGC6888", targetName: "NGC 6888", filter: .d1)],
                          firstNight: night)]
        func slot(_ n: Date) -> HourLog { HourLog(night: n, hours: 0, filter: .d1, rigID: "FRA400") }
        log.setHours(2.5, slot: slot(night), target: "NGC6888")
        log.setHours(1.25, slot: slot(night.addingTimeInterval(86_400)), target: "NGC6888")
        log.setHours(3, slot: slot(night), target: "NGC6888")
        #expect(log.plans[0].entries[0].loggedHours == 4.25)
        log.updateRecord("NGC6888") { $0.undatedHours = 2 }
        #expect(log.loggedHours(for: "NGC6888") == 6.25)
        let data = try JSONEncoder().encode(log)
        #expect(try JSONDecoder().decode(UserLog.self, from: data) == log)
        #expect(try JSONDecoder().decode(UserLog.self, from: Data("{}".utf8)) == UserLog())
    }

    @Test func realNightTracks() throws {
        let site = Site.home
        let day = Date(timeIntervalSince1970: 1_797_872_400)             // 2026-12-21 noon local
        let c = NightContext(site: site, day: day)
        let targets = [Target(id: "M42", kind: .emission, raDeg: 83.82, decDeg: -5.39, majArcmin: 60, haR: 800),
                       Target(id: "NGC7000", kind: .emission, raDeg: 314.7, decDeg: 44.3, majArcmin: 120, haR: 800)]
        let tracks = NightTracks.planTracks(for: targets, in: c)
        #expect(tracks.count == 2 && tracks[0].value.count == c.steps.count)
        #expect(tracks.allSatisfy { t in t.value.indices.allSatisfy { t.value[$0] <= t.usable[$0] + 1e-12 } })
        // M42 transits around local midnight; the North America sets in the evening.
        #expect(tracks[0].transitStep != nil)
        let options = Planner.build(tracks: tracks, config: PlannerConfig())
        let best = try #require(options.first)
        #expect(best.order.first == 1 || best.order == [0])
    }
}

/// Plans kept until hour goals are met (Jake, 2026-12-16): the project's filters and the hours wanted for each.
@Suite struct PlanGoalTests {
    static let tz = TimeZone(identifier: "America/New_York")!
    static let night = Date(timeIntervalSince1970: 1_797_440_400)      // 2026-12-16 17:00 UTC (noon local)

    @Test func goalsByFilter() {
        var e = PlanEntry(targetID: "NGC6888", targetName: "NGC 6888", filter: .d1)
        #expect(e.goals.isEmpty && !e.goalsMet)
        e.setGoal(4, for: .lQuad)
        e.setGoal(6, for: .d1)
        e.setGoal(0.1, for: .d2)                                         // at least half an hour
        #expect(e.goals.map { $0.filter } == [.d1, .d2, .lQuad])             // display order
        #expect(e.hourGoals?["D2"] == 0.5)
        e.setGoal(nil, for: .d2)
        #expect(e.goals.map { $0.filter } == [.d1, .lQuad])
        // One night with both filters, another with D1; a log without a filter counts as the entry's filter.
        e.setHours(2, on: Self.night, filter: .d1)
        e.setHours(1.5, on: Self.night, filter: .lQuad)
        e.logs.append(HourLog(night: Self.night.addingTimeInterval(86_400), hours: 3))
        #expect(e.hours(on: Self.night) == 3.5)
        #expect(e.hours(on: Self.night, filter: .d1) == 2)
        #expect(e.loggedHours(filter: .d1) == 5 && e.loggedHours(filter: .lQuad) == 1.5)
        #expect(e.remaining(.d1) == 1 && e.remaining(.lQuad) == 2.5)
        // Setting one filter's hours leaves the other filter's log that night alone.
        e.setHours(2.5, on: Self.night, filter: .d1)
        #expect(e.hours(on: Self.night, filter: .lQuad) == 1.5 && e.loggedHours(filter: .d1) == 5.5)
        #expect(!e.goalsMet)
        let p = e.goalProgress
        #expect(p.logged == 7 && p.goal == 10)
        e.setHours(1, on: Self.night.addingTimeInterval(2 * 86_400), filter: .d1)   // D1 over its goal: capped
        e.setHours(3, on: Self.night.addingTimeInterval(2 * 86_400), filter: .lQuad)
        #expect(e.goalsMet)
        #expect(e.goalProgress.logged == 10)
    }

    @Test func filterTonightFollowsTheGoalsAndTheMoon() {
        var e = PlanEntry(targetID: "IC1805", targetName: "IC 1805", filter: .d2)
        #expect(e.filterTonight(moonIllumination: 0) == .d2)             // no goals: the entry's filter
        e.setGoal(10, for: .d1)
        e.setGoal(4, for: .lQuad)
        e.setHours(6, on: Self.night, filter: .d1)                       // D1 40% left, L-Quad 100% left
        #expect(e.filterTonight(moonIllumination: 0.2) == .lQuad)
        #expect(e.filterTonight(moonIllumination: 0.8) == .d1)           // bright Moon: narrowband first
        e.setHours(4, on: Self.night.addingTimeInterval(86_400), filter: .d1)
        #expect(e.filterTonight(moonIllumination: 0.8) == .lQuad)        // only broadband left
        e.setHours(4, on: Self.night, filter: .lQuad)
        #expect(e.goalsMet && e.filterTonight(moonIllumination: 0) == .d1)
    }

    @Test func keptUntilHoursDropsFinishedEntries() throws {
        var a = PlanEntry(targetID: "A", targetName: "A", filter: .d1)
        var b = PlanEntry(targetID: "B", targetName: "B", filter: .lQuad)
        a.setGoal(2, for: .d1)
        b.setGoal(3, for: .lQuad)
        a.setHours(2, on: Self.night, filter: .d1)
        var plan = Plan(name: "Goals", rigID: "FRA400", entries: [a, b], firstNight: Self.night, nights: 1,
                        keepUntilGoals: true)
        let later = Self.night.addingTimeInterval(20 * 86_400)
        #expect(!plan.isOver(at: later, timeZone: Self.tz))              // nights don't end it
        let tracks = [PlannerTests.track("A", 0, 120), PlannerTests.track("B", 0, 120)]
        let steps = (0..<120).map { Self.night.addingTimeInterval(5 * 3600 + Double($0) * 300) }
        let t = plan.timings(tracks: tracks, steps: steps, config: PlannerTests.config)
        #expect(t[0].dropped == .goalMet && t[1].dropped == nil)
        #expect(try #require(t[1].start) == steps[0])                    // B gets the whole night
        #expect(DropReason.goalMet.label == "Hours reached")
        plan.entries[1].setHours(3, on: Self.night, filter: .lQuad)
        #expect(plan.isOver(at: Self.night, timeZone: Self.tz))
        // The same plan kept for nights ignores the goals.
        plan.keepUntilGoals = false
        #expect(plan.isShooting(plan.entries[0]))
        #expect(!plan.isOver(at: Self.night, timeZone: Self.tz))
        #expect(plan.isOver(at: later, timeZone: Self.tz))
    }

    @Test func olderPlansDecode() throws {
        let night = try JSONEncoder().encode(Self.night)
        let json = """
        {"id":"\(UUID().uuidString)","name":"Old","rigID":"FRA400","created":\(String(decoding: night, as: UTF8.self)),
         "firstNight":\(String(decoding: night, as: UTF8.self)),"nights":5,"status":"active",
         "entries":[{"id":"\(UUID().uuidString)","targetID":"A","targetName":"A","filter":"D1","goal":"clean",
                     "logs":[{"night":\(String(decoding: night, as: UTF8.self)),"hours":2}]}]}
        """
        let plan = try JSONDecoder().decode(Plan.self, from: Data(json.utf8))
        #expect(!plan.untilGoals && plan.keepUntilGoals == nil)
        #expect(plan.entries[0].hourGoals == nil && plan.entries[0].logs[0].filter == nil)
        #expect(plan.entries[0].loggedHours(filter: .d1) == 2)
        var withGoals = plan
        withGoals.keepUntilGoals = true
        withGoals.entries[0].setGoal(5, for: .d1)
        let round = try JSONDecoder().decode(Plan.self, from: JSONEncoder().encode(withGoals))
        #expect(round == withGoals)
    }
}

/// Jake, 2026-12-16: plans count less moonlight against D1 and D2 blocks.
@Suite struct NarrowbandMoonTests {
    @Test func dualBandBlocksSufferLessFromTheMoon() throws {
        // Near full Moon (2026-12-24), M42 a few tens of degrees from it.
        let tz = TimeZone(identifier: "America/New_York")!
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = tz
        let c = NightContext(site: .home, day: cal.date(from: DateComponents(year: 2026, month: 12, day: 23, hour: 12))!)
        let m42 = Target(id: "M42", kind: .emission, raDeg: 83.82, decDeg: -5.39, majArcmin: 65, haR: 1000)
        let t = NightTracks.planTracks(for: [m42, m42, m42, m42], filters: [.uvIRCut, .d1, nil, .d1], in: c,
                                       narrowbandMoonlight: 0.25)
        let sums = t.map { $0.value.reduce(0, +) }
        #expect(sums[1] > sums[0] * 1.2)                 // D1 scores clearly higher under the Moon
        #expect(sums[2] == sums[0])                      // no filter = broadband
        #expect(t[1].usable == t[0].usable)              // usable time itself doesn't change
        let full = NightTracks.planTracks(for: [m42], filters: [.d1], in: c, narrowbandMoonlight: 1)
        // Audit F16: at 100% D1 still sees each line's own moonlight, and hydrogen-alpha's is weaker than V's, so
        // M42 (mostly hydrogen-alpha) gains on broadband, but less than at 25%.
        let fullSum = full[0].value.reduce(0, +)
        #expect(fullSum > sums[0] && fullSum < sums[1])
        let dark = NightTracks.planTracks(for: [m42], filters: [.d1], in: c, narrowbandMoonlight: 0)
        #expect(dark[0].value.reduce(0, +) >= sums[1])
    }

    @Test func settingDecodes() throws {
        #expect(PlannerSettings().narrowbandMoonlight == 0.25)
        let s = try JSONDecoder().decode(PlannerSettings.self, from: Data(#"{"narrowbandMoonlight":0.4}"#.utf8))
        #expect(s.narrowbandMoonlight == 0.4)
    }
}
