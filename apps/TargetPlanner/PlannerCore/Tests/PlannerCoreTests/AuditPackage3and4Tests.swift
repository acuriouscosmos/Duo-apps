import Foundation
import Testing
@testable import PlannerCore

/// Audit package 3 (2026-12-18): brightness presentation. F5, F6, D8, F7 and B11.
@Suite struct BrightnessPresentationTests {
    /// A survey-measured nebula: Hα 650, oxygen 26 (4%), sulfur 169 (26%), with ring, median and 90th percentile.
    static func measured(id: String = "N1", ha: Double = 650, oiii: Double = 26, sii: Double = 169,
                         major: Double = 60, kind: TargetKind = .emission) -> Target {
        let survey = SurveyEmission(source: .nsns, haR: ha, oiiiR: oiii, siiR: sii, haSNR: 100, oiiiSNR: 20, siiSNR: 30,
                                    haMedianR: ha * 0.8, haBackgroundR: 50, oiiiBackgroundR: 6, siiBackgroundR: 9,
                                    haP90R: ha * 1.6, oiiiMedianR: oiii * 0.7, siiMedianR: sii * 0.9)
        return Target(id: id, kind: kind, raDeg: 300, decDeg: 40, majArcmin: major, minArcmin: major / 2, haR: ha,
                      oiiiRatio: oiii / ha, confidence: "measured", survey: survey)
    }

    // F5: the lines in words; limits and estimates marked.
    @Test func lineSummaryInWords() throws {
        // Sulfur reads above the surroundings where Hα stands out (sulfur options A): (169 − 9) / (650 − 50).
        #expect(Self.measured().lineSummary == "Hydrogen-alpha strong, oxygen 4% of it, sulfur 27% above the surroundings")
        #expect(HydrogenStrength(rayleighs: 120) == .moderate && HydrogenStrength(rayleighs: 20) == .faint
                && HydrogenStrength(rayleighs: 3) == .veryFaint)
        // Faint LBN: oxygen is the class estimate, sulfur only a survey limit.
        let lbn = try #require(AuditFixTests.faintLBN().lineSummary)
        #expect(lbn.hasPrefix("Hydrogen-alpha faint, oxygen about 4% of it, sulfur under "), "\(lbn)")
        // Hα itself only a limit.
        let undetected = try #require(AuditFixTests.faintLBN(id: "X", haSNR: 1, ha: 2).lineSummary)
        #expect(undetected == "The survey didn't detect it: hydrogen-alpha under 6.0 rayleighs", "\(undetected)")
        // A type default for Hα says so.
        let guess = Target(id: "G", kind: .emission, raDeg: 0, decDeg: 0, majArcmin: 20, haR: 30, confidence: "default")
        #expect(guess.lineSummary?.hasPrefix("Hydrogen-alpha faint (estimate), oxygen about") == true)
        // Continuum targets have none.
        #expect(ScorerFactorTests.m51.lineSummary == nil)
    }

    // F5: tags only from measured or published ratios.
    @Test func lineTags() {
        #expect(Self.measured().lineTags.isEmpty)
        #expect(Self.measured(oiii: 200).lineTags == [.oxygenRich])
        #expect(Self.measured(sii: 300).lineTags == [.sulfurRich])
        // A remnant's class default sulfur (0.7) is not a measurement.
        let snr = Target(id: "S", kind: .snr, raDeg: 0, decDeg: 0, majArcmin: 30, haR: 40, confidence: "catalog")
        #expect(SIIRatio.resolve(snr).source == .typeDefault)
        #expect(snr.lineTags.isEmpty)
        // A published sulfur ratio counts (the Crescent's literature value is 0.3, under the threshold; the Veil's 0.6 over it).
        let veil = Target(id: "NGC6992", kind: .snr, raDeg: 314, decDeg: 31.7, majArcmin: 60, haR: 100, confidence: "catalog")
        if let lit = SIILiterature.value(for: veil), lit.ratio >= LineTag.sulfurRichRatio {
            #expect(veil.lineTags.contains(.sulfurRich))
        }
    }

    // F6: outline, above surroundings, typical and bright parts.
    @Test func fourNumbersPerLine() throws {
        let stats = Self.measured().lineStatistics
        #expect(stats.map(\.line) == [.hydrogen, .oxygen, .sulfur])
        let ha = stats[0]
        #expect(ha.kind == .measured && ha.outline == 650 && ha.aboveSurroundings == 600)
        #expect(ha.typical == 520 && abs((ha.brightParts ?? 0) - 1040) < 1e-9)
        #expect(stats[1].aboveSurroundings == 20 && stats[1].brightParts == nil)
        #expect(LineStatistics.text(-3, excess: true) == "none")
        #expect(LineStatistics.text(3.2, kind: .limit) == "under 3.2")
        // A line the survey didn't detect shows only its limit.
        let lbn = AuditFixTests.faintLBN().lineStatistics
        #expect(lbn[2].kind == .limit && lbn[2].typical == nil)
        // Radio remnants: the survey values are already the excess.
        let survey = SurveyEmission(source: .nsns, haR: 12, haSNR: 8, haMedianR: 10, haBackgroundR: 30)
        let radio = Target(id: "G73.9+0.9", kind: .snr, raDeg: 0, decDeg: 40, majArcmin: 20, haR: 12,
                           confidence: "measured", survey: survey)
        #expect(radio.isRadioRemnant && radio.lineStatistics.first?.aboveSurroundings == nil)
        // Not measured by the survey: no grid.
        #expect(AuditFixTests.faintLBN().isSurveyMeasured && Target(id: "C", kind: .emission, raDeg: 0, decDeg: 0,
                                                                    majArcmin: 1, haR: 50, confidence: "catalog").lineStatistics.isEmpty)
    }

    // D8: a percentile per line among measured targets that frame on the rig.
    @Test func percentilesPerLineAmongComparableTargets() throws {
        let tiny = Self.measured(id: "Tiny", ha: 5_000, major: 0.5)          // 0.5′: too small on the FRA400
        let guess = Target(id: "Guess", kind: .emission, raDeg: 0, decDeg: 0, majArcmin: 60, haR: 10_000, confidence: "default")
        let limit = AuditFixTests.faintLBN(id: "Limit", haSNR: 1, ha: 2)
        let a = Self.measured(id: "A", ha: 100, oiii: 10, sii: 20)
        let b = Self.measured(id: "B", ha: 300, oiii: 3, sii: 90)
        let c = Self.measured(id: "C", ha: 900, oiii: 30, sii: 50)
        let all = [tiny, guess, limit, a, b, c]
        #expect(!Rig.fra400.frames(tiny) && Rig.rc6.frames(tiny) == false)
        let index = BrightnessIndex(targets: all, rig: .fra400)
        #expect(index.count(.hydrogen) == 3)                                 // the tiny one, the guess and the limit are out
        #expect(index.percentile(of: c, line: .hydrogen) == 2.0 / 3)
        #expect(index.percentile(of: b, line: .oxygen) == 0)
        #expect(index.percentile(of: b, line: .sulfur) == 2.0 / 3)
        #expect(index.percentile(of: guess, line: .hydrogen) == nil && index.percentile(of: limit, line: .hydrogen) == nil)
        // The whole-catalog index leaves the guess out too (it was counted before D8).
        #expect(Catalog(targets: all).brightnessIndex.count(.hydrogen) == 4)
    }

    // F7: the ladder, brightest first, with logged results; display only.
    @Test func brightnessLadder() throws {
        let refs = BrightnessLadder.lineReferences.enumerated().map { i, id in
            Self.measured(id: id, ha: 2_000 / Double(i + 1))
        }
        var lookup = Dictionary(uniqueKeysWithValues: refs.map { ($0.id, $0) })
        let logged = Self.measured(id: "Sh2-101", ha: 300)
        lookup[logged.id] = logged
        // A reference with only a guess is left out.
        lookup["HFG1"] = Target(id: "HFG1", kind: .pn, raDeg: 0, decDeg: 0, majArcmin: 10, haR: 9, confidence: "default")
        let result = IntegrationResult(date: .now, targetID: "Sh2-101", targetName: "Sh2-101", rigID: "FRA400",
                                       filter: .d1, snrDB: 38, hours: 10)
        let me = Self.measured(id: "Me", ha: 210)
        let rungs = try #require(BrightnessLadder.rungs(for: me, results: [result], lookup: { lookup[$0] }))
        #expect(rungs.map(\.value) == rungs.map(\.value).sorted(by: >))
        #expect(rungs.count == BrightnessLadder.lineReferences.count - 1 + 2)
        #expect(!rungs.contains { $0.target.id == "HFG1" })
        let mine = try #require(rungs.first { $0.target.id == "Sh2-101" })
        #expect(mine.results.count == 1 && !mine.isReference)
        let n = BrightnessLadder.neighbours(in: rungs)
        #expect(n.brighter?.value == 222.22222222222223 || (n.brighter?.value ?? 0) > 210)
        #expect((n.fainter?.value ?? .infinity) < 210)
        // Galaxies by surface brightness, smaller first; clusters have no ladder.
        let g = try #require(BrightnessLadder.rungs(for: ScorerFactorTests.m51, results: [], lookup: { _ in nil }))
        #expect(g.count == 1 && g[0].isCurrent)
        #expect(BrightnessLadder.rungs(for: Target(id: "M45", kind: .openCluster, raDeg: 0, decDeg: 0, majArcmin: 100),
                                       results: [], lookup: { _ in nil }) == nil)
    }

    // B11: the reason line no longer names the model's filter.
    @Test func reasonLineNamesNoFilter() {
        let row = Scorer.score(Self.measured(ha: 5_000), track: ScorerFactorTests.track(), rig: .fra400, flag: nil,
                               moonIllumination: 0)
        #expect(!row.reason.contains("D1") && !row.reason.contains("D2"), "\(row.reason)")
    }
}

/// Audit package 4 (2026-12-18): tonight in time. F1, F3, F4, F8.
@Suite struct TonightInTimeTests {
    static let day = Date(timeIntervalSince1970: 1_797_872_400)             // 2026-12-21 noon local
    static let targets = [
        Target(id: "M42", kind: .emission, raDeg: 83.82, decDeg: -5.39, majArcmin: 60, haR: 800),
        Target(id: "NGC7000", kind: .emission, raDeg: 314.7, decDeg: 44.3, majArcmin: 120, haR: 700),
        Target(id: "M31", kind: .galaxy, raDeg: 10.68, decDeg: 41.27, majArcmin: 178, sbV: 22.8, confidence: "catalog"),
    ]

    @Test func stepIndex() throws {
        let c = NightContext(site: .home, day: Self.day)
        let first = try #require(c.steps.first), last = try #require(c.steps.last)
        #expect(c.stepIndex(atOrAfter: first.addingTimeInterval(-3600)) == 0)
        #expect(c.stepIndex(atOrAfter: first) == 0)
        #expect(c.stepIndex(atOrAfter: first.addingTimeInterval(1)) == 1)
        #expect(c.stepIndex(atOrAfter: last.addingTimeInterval(1)) == c.steps.count)
    }

    // F1: from now at dusk is the whole night; mid-night counts only the rest; after dawn nothing is left.
    @Test func rankingFromNow() throws {
        let c = NightContext(site: .home, day: Self.day)
        let whole = NightTracks(context: c, targets: Self.targets)
        let dusk = try #require(c.darkStart)
        let atDusk = NightTracks(context: c, targets: Self.targets, from: dusk.addingTimeInterval(-600))
        #expect(atDusk.startStep == 0 && !atDusk.isPartial)
        for (a, b) in zip(whole.summaries, atDusk.summaries) {
            #expect(a.usableMinutes == b.usableMinutes && a.upMinutes == b.upMinutes && a.skyMu == b.skyMu && !b.partial)
        }
        #expect(whole.ranked(rig: .fra400).map(\.score) == atDusk.ranked(rig: .fra400).map(\.score))

        // 11 PM local: the North America Nebula has set below the 30° profile; M42 has less time left.
        let mid = c.steps[c.stepIndex(atOrAfter: Self.day.addingTimeInterval(11 * 3600))]
        let later = NightTracks(context: c, targets: Self.targets, from: mid)
        #expect(later.isPartial)
        #expect(later.summaries[0].upMinutes > 0 && later.summaries[0].upMinutes < whole.summaries[0].upMinutes)
        #expect(whole.summaries[1].upMinutes > 0 && later.summaries[1].upMinutes == 0)
        let rows = later.ranked(rig: .fra400, includeHidden: true)
        #expect(rows.first { $0.target.id == "NGC7000" }?.hidden == .notUpRestOfNight)
        #expect(rows.first { $0.target.id == "M42" }?.hidden == nil)

        let dawn = try #require(c.darkEnd)
        let after = NightTracks(context: c, targets: Self.targets, from: dawn.addingTimeInterval(60))
        #expect(after.startStep == c.steps.count)
        #expect(after.summaries.allSatisfy { $0.upMinutes == 0 && $0.usableMinutes == 0 })
        #expect(after.ranked(rig: .fra400).isEmpty)
    }

    // F1 + F8: re-timing from a start time keeps finished blocks as past, starts the rest at or after it.
    @Test func planFromNow() throws {
        let steps = (0..<120).map { Self.day.addingTimeInterval(6 * 3600 + Double($0) * 300) }
        let tracks = [PlannerTests.track("A", 0, 60), PlannerTests.track("B", 50, 120, transit: 90)]
        let entries = ["A", "B"].map { PlanEntry(targetID: $0, targetName: $0, filter: .d1) }
        let plan = Plan(name: "T", rigID: "FRA400", entries: entries, firstNight: Self.day)
        let config = PlannerConfig(meridianFlip: true)
        let whole = plan.timings(tracks: tracks, steps: steps, config: config)
        #expect(plan.timings(tracks: tracks, steps: steps, config: config, from: 0) == whole)
        #expect(whole.allSatisfy { !$0.past && $0.dropped == nil })
        // F8: flip time inside B's block, altitudes at its ends, horizon times.
        #expect(whole[1].flip == steps[90])
        #expect(whole[0].startAltitude != nil && whole[0].endAltitude != nil)
        #expect(whole[0].horizon == HorizonWindow(clears: nil, leaves: steps[59].addingTimeInterval(300)))
        #expect(whole[1].horizon == HorizonWindow(clears: steps[50], leaves: nil))

        // Mid-night, after A's block: A is past with its times, B starts at or after now.
        let handOff = try #require(whole[0].end)
        let from = steps.firstIndex { $0 >= handOff }! + 6
        let mid = plan.timings(tracks: tracks, steps: steps, config: config, from: from)
        #expect(mid[0].past && mid[0].start == whole[0].start && mid[0].end == whole[0].end)
        let restStart = try #require(mid[1].start)
        #expect(!mid[1].past && restStart >= steps[from])
        #expect(mid[1].flip == steps[90])
        // During A's block: A is re-timed from now (still running), not past.
        let during = plan.timings(tracks: tracks, steps: steps, config: config, from: 10)
        let duringStart = try #require(during[0].start)
        #expect(!during[0].past && duringStart >= steps[10])

        // After dawn: finished blocks stay past, nothing else is timed.
        let over = plan.timings(tracks: [PlannerTests.track("A", 0, 60), PlannerTests.track("B", 50, 120)], steps: steps,
                                config: config, from: steps.count)
        #expect(over.allSatisfy { $0.past || $0.dropped == .notUp })
        #expect(over[0].past)
    }

    @Test func slicedTrack() {
        let t = PlannerTests.track("A", 0, 60, transit: 30)
        let s = t.sliced(from: 20)
        #expect(s.value.count == 100 && s.transitStep == 10 && s.up.count == 100)
        #expect(t.sliced(from: 40).transitStep == nil)
        #expect(t.sliced(from: 500).value.isEmpty)
    }

    // F4: moonrise and moonset where the altitude crosses the horizon; moonless stretches have the Moon down.
    @Test func moonTimes() throws {
        for offset in [0, 7, 14, 21] {
            let c = NightContext(site: .home, day: Self.day.addingTimeInterval(Double(offset) * 86_400))
            let moon = MoonNight(context: c)
            let obs = Site.home.observer
            for event in [moon.rise, moon.set].compactMap({ $0 }) {
                let before = MoonNight.altitude(at: event.addingTimeInterval(-300), observer: obs) - MoonNight.horizonAltitude
                let after = MoonNight.altitude(at: event.addingTimeInterval(300), observer: obs) - MoonNight.horizonAltitude
                #expect((before < 0) != (after < 0))
                #expect(event >= (c.times.sunset ?? event) && event <= (c.times.sunrise ?? event))
            }
            let moonless = moon.moonless.reduce(0) { $0 + $1.hours }
            let downSteps = c.steps.indices.filter { c.moonAlt[$0] < 0 }.count
            #expect(abs(moonless - Double(downSteps) * 5 / 60) < 1e-6)
            _ = moon.summary(time: { $0.description })
        }
        // A night with the Moon down at dark start and end gives the whole window as one stretch.
        let full = MoonNight(rise: nil, set: nil, upAtSunset: false,
                             moonless: [TimeWindow(start: Self.day, end: Self.day.addingTimeInterval(3600))],
                             dark: TimeWindow(start: Self.day, end: Self.day.addingTimeInterval(3600)))
        #expect(full.moonlessSummary(time: { _ in "" }) == "Moonless dark all night")
        #expect(full.summary(time: { _ in "" }) == "Down all night")
    }

    // F3: the outlook lists tonight and the following nights from the feed.
    @Test func outlookFromFeed() throws {
        let rig = WidgetFeed.RigFeed(rigID: "FRA400", rigName: "FRA400",
                                     verdict: Verdict.evaluate(context: NightContext(site: .home, day: Self.day), forecast: nil,
                                                               rig: .fra400, thresholds: Thresholds()), top: [])
        var feed = WidgetFeed.make(context: NightContext(site: .home, day: Self.day), forecast: nil, now: Self.day,
                                   activeRigID: "FRA400", rigs: [rig])
        let next = WidgetFeed.make(context: NightContext(site: .home, day: Self.day.addingTimeInterval(86_400)), forecast: nil,
                                   now: Self.day, activeRigID: "FRA400", rigs: [rig])
        feed.nextNights = [next]
        let nights = feed.outlook(rigID: "FRA400", time: { $0.description })
        #expect(nights.count == 2 && nights[0].night < nights[1].night)
        #expect(feed.outlook(rigID: "RC6", time: { $0.description }).isEmpty)
    }
}
