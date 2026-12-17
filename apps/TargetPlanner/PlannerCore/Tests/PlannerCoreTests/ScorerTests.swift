import Foundation
import Testing
@testable import PlannerCore

@Suite struct ScorerFactorTests {
    @Test func cloudAndAltitudeWeights() {
        #expect(Scorer.cloudWeight(0) == 1 && Scorer.cloudWeight(10) == 1)
        #expect(abs(Scorer.cloudWeight(35) - 0.5) < 1e-12)
        #expect(Scorer.cloudWeight(60) == 0 && Scorer.cloudWeight(100) == 0)
        #expect(Scorer.altitudeWeight(altitude: 30, limit: 30) == 0)
        #expect(abs(Scorer.altitudeWeight(altitude: 35, limit: 30) - 0.5) < 1e-12)
        #expect(Scorer.altitudeWeight(altitude: 60, limit: 30) == 1)
        #expect(Scorer.timeFactor(usableMinutes: 120) == 0.5)
        #expect(Scorer.timeFactor(usableMinutes: 600) == 1)
    }

    @Test func framingBands() throws {
        #expect(Scorer.framing(fill: 0.039, longSideFill: 0.03) == nil)
        let small = try #require(Scorer.framing(fill: 0.15, longSideFill: 0.1))
        #expect(abs(small.f - pow(0.5, 0.6)) < 1e-12 && !small.mosaic)
        #expect(Scorer.framing(fill: 0.5, longSideFill: 0.33)?.f == 1)
        #expect(Scorer.framing(fill: 1.2, longSideFill: 0.8)?.f == 0.8)
        let mosaic = try #require(Scorer.framing(fill: 2, longSideFill: 1.4))
        #expect(mosaic.f == 0.35 && mosaic.mosaic)
        #expect(Scorer.framing(fill: 3.5, longSideFill: 2.1) == nil)
    }

    @Test func brightnessAndSeeing() {
        #expect(Scorer.brightnessFactor(cleanHours: 1.5) == 1)
        #expect(Scorer.brightnessFactor(cleanHours: 150) == 0)
        #expect(abs(Scorer.brightnessFactor(cleanHours: (2.0 * 150).squareRoot()) - 0.5) < 1e-12)
        #expect(abs(Scorer.seeingFactor(0) - 0.4) < 1e-12)
        #expect(abs(Scorer.seeingFactor(5) - 1) < 1e-12)
        #expect(Scorer.isSeeingLimited(.rc6) && !Scorer.isSeeingLimited(.fra400))
    }

    static func track(usable: Double = 300, sky: Double = 18.7, seeing: Double? = nil) -> TrackSummary {
        TrackSummary(targetIndex: 0, usableMinutes: usable, upMinutes: usable, skyMu: sky, skyMuNoMoon: sky,
                     transmission: 1, seeing: seeing, moonSeparation: nil, maxAltitude: 70, transit: nil)
    }

    static let m51 = Target(id: "M51", kind: .galaxy, raDeg: 202.47, decDeg: 47.2, majArcmin: 13.7, sbV: 22.1,
                            confidence: "catalog")

    @Test func scoreUsesTheIntegrationModel() throws {
        // M51 on the RC6 under 18.7 with the L-Quad: 4.5 h to Clean (spec reference table) → C ≈ 0.81.
        let row = Scorer.score(Self.m51, track: Self.track(), rig: .rc6, flag: nil, moonIllumination: 0,
                               options: EstimateOptions(filters: [.d1, .d2, .lQuad]))
        let clean = try #require(row.cleanHours)
        #expect(abs(clean - 4.50145) < 0.01)
        #expect(row.filter == .lQuad)
        let c = 1 - (log10(clean) - log10(2.0)) / (log10(150.0) - log10(2.0))
        #expect(abs(row.c - c) < 1e-9)
        // The UV/IR cut (in the wheel by default) beats the L-Quad on a galaxy; the L-Quad out of the wheel is never picked.
        let wheel = Scorer.score(Self.m51, track: Self.track(), rig: .rc6, flag: nil, moonIllumination: 0,
                                 options: EstimateOptions(filters: PlannerSettings.defaultFilters))
        #expect(wheel.filter == .uvIRCut && (wheel.cleanHours ?? 99) < clean && wheel.cleanByFilter[.lQuad] == nil)
        #expect(row.s == 1, "no forecast seeing → S = 1")
        let expected = 100 * pow(1.0, 0.35) * pow(row.f, 0.25) * pow(c, 0.30)
        #expect(abs(row.score - expected) < 1e-9)
        #expect(row.hidden == nil)
    }

    @Test func seeingOnlyForSmallTargetsOnTheRC6() {
        let small = Target(id: "M1", kind: .snr, raDeg: 83.63, decDeg: 22.01, majArcmin: 8, haR: 300,
                           oiiiRatio: 1, siiRatio: 0.5, confidence: "catalog")
        let rc6 = Scorer.score(small, track: Self.track(seeing: 2), rig: .rc6, flag: nil, moonIllumination: 0)
        #expect(abs(rc6.s - 0.64) < 1e-12)
        let fra = Scorer.score(small, track: Self.track(seeing: 2), rig: .fra400, flag: nil, moonIllumination: 0)
        #expect(fra.s == 1)
        // M51 is 13.7′, over the 10′ limit.
        #expect(Scorer.score(Self.m51, track: Self.track(seeing: 2), rig: .rc6, flag: nil, moonIllumination: 0).s == 1)
    }

    @Test func historyFlags() {
        let faint = Target(id: "NGC891", kind: .galaxy, raDeg: 35.6, decDeg: 42.35, majArcmin: 13, sbV: 23.37)
        let plain = Scorer.score(faint, track: Self.track(usable: 120), rig: .rc6, flag: nil, moonIllumination: 0)
        let going = Scorer.score(faint, track: Self.track(usable: 120), rig: .rc6, flag: .inProgress, moonIllumination: 0)
        #expect(plain.score < 85)
        #expect(abs(going.score - plain.score * 1.15) < 1e-9)
        #expect(Scorer.score(faint, track: Self.track(), rig: .rc6, flag: .done, moonIllumination: 0).hidden == .done)
        #expect(Scorer.score(faint, track: Self.track(), rig: .rc6, flag: .skip, moonIllumination: 0).hidden == .skip)
    }

    @Test func reasonLines() {
        let faint = Target(id: "NGC891", kind: .galaxy, raDeg: 35.6, decDeg: 42.35, majArcmin: 13, sbV: 23.37)
        let moonlit = TrackSummary(targetIndex: 0, usableMinutes: 300, upMinutes: 300, skyMu: 17.6, skyMuNoMoon: 18.6,
                                   transmission: 1, seeing: nil, moonSeparation: 34, maxAltitude: 70, transit: nil)
        let row = Scorer.score(faint, track: moonlit, rig: .rc6, flag: nil, moonIllumination: 0.88)
        #expect(row.reason == "Moon 88% at 34° away", "\(row.reason)")
        let short = Scorer.score(faint, track: Self.track(usable: 30), rig: .rc6, flag: nil, moonIllumination: 0,
                                 minimumWindowMinutes: 0)
        #expect(short.reason.hasPrefix("Above your horizon for only 0.5 hours"), "\(short.reason)")
        let cluster = Target(id: "M45", kind: .openCluster, raDeg: 56.75, decDeg: 24.1, majArcmin: 150, vmag: 1.6)
        let good = Scorer.score(cluster, track: Self.track(), rig: .fra400, flag: nil, moonIllumination: 0)
        #expect(good.reason.hasPrefix("Up 5.0 hours"), "\(good.reason)")
    }

    @Test func guessedBrightnessRanksLower() {
        let measured = Target(id: "X", kind: .emission, raDeg: 0, decDeg: 40, majArcmin: 60, haR: 60,
                              oiiiRatio: 0.15, siiRatio: 0.1, confidence: "catalog")
        let guessed = Target(id: "Y", kind: .emission, raDeg: 0, decDeg: 40, majArcmin: 60, haR: 60,
                             oiiiRatio: 0.15, siiRatio: 0.1, confidence: "default")
        let a = Scorer.score(measured, track: Self.track(), rig: .fra400, flag: nil, moonIllumination: 0)
        let b = Scorer.score(guessed, track: Self.track(), rig: .fra400, flag: nil, moonIllumination: 0)
        #expect(abs(b.c - a.c * Scorer.estimatePenalty) < 1e-12)
        let asSpec = Scorer.score(guessed, track: Self.track(), rig: .fra400, flag: nil, moonIllumination: 0,
                                  estimatePenalty: 1)
        #expect(asSpec.c == a.c, "toggle off ranks guesses like the spec")
    }
}

@Suite struct NightRankingTests {
    static let est = TimeZone(identifier: "America/New_York")!

    static func day(_ y: Int, _ m: Int, _ d: Int) -> Date {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = est
        return cal.date(from: DateComponents(year: y, month: m, day: d, hour: 12))!
    }

    @Test func nightContextGrid() {
        let ctx = NightContext(site: .home, day: Self.day(2026, 12, 21))
        // USNO: astronomical dark 17:58 to 05:29 EST on 21/22 Dec, 11.52 h.
        #expect(abs(ctx.darkHours - 11.52) < 0.1, "dark \(ctx.darkHours) h")
        #expect(ctx.steps.count == ctx.lst.count && ctx.steps.count == ctx.cloudWeight.count)
        #expect(!ctx.hasForecast && ctx.cloudWeight.allSatisfy { $0 == 1 })
    }

    @Test func moonFluxMatchesKrisciunasSchaefer() throws {
        // Full Moon 2026-12-24: the fast per-step path equals SkyBrightness.moonlight.
        let ctx = NightContext(site: .home, day: Self.day(2026, 12, 23))
        let prep = StepPrep(ctx)
        var checked = 0
        for i in ctx.steps.indices where ctx.moonAlt[i] > 0 {
            let mu = try #require(SkyBrightness.moonlight(phaseAngle: ctx.moonPhaseAngle, separation: 60,
                                                          moonAltitude: ctx.moonAlt[i], targetAltitude: 40, k: 0.20))
            let fast = prep.moonFlux(step: i, separation: 60, targetAltitude: 40)
            #expect(abs(-2.5 * log10(fast) - mu) < 1e-9)
            checked += 1
        }
        #expect(checked > 100)
        #expect(ctx.moonIllumination > 0.98)
    }

    @Test func moonBrightensTheSky() throws {
        let c = try BundledCatalog.load()
        let m45 = try #require(c.target(id: "M45"))
        let dark = NightTracks(context: NightContext(site: .home, day: Self.day(2027, 1, 7)), targets: [m45])
        let full = NightTracks(context: NightContext(site: .home, day: Self.day(2026, 12, 23)), targets: [m45])
        let skyDark = try #require(dark.summaries[0].skyMu)
        let skyFull = try #require(full.summaries[0].skyMu)
        #expect(skyDark > 18.3 && skyDark <= 18.7, "new moon sky \(skyDark)")
        #expect(skyFull < skyDark - 0.5, "full moon near the Pleiades \(skyFull)")
        #expect(full.summaries[0].moonSeparation != nil && dark.summaries[0].moonSeparation == nil)
    }

    @Test func raisingTheHorizonRemovesATarget() throws {
        let c = try BundledCatalog.load()
        let m31 = try #require(c.target(id: "M31"))
        let ctx = NightContext(site: .home, day: Self.day(2026, 12, 13))
        let before = NightTracks(context: ctx, targets: [m31])
        #expect(before.summaries[0].usableMinutes > 120)

        var site = Site.home
        for p in NightTracks.curve(for: m31, in: ctx) where p.altitude > p.horizon {
            let i = Int(p.azimuth / 10)
            site.horizon[i] = 90
            site.horizon[i + 1] = 90
        }
        let blocked = NightTracks(context: NightContext(site: site, day: Self.day(2026, 12, 13)), targets: [m31])
        #expect(blocked.summaries[0].upMinutes == 0)
        #expect(blocked.ranked(rig: .fra400).isEmpty)
        #expect(blocked.ranked(rig: .fra400, includeHidden: true).first?.hidden == .notUp)
    }

    @Test func cloudsCutUsableTime() throws {
        let forecast = try ForecastDecoder.decode(Fixture.data("forecast/v2-real-2026-12-13.json"))
        let c = try BundledCatalog.load()
        let targets = ["M31", "M42", "NGC1499", "M45"].compactMap { c.target(id: $0) }
        let clear = NightTracks(context: NightContext(site: .home, day: Self.day(2026, 12, 13)), targets: targets)
        let ctx = NightContext(site: .home, day: Self.day(2026, 12, 13), forecast: forecast)
        #expect(ctx.forecastCoverage > 0.9)
        let cloudy = NightTracks(context: ctx, targets: targets)
        for (a, b) in zip(clear.summaries, cloudy.summaries) {
            #expect(b.usableMinutes <= a.usableMinutes + 1e-9)
            #expect(b.usableMinutes <= b.upMinutes + 1e-9)
            #expect(abs(a.upMinutes - b.upMinutes) < 1e-9)
        }
    }

    @Test func fullCatalogRankingHonoursFieldLimits() throws {
        let catalog = try BundledCatalog.load(minDec: BundledCatalog.minDec)
        let ctx = NightContext(site: .home, day: Self.day(2026, 12, 13))
        let clock = ContinuousClock()
        var tracks: NightTracks?
        let elapsed = clock.measure { tracks = NightTracks(context: ctx, targets: catalog.targets) }
        let night = try #require(tracks)
        print("Ranked \(catalog.targets.count) targets × \(ctx.steps.count) steps in \(elapsed) (debug build, Mac runner)")

        for rig in Rig.defaults {
            let rows = night.ranked(rig: rig)
            let short = rig.fovShortDeg * 60, long = rig.fovLongDeg * 60
            #expect(rows.allSatisfy { $0.target.majArcmin / short >= 0.04 }, "\(rig.id): nothing under 4% fill")
            #expect(rows.allSatisfy { $0.target.majArcmin <= 2 * long }, "\(rig.id): nothing over 2× the long side")
            #expect(rows.allSatisfy { $0.track.upMinutes >= 60 })
            #expect(zip(rows, rows.dropFirst()).allSatisfy { ($0.score * 10).rounded() >= ($1.score * 10).rounded() })
            print("\(rig.id): \(rows.count) shown; top 10:")
            for r in rows.prefix(10) {
                let score = String(format: "%5.1f", r.score), hours = String(format: "%.1f h", r.usableHours)
                print("  \(score) \(r.target.displayName) \(r.target.commonName ?? "") \(r.filter?.rawValue ?? "-") \(hours) — \(r.reason)")
            }
        }
        let wide = night.ranked(rig: .fra400).prefix(20).map(\.target.id)
        #expect(wide.contains("NGC1499"), "California in the FRA400 top 20: \(wide)")
        #expect(wide.contains("M42"), "M42 in the FRA400 top 20: \(wide)")
    }
}
