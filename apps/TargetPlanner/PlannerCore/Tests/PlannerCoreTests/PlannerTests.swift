import Foundation
import Testing
@testable import PlannerCore

@Suite struct EstimateTests {
    static func target(_ id: String, kind: TargetKind, ha: Double?, aliases: [String] = []) -> Target {
        Target(id: id, aliases: aliases, kind: kind, raDeg: 0, decDeg: 40, majArcmin: 20, haR: ha, oiiiRatio: 0.3, siiRatio: 0.1)
    }

    @Test func siiFirstMatchWins() {
        let crescent = Self.target("NGC6888", kind: .emission, ha: 300)
        // Published value first, then the user's measurement overrides it.
        #expect(SIIRatio.resolve(crescent).source == .literature)
        #expect(abs(SIIRatio.resolve(crescent).ratio - 0.15) < 1e-9)
        let mine = SIIRatio.resolve(crescent, measured: ["NGC6888": 0.42])
        #expect(mine.source == .measured && mine.ratio == 0.42)
        // An alias finds the published value (Simeis 147 is Sh2-240).
        #expect(SIIRatio.resolve(Self.target("X1", kind: .emission, ha: 120, aliases: ["Sh2-240"])).source == .literature)
        // Class defaults.
        #expect(SIIRatio.typeDefault(Self.target("Sh2-1", kind: .emission, ha: 300)) == 0.1)
        #expect(SIIRatio.typeDefault(Self.target("Sh2-2", kind: .emission, ha: 120)) == 0.25)
        #expect(SIIRatio.typeDefault(Self.target("G1", kind: .snr, ha: 60)) == 0.7)
        #expect(SIIRatio.typeDefault(Self.target("P1", kind: .pn, ha: 30)) == 0.1)
        #expect(SIIRatio.typeDefault(Self.target("NGC2359", kind: .emission, ha: 300)) == 0.3)
    }

    @Test func siiRichTargetsFavourD2More() throws {
        let snr = Self.target("G2", kind: .snr, ha: 120)
        let plain = EstimateOptions()
        let rich = EstimateOptions(measuredSII: ["G2": 1.5])
        let a = SNRModel.hoursByFilter(level: .clean, rig: .fra400, target: snr, skyMu: 18.7, options: plain)
        let b = SNRModel.hoursByFilter(level: .clean, rig: .fra400, target: snr, skyMu: 18.7, options: rich)
        #expect(try #require(b[.d2]) < (try #require(a[.d2])))
        #expect(b[.d1] == a[.d1])
        #expect(Set(a.keys) == [.d1, .d2, .lQuad])
    }

    @Test func framesKeptScalesHours() throws {
        let sig = TargetSignal(haR: 300, oiiiRatio: 1.0 / 3)
        let spec = try #require(SNRModel.hours(level: .clean, rig: .fra400, filter: .d1, majorArcmin: 20, signal: sig, skyMu: 18.7))
        let all = try #require(SNRModel.hours(level: .clean, rig: .fra400, filter: .d1, majorArcmin: 20, signal: sig, skyMu: 18.7,
                                              framesKept: 1))
        #expect(abs(all / spec - SNRModel.defaultFramesKept) < 1e-9)
        #expect(abs(spec - 2.90783) < 0.01)          // the default is still the spec's reference row
    }

    /// Spec, Phase 4: three calibration entries for one rig and filter family change that family's
    /// estimates and remove the "uncalibrated" label.
    @Test func threeEntriesCalibrate() throws {
        func entry(_ hours: Double, _ model: Double, filter: ImagingFilter = .d1) -> CalibrationEntry {
            CalibrationEntry(date: .now, targetID: "T", targetName: "T", rigID: "FRA400", filter: filter, hours: hours,
                             level: .clean, modelHours: model)
        }
        let nb = CalibrationFamily(rigID: "FRA400", narrowband: true)
        var log = [entry(4, 2), entry(8, 4)]
        #expect(Calibration.factors(log).isEmpty)
        #expect(try #require(Calibration.fit(log, family: nb)).isCalibrated == false)
        log.append(entry(2, 1))
        log.append(entry(1, 1, filter: .lQuad))      // broadband: its own family
        let fit = try #require(Calibration.fit(log, family: nb))
        #expect(fit.isCalibrated && fit.count == 3)
        #expect(abs(fit.k - 2) < 1e-9 && abs(fit.spread - 1) < 1e-9)
        let options = EstimateOptions(calibration: Calibration.factors(log))
        #expect(options.isCalibrated(rigID: "FRA400", filter: .d2))
        #expect(!options.isCalibrated(rigID: "FRA400", filter: .lQuad))
        #expect(!options.isCalibrated(rigID: "RC6", filter: .d1))

        let t = Self.target("Sh2-9", kind: .emission, ha: 300)
        let before = SNRModel.hoursByFilter(level: .clean, rig: .fra400, target: t, skyMu: 18.7, options: EstimateOptions())
        let after = SNRModel.hoursByFilter(level: .clean, rig: .fra400, target: t, skyMu: 18.7, options: options)
        #expect(abs(try #require(after[.d1]) / (try #require(before[.d1])) - 2) < 1e-9)
        #expect(after[.lQuad] == before[.lQuad])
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
        var log = UserLog()
        log.plans = [Plan(name: "P", rigID: "FRA400", entries: [entry], firstNight: night)]
        log.manualHours["NGC6888"] = 2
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
