import Foundation
import Testing
@testable import PlannerCore

/// Audit package 1 (2026-12-18): one test per logic fix. B2 and B3 are in MosaicTests.
@Suite struct AuditFixTests {
    /// A faint LBN-like target: Hα detected, oxygen and sulfur not.
    static func faintLBN(id: String = "LBN 290", haSNR: Double = 10, ha: Double = 20) -> Target {
        let survey = SurveyEmission(source: .nsns, haR: ha, oiiiR: 0.3, siiR: 0.5, haSNR: haSNR, oiiiSNR: 1,
                                    siiSNR: 1, haMedianR: ha * 0.9)
        return Target(id: id, kind: .emission, raDeg: 300, decDeg: 40, majArcmin: 60, minArcmin: 30,
                      haR: haSNR >= 3 ? ha : 3 * ha / haSNR, oiiiRatio: 0.04, confidence: "measured", survey: survey)
    }

    // B6: the sulfur estimate is capped at the survey's 3σ limit.
    @Test func sulfurEstimateCappedAtSurveyLimit() throws {
        let t = Self.faintLBN()
        #expect(t.survey?.siiLimit == 1.5)
        let r = SIIRatio.resolve(t)
        #expect(r.isLimit && r.source == .survey)
        #expect(abs(r.ratio - 1.5 / 20) < 1e-12)
        let l = try #require(t.lineIntensities)
        #expect(abs(l.siiR - 1.5) < 1e-9 && l.siiIsLimit)
        // The ranking's D2 input uses the capped ratio too.
        #expect(abs(t.signal(options: EstimateOptions()).siiRatio - 1.5 / 20) < 1e-12)
        // Under the limit, the class value stands.
        let bright = Self.faintLBN(ha: 4)
        #expect(SIIRatio.resolve(bright).isLimit == false)
    }

    // B7: each value on a row is marked for what it is.
    @Test func rowMarksEachValue() throws {
        let l = try #require(Self.faintLBN().lineIntensities)
        // Oxygen: catalog ratio 0.04 × 20 = 0.8 R, under the 0.9 R limit, so it's the class estimate.
        #expect(l.rowText == "Hydrogen-alpha 20 · oxygen about 0.8 · sulfur under 1.5 rayleighs", "\(l.rowText)")
        #expect(LineIntensities.value(650, source: .survey, isLimit: false) == "650")
        #expect(LineIntensities.value(40, source: .literature, isLimit: false) == "40")
    }

    // B18: an Hα upper limit is flagged, gets no percentile, sorts below values and ranks as uncertain.
    @Test func hydrogenUpperLimitIsCarried() throws {
        let limit = Self.faintLBN(id: "LBN 291", haSNR: 1, ha: 2)
        #expect(limit.haIsUpperLimit && limit.isBrightnessUncertain)
        #expect(limit.lineIntensities?.haIsLimit == true)
        #expect(limit.brightnessPhrase == "hydrogen-alpha under 6 rayleighs (survey)")
        let measured = Self.faintLBN()
        let catalog = Catalog(targets: [limit, measured,
                                        Target(id: "B", kind: .emission, raDeg: 0, decDeg: 0, majArcmin: 10, haR: 5, confidence: "catalog")])
        #expect(catalog.brightnessPercentile(of: limit) == nil)
        #expect(catalog.brightnessPercentile(of: measured) == 0.5)

        let rows = [limit, measured].map { t in
            Scorer.score(t, track: ScorerFactorTests.track(), rig: .fra400, flag: nil, moonIllumination: 0)
        }
        // 6 R limit sorts below the 2nd target's 20 R, and also below a 1 R measured value.
        let faint = Target(id: "F", kind: .emission, raDeg: 0, decDeg: 0, majArcmin: 60, haR: 1, confidence: "catalog")
        let all = rows + [Scorer.score(faint, track: ScorerFactorTests.track(), rig: .fra400, flag: nil, moonIllumination: 0)]
        #expect(TargetList.sorted(all, by: .hydrogen).map(\.target.id) == ["LBN 290", "F", "LBN 291"])
        // Ranked like a guess: brightness factor halved with the default switch on.
        let on = Scorer.score(limit, track: ScorerFactorTests.track(), rig: .fra400, flag: nil, moonIllumination: 0)
        let off = Scorer.score(limit, track: ScorerFactorTests.track(), rig: .fra400, flag: nil, moonIllumination: 0,
                               estimatePenalty: 1)
        #expect(abs(on.c - off.c * Scorer.estimatePenalty) < 1e-12)
    }

    // B20: the precomputed percentile matches a brute-force count.
    @Test func percentileIndexMatchesBruteForce() {
        var targets: [Target] = []
        for i in 0..<50 {
            let line = i % 2 == 0
            let ha: Double? = line ? Double((i * 37) % 23) : nil
            let mu: Double? = line ? nil : 20 + Double(i % 7) * 0.5
            let kind: TargetKind = line ? .emission : .galaxy
            targets.append(Target(id: "T\(i)", kind: kind, raDeg: 0, decDeg: 0, majArcmin: 10, sbV: mu, haR: ha,
                                  confidence: "catalog"))
        }
        let catalog = Catalog(targets: targets)
        let lineValues: [Double] = targets.compactMap { (t: Target) -> Double? in t.lineIntensities?.haR }
        for t in targets {
            var expected: Double?
            if let ha = t.haR {
                let below = lineValues.filter { (v: Double) -> Bool in v < ha }.count
                expected = Double(below) / Double(lineValues.count)
            } else if let mu = t.sbV {
                let same: [Double] = targets.filter { (o: Target) -> Bool in o.kind == t.kind }.compactMap { (o: Target) -> Double? in o.sbV }
                let fainter = same.filter { (v: Double) -> Bool in v > mu }.count
                expected = Double(fainter) / Double(same.count)
            }
            let got = catalog.brightnessPercentile(of: t)
            #expect(got == expected, "\(t.id)")
        }
    }

    // B5: a search finds hidden rows (not up tonight) without "Show hidden".
    @Test func searchIncludesHiddenRows() {
        let m31 = Target(id: "M31", kind: .galaxy, raDeg: 10.7, decDeg: 41.3, majArcmin: 190, sbV: 22, confidence: "catalog")
        let notUp = TrackSummary(targetIndex: 0, usableMinutes: 0, upMinutes: 0, skyMu: nil, skyMuNoMoon: nil,
                                 transmission: 1, seeing: nil, moonSeparation: nil, maxAltitude: -5, transit: nil)
        let row = Scorer.score(m31, track: notUp, rig: .fra400, flag: nil, moonIllumination: 0)
        #expect(row.hidden == .notUp)
        #expect(TargetList.filter([row], query: "", showHidden: false) { _ in true }.isEmpty)
        #expect(TargetList.filter([row], query: "m31", showHidden: false) { _ in true }.count == 1)
        #expect(TargetList.filter([row], query: "M 31", showHidden: false) { _ in false }.isEmpty)
    }

    // B8: D1 and D2 in the ranked list see the plans' share of the moonlight.
    @Test func narrowbandSeesPartOfTheMoon() throws {
        let track = TrackSummary(targetIndex: 0, usableMinutes: 300, upMinutes: 300, skyMu: 17.0, skyMuNoMoon: 18.6,
                                 transmission: 1, seeing: nil, moonSeparation: 40, maxAltitude: 70, transit: nil)
        // Mixing fluxes: all of the Moon gives the moonlit sky, none gives the dark sky.
        #expect(abs(track.skyMu(moonScale: 1)! - 17.0) < 1e-9)
        #expect(abs(track.skyMu(moonScale: 0)! - 18.6) < 1e-9)
        let quarter = try #require(track.skyMu(moonScale: 0.25))
        #expect(quarter > 17.0 && quarter < 18.6)
        let nebula = Target(id: "N", kind: .emission, raDeg: 0, decDeg: 0, majArcmin: 30, haR: 300, oiiiRatio: 0.1,
                            confidence: "catalog")
        let plansShare = Scorer.score(nebula, track: track, rig: .fra400, flag: nil, moonIllumination: 0.9,
                                      options: EstimateOptions(narrowbandMoonlight: 0.25))
        let allMoon = Scorer.score(nebula, track: track, rig: .fra400, flag: nil, moonIllumination: 0.9,
                                   options: EstimateOptions(narrowbandMoonlight: 1))
        let d1Quarter = try #require(plansShare.cleanByFilter[.d1]), d1All = try #require(allMoon.cleanByFilter[.d1])
        #expect(d1Quarter < d1All)
        // Broadband is unchanged.
        #expect(plansShare.cleanByFilter[.uvIRCut] == allMoon.cleanByFilter[.uvIRCut])
    }

    // B12: an entry's filter follows the Moon of the night it is shot.
    @Test func entryFilterFollowsItsNightsMoon() {
        var e = PlanEntry(targetID: "NGC7000", targetName: "NGC 7000", filter: .d1)
        e.setGoal(10, for: .d1)
        e.setGoal(10, for: .uvIRCut)
        e.setHours(6, on: Date(timeIntervalSince1970: 0), filter: .d1)
        #expect(e.filterTonight(moonIllumination: 0.05) == .uvIRCut)     // most left to do
        #expect(e.filterTonight(moonIllumination: 0.9) == .d1)           // bright Moon: narrowband first
    }

    // B14: only the newest run's result is kept.
    @Test func onlyTheNewestRunCounts() {
        var runs = RunGeneration()
        let first = runs.next()
        let second = runs.next()
        #expect(!runs.isCurrent(first) && runs.isCurrent(second))
    }

    // B15: a cached forecast for another site counts as no cache.
    @Test func forecastCacheIsTiedToTheSite() async throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "B15-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let cache = ForecastCache(directory: dir)
        let home = Sites.eastProvidence
        let now = ISO8601DateFormatter().date(from: "2026-12-21T20:00:00Z")!
        _ = try cache.store(raw: Fixture.data("forecast/v2-arrays.json"), fetchedAt: now.addingTimeInterval(-600), site: home)
        let entry = try #require(cache.load())
        #expect(entry.isFor(home))
        let away = Observer(latitude: 44.3, longitude: -68.2)
        #expect(!entry.isFor(away))
        let service = ForecastService(client: ForecastClient(transport: FakeTransport()), cache: cache,
                                      keyProvider: { "k" }, clock: { now })
        // A 10-minute-old cache blocks a foreground call at home; at another site there is no cache to wait for.
        let atHome = await service.decision(for: .foreground, site: home)
        let elsewhere = await service.decision(for: .foreground, site: away)
        #expect(!atHome.isAllowed && elsewhere.isAllowed)
    }

    // B19: the hourly list breaks at local midnight.
    @Test func hourlyListBreaksByLocalDay() throws {
        let f = try ForecastDecoder.decode(Fixture.data("forecast/v2-arrays.json"))
        let ny = TimeZone(identifier: "America/New_York")!
        let days = f.hoursByDay(timeZone: ny, limit: 81)
        #expect(days.flatMap(\.hours) == Array(0..<min(f.hourCount, 81)))
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = ny
        for d in days {
            #expect(d.hours.allSatisfy { cal.startOfDay(for: f.date(ofHour: $0)) == d.day })
        }
    }
}
