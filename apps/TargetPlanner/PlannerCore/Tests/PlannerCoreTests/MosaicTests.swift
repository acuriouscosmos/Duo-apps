import Foundation
import Testing
@testable import PlannerCore

@Suite struct MosaicTests {
    /// Spec, Phase 5: a 2 × 2 grid at 15% overlap on the FRA400 covers 8.9° × 5.9°.
    @Test func twoByTwoCoverage() {
        let cov = MosaicSpec(rows: 2, columns: 2, overlap: 0.15).coverage(rig: .fra400)
        #expect(abs(cov.long - 8.9) < 0.05 && abs(cov.short - 5.9) < 0.05)
    }

    /// Panel centres against astropy's TAN (gnomonic) WCS, computed 2026-12-13 (tools: astropy.wcs,
    /// CRVAL = centre, CDELT = 1°, pixel = standard coordinates). Spec tolerance: 1 arc-minute.
    @Test(arguments: [
        (314.7, 44.3, 2, 2, 90.0, [(311.779885, 45.628062), (317.620115, 45.628062), (311.912414, 42.900896),
                                   (317.487586, 42.900896)]),
        (83.82, -5.39, 2, 3, 30.0, [(80.568206, -8.230478), (82.633665, -4.706261), (84.678272, -1.176018),
                                    (82.949713, -9.602763), (85.009005, -6.071437), (87.041415, -2.532428)]),
        (10.68, 41.27, 1, 2, 35.0, [(9.160196, 39.586992), (12.279731, 42.931969)]),
    ])
    func panelCentresMatchGnomonic(_ ra: Double, _ dec: Double, _ rows: Int, _ columns: Int, _ angle: Double,
                                   _ reference: [(Double, Double)]) {
        let spec = MosaicSpec(rows: rows, columns: columns, overlap: 0.15, angle: angle)
        let panels = Mosaic.panels(spec, rig: .fra400, center: Equatorial(ra: ra, dec: dec))
        #expect(panels.count == reference.count)
        for (p, r) in zip(panels, reference) {
            let sep = AstroMath.separation(lon1: p.center.ra, lat1: p.center.dec, lon2: r.0, lat2: r.1)
            #expect(sep * 60 < 1, "panel \(p.index): \(p.center.ra), \(p.center.dec) vs \(r.0), \(r.1)")
            #expect(sep * 3600 < 1, "panel \(p.index) off by \(sep * 3600) arc-seconds")
        }
    }

    @Test func westernPanelsFirst() {
        let center = Equatorial(ra: 314.7, dec: 44.3)
        let panels = Mosaic.panels(MosaicSpec(rows: 1, columns: 3, angle: 90), rig: .fra400, center: center)
        let order = Mosaic.shootingOrder(panels, center: center)
        // Long side east-west: column 0 sits west (lowest RA) and is shot first.
        #expect(order.map(\.column) == [0, 1, 2])
        #expect(order[0].center.ra < order[2].center.ra)
    }

    @Test func suggestSmallestGrid() throws {
        // North America Nebula region as one 8° × 5° ellipse along east-west: one 2 × 2 is enough on the FRA400.
        let big = Target(id: "X", kind: .emission, raDeg: 314.7, decDeg: 44.3, majArcmin: 480, minArcmin: 300, paDeg: 90)
        var acrossRig = Rig.fra400
        acrossRig.rotationDeg = 0   // ASIAIR 0: long side east-west
        let s = try #require(Mosaic.suggest(for: big, rig: acrossRig))
        #expect(s.panels == 4)
        #expect(Mosaic.covers(s, rig: acrossRig, target: big))
        // A target that fits one frame needs no mosaic; a huge one needs more than nine panels.
        let small = Target(id: "Y", kind: .emission, raDeg: 0, decDeg: 0, majArcmin: 120, minArcmin: 60, paDeg: 0)
        #expect(Mosaic.suggest(for: small, rig: .fra400)?.panels == 1)
        let huge = Target(id: "Z", kind: .emission, raDeg: 0, decDeg: 0, majArcmin: 1500, minArcmin: 1500)
        #expect(Mosaic.suggest(for: huge, rig: .fra400) == nil)
        // A long thin target along north-south: with a camera that can rotate, the long side turns to match.
        let thin = Target(id: "W", kind: .snr, raDeg: 0, decDeg: 0, majArcmin: 500, minArcmin: 60, paDeg: 0)
        let t = try #require(Mosaic.suggest(for: thin, rig: .fra400, canRotate: true))
        #expect(t.rows == 1 && t.columns == 2 && abs(t.angle) < 1e-9)
        // Fixed camera at ASIAIR 90° (Jake's rigs, long side north-south): two panels along the long side.
        let fixed = try #require(Mosaic.suggest(for: thin, rig: .fra400))
        #expect(fixed.rows == 1 && fixed.columns == 2 && fixed.angle == 0)
        #expect(Mosaic.covers(fixed, rig: .fra400, target: thin))
    }

    /// Audit B2: the drawing and the list number panels the same way (shooting order, western first).
    @Test func panelNumbersFollowShootingOrder() {
        let center = Equatorial(ra: 314.7, dec: 44.3)
        let panels = Mosaic.panels(MosaicSpec(rows: 2, columns: 2, angle: 90), rig: .fra400, center: center)
        let numbers = Mosaic.shootingNumbers(panels, center: center)
        let order = Mosaic.shootingOrder(panels, center: center)
        #expect(order.enumerated().allSatisfy { numbers[$1.index] == $0 + 1 })
        // Grid order is row by row; shooting order is column by column: panels 2 and 3 differ.
        #expect(numbers[1] != 2 && numbers[2] != 3)
    }

    /// Audit B3: without a position angle, the outline lies along the grid, as the coverage test assumes.
    @Test func unknownAngleFollowsTheGrid() {
        let t = Target(id: "U", kind: .emission, raDeg: 0, decDeg: 0, majArcmin: 300, minArcmin: 60)
        let outline = Mosaic.ellipseOutline(t, gridAngle: 90, points: 4)
        // First point is the end of the major axis: due east (ξ > 0, η = 0) for a grid at 90°.
        #expect(abs(outline[0].xi - 2.5) < 1e-9 && abs(outline[0].eta) < 1e-9)
        let spec = MosaicSpec(rows: 1, columns: 2, angle: 90)
        #expect(Mosaic.covers(spec, rig: .fra400, target: t))
    }
}

@Suite struct MosaicScoringTests {
    /// Spec, Phase 5: mosaic-tagged targets are scored on the mosaic's fill instead of F = 0.35, and the
    /// estimate is per panel × panels.
    @Test func mosaicsOnScoreTheMosaic() throws {
        let t = Target(id: "Big", kind: .emission, raDeg: 314.7, decDeg: 44.3, majArcmin: 400, minArcmin: 250, paDeg: 90,
                       haR: 300, oiiiRatio: 0.15, siiRatio: 0.1)
        let off = Scorer.score(t, track: ScorerFactorTests.track(), rig: .fra400, flag: nil, moonIllumination: 0)
        let on = Scorer.score(t, track: ScorerFactorTests.track(), rig: .fra400, flag: nil, moonIllumination: 0,
                              options: EstimateOptions(mosaicRigIDs: ["FRA400"]))
        #expect(off.mosaic && abs(off.f - 0.35) < 1e-9 && off.mosaicSpec == nil)
        let spec = try #require(on.mosaicSpec)
        #expect(on.mosaic && on.f > 0.35)
        let ratio = try #require(on.cleanByFilter[.d1]) / (try #require(off.cleanByFilter[.d1]))
        #expect(abs(ratio - Double(spec.panels)) < 1e-9)
        // Mosaics on for the other rig only: no change.
        let other = Scorer.score(t, track: ScorerFactorTests.track(), rig: .fra400, flag: nil, moonIllumination: 0,
                                 options: EstimateOptions(mosaicRigIDs: ["RC6"]))
        #expect(other.mosaicSpec == nil)
    }
}

@Suite struct MosaicPlanTests {
    @Test func panelsShareTheBlockWesternFirst() {
        let center = Equatorial(ra: 314.7, dec: 44.3)
        let panels = Mosaic.panels(MosaicSpec(rows: 2, columns: 2, angle: 90), rig: .fra400, center: center)
        let start = Date(timeIntervalSince1970: 1_797_900_000)
        let s = Mosaic.schedule(start: start, end: start.addingTimeInterval(4 * 3600), panels: panels, center: center)
        #expect(s.count == 4)
        #expect(s.map { $0.end.timeIntervalSince($0.start) }.allSatisfy { abs($0 - 3600) < 1e-6 })
        #expect(s[0].panel.column == 0 && s[1].panel.column == 0)        // the western column first
        #expect(s[0].end == s[1].start)
    }

    @Test func panelHoursRollUp() throws {
        let night = Date(timeIntervalSince1970: 1_797_440_400)
        var e = PlanEntry(targetID: "NGC7000", targetName: "NGC 7000", filter: .d1,
                          mosaic: MosaicSpec(rows: 2, columns: 2))
        e.setHours(1, on: night, panel: 0)
        e.setHours(1.5, on: night, panel: 1)
        e.setHours(0.75, on: night, panel: 0)                            // replaces panel 0 only
        #expect(e.hours(on: night) == 2.25 && e.hours(on: night, panel: 0) == 0.75)
        #expect(e.loggedHours(panel: 1) == 1.5 && e.loggedHours == 2.25)
        #expect(e.displayName == "NGC 7000, 2 × 2 mosaic")
        // Older saved entries (no mosaic, no panel) still decode.
        let old = #"{"id":"6F9619FF-8B86-D011-B42D-00C04FC964FF","targetID":"M1","targetName":"M1","filter":"D1","goal":"clean","logs":[{"night":0,"hours":2}]}"#
        let decoded = try JSONDecoder().decode(PlanEntry.self, from: Data(old.utf8))
        #expect(decoded.mosaic == nil && decoded.loggedHours == 2)
    }
}
