import Foundation
import Testing
@testable import PlannerCore

/// Audit package 9: measured dust (D5) and "Also in this field" with a recommended centre (F15).
@Suite struct DustTests {
    private func dark(_ id: String = "LDN9999", av: Double?, confidence: String = "default") -> Target {
        Target(id: id, kind: .dark, raDeg: 66, decDeg: 26, majArcmin: 20, sbV: 23.4, brightClass: 3, confidence: confidence,
               dust: av.map { DustMeasure(farInfrared: $0 / 0.062, farInfraredBackground: 10, extinction: $0,
                                          extinctionBackground: 0.5, extinctionP90: $0 * 1.5) })
    }

    @Test func rankingScaleKeepsTheLyndsRange() {
        #expect(DustMeasure.rankingMuV(extinction: 0.1) == 24)
        #expect(DustMeasure.rankingMuV(extinction: 0.8) == 24)
        #expect(abs(DustMeasure.rankingMuV(extinction: 9) - 22.5) < 1e-12)
        #expect(DustMeasure.rankingMuV(extinction: 50) == 22.5)
        // Logarithmic: the geometric middle of 0.8 and 9 is the middle of the range.
        #expect(abs(DustMeasure.rankingMuV(extinction: (0.8 * 9).squareRoot()) - 23.25) < 1e-9)
        var last = 25.0
        for av in stride(from: 0.2, through: 8, by: 0.2) {
            let mu = DustMeasure.rankingMuV(extinction: av)
            #expect(mu <= last)
            last = mu
        }
    }

    @Test func measuredDarkNebulaIsRankedOnItsDust() {
        let measured = dark(av: 4.0), guessed = dark(av: nil)
        #expect(measured.isRankedOnDust && !guessed.isRankedOnDust)
        // Jake, 2026-12-19: measured dust ranks dark nebulae, without the guessed-brightness halving.
        #expect(!measured.isBrightnessEstimate)
        #expect(guessed.isBrightnessEstimate)
        // Half the surroundings' 0.5 magnitudes come off: ranked at 3.75.
        #expect(measured.dust?.rankingExtinction == 3.75)
        #expect(measured.signal.muV == DustMeasure.rankingMuV(extinction: 3.75))
        #expect(guessed.signal.muV == 23.4)
        #expect(measured.brightnessPhrase == "dense dust, visual extinction about 4.0 magnitudes")
        #expect(measured.dust?.summary == "Dense dust: about 4.0 magnitudes of visual extinction, 0.50 around it")
    }

    @Test func reflectionNebulaShowsDustButKeepsItsBrightness() {
        let t = Target(id: "vdB9999", kind: .reflection, raDeg: 10, decDeg: 60, majArcmin: 10, sbV: 21.9,
                       confidence: "default", dust: DustMeasure(farInfrared: 30, extinction: 1.9))
        #expect(!t.isRankedOnDust)
        #expect(t.isBrightnessEstimate)
        #expect(t.signal.muV == 21.9)
    }

    @Test func densityWords() {
        #expect(DustMeasure(farInfrared: 1, extinction: 3).density == .dense)
        #expect(DustMeasure(farInfrared: 1, extinction: 1.2).density == .moderate)
        #expect(DustMeasure(farInfrared: 1, extinction: 1).density == .thin)
        // A cloud on the plane: 80 magnitudes in the outline and around it ranks on half of that.
        let plane = DustMeasure(farInfrared: 900, extinction: 80, extinctionBackground: 80)
        #expect(plane.rankingExtinction == 40 && plane.density == .dense)
        #expect(DustMeasure.magnitudes(0.35) == "0.35 magnitudes")
        #expect(DustMeasure.magnitudes(1.0) == "1.0 magnitude")
        #expect(DustMeasure(farInfrared: 1, extinction: 2.5, extinctionBackground: 1).extinctionAboveSurroundings == 1.5)
    }

    @Test func darkNebulaPercentileIsByDust() {
        let targets = [dark("LDN1", av: 0.6), dark("LDN2", av: 1.5), dark("LDN3", av: 3), dark("LDN4", av: 6), dark("LDN5", av: nil)]
        let index = BrightnessIndex(targets)
        #expect(index.darkCount == 4)
        #expect(index.percentile(of: targets[2]) == 0.5)
        #expect(index.percentile(of: targets[4]) == nil)
    }

    @Test func bundledCatalogHasDust() throws {
        let c = try BundledCatalog.load()
        let darks = c.targets.filter { $0.kind == .dark }
        let measured = darks.filter { $0.dust != nil }
        #expect(Double(measured.count) > 0.9 * Double(darks.count), "\(measured.count) of \(darks.count) dark nebulae measured")
        #expect(measured.allSatisfy { $0.dust!.extinction >= 0 && $0.dust!.farInfrared.isFinite })
        #expect(measured.allSatisfy { !$0.isBrightnessEstimate && $0.isRankedOnDust })
        // Lynds opacity 6 clouds are denser, as measured, than opacity 1 ones.
        func median(_ cls: Int) -> Double {
            let v = measured.filter { $0.brightClass == cls }.map { $0.dust!.rankingExtinction }.sorted()
            return v.isEmpty ? .nan : v[v.count / 2]
        }
        #expect(median(6) > median(1))
        #expect(c.targets.contains { $0.kind == .reflection && $0.dust != nil })
        #expect(!c.targets.contains { $0.kind == .emission && $0.dust != nil })
    }
}

@Suite struct FieldGroupTests {
    private let rig = Rig.fra400   // at ASIAIR 90 the 4.8° side runs north-south
    private let centre = Equatorial(ra: 60, dec: 30)

    private func neb(_ id: String, north: Double = 0, east: Double = 0, size: Double = 25, kind: TargetKind = .emission) -> Target {
        let p = TangentPlane.deproject(xi: east, eta: north, center: centre)
        return Target(id: id, kind: kind, raDeg: p.ra, decDeg: p.dec, majArcmin: size, haR: 50, confidence: "measured")
    }

    @Test func neighbourJustOutsideBringsARecommendedCentre() throws {
        let target = neb("A", size: 20)
        let near = neb("B", north: 1.2)          // whole in the centred frame
        let off = neb("C", north: 2.6)           // past the 2.4° half long side
        let g = FieldGroup.build(for: target, rig: rig, candidates: [target, near, off])
        let b = try #require(g.neighbours.first { $0.id == "B" })
        let c = try #require(g.neighbours.first { $0.id == "C" })
        #expect(b.onTarget == .whole)
        #expect(c.onTarget == .outside)
        let rec = try #require(g.recommendedCentre)
        #expect(c.recommended == .whole && b.recommended == .whole)
        // Moved north, and the target still whole in the frame.
        let bearing = try #require(g.recommendedBearing)
        #expect(bearing < 10 || bearing > 350)
        let off_ = try #require(g.recommendedOffsetArcmin)
        #expect(off_ > 25 && off_ < 130)
        let box = FrameBox(rig: rig, angle: rig.cameraAngle)
        #expect(box.fraction(FieldGroup.samples(target, angle: rig.cameraAngle), centre: rec) == 1)
        #expect(b.directionText == "72′ north")
        #expect(g.wholeRecommended.count == 2 && g.wholeOnTarget.count == 1)
    }

    @Test func shortSideNeighbourEastNeedsAMoveEast() throws {
        let target = neb("A", size: 20)
        let east = neb("E", east: 1.8)            // past the 1.6° half short side
        let g = FieldGroup.build(for: target, rig: rig, candidates: [target, east])
        #expect(g.neighbours.first?.onTarget != .whole)
        let bearing = try #require(g.recommendedBearing)
        #expect(abs(bearing - 90) < 10)
        #expect(g.neighbours.first?.recommended == .whole)
    }

    @Test func noRecommendationWhenTheCentredFrameHoldsThemAll() {
        let target = neb("A", size: 20)
        let g = FieldGroup.build(for: target, rig: rig, candidates: [target, neb("B", north: 1), neb("C", east: -0.8)])
        #expect(g.recommendedCentre == nil)
        #expect(g.neighbours.count == 2 && g.neighbours.allSatisfy { $0.onTarget == .whole && $0.recommended == nil })
    }

    @Test func noRecommendationWhenTheTargetFillsTheFrame() {
        let target = neb("A", size: 280)          // 4.7°, the long side less the margin can't hold it whole
        let g = FieldGroup.build(for: target, rig: rig, candidates: [target, neb("C", north: 2.9)])
        #expect(g.recommendedCentre == nil)
    }

    @Test func insideAndAroundTheTargetNeverMoveTheFrame() throws {
        let target = neb("A", size: 60)
        let knot = neb("K", north: 0.1, size: 8)
        let complex = neb("X", north: 0.2, size: 200)
        let g = FieldGroup.build(for: target, rig: rig, candidates: [target, knot, complex])
        #expect(try #require(g.neighbours.first { $0.id == "K" }).onTarget == .withinTarget)
        #expect(try #require(g.neighbours.first { $0.id == "X" }).onTarget == .around)
        #expect(g.neighbours.allSatisfy { $0.weight == 0 })
        #expect(g.recommendedCentre == nil)
    }

    @Test func candidatesSkipFaintGalaxiesThinDustAndSpecks() {
        let p = centre
        func t(_ kind: TargetKind, size: Double, vmag: Double? = nil, dust: Double? = nil, cls: Int? = nil) -> Target {
            Target(id: "T", kind: kind, raDeg: p.ra, decDeg: p.dec, majArcmin: size, vmag: vmag, brightClass: cls,
                   dust: dust.map { DustMeasure(farInfrared: 10, extinction: $0) })
        }
        #expect(FieldGroup.minimumSize(rig) > 2.5 && FieldGroup.minimumSize(rig) < 3.5)
        #expect(!FieldGroup.isCandidate(t(.emission, size: 2), rig: rig))
        #expect(FieldGroup.isCandidate(t(.galaxy, size: 8, vmag: 10), rig: rig))
        #expect(!FieldGroup.isCandidate(t(.galaxy, size: 8, vmag: 14), rig: rig))
        #expect(!FieldGroup.isCandidate(t(.galaxy, size: 8), rig: rig))
        #expect(!FieldGroup.isCandidate(t(.dark, size: 30, dust: 0.5), rig: rig))
        #expect(FieldGroup.isCandidate(t(.dark, size: 30, dust: 1.5), rig: rig))
        #expect(FieldGroup.isCandidate(t(.dark, size: 30, cls: 5), rig: rig))
        #expect(!FieldGroup.isCandidate(t(.dark, size: 30, cls: 2), rig: rig))
    }

    @Test func compassAndArc() {
        #expect(FieldGroup.compass(0) == "north" && FieldGroup.compass(44) == "north-east")
        #expect(FieldGroup.compass(100) == "east" && FieldGroup.compass(225) == "south-west" && FieldGroup.compass(350) == "north")
        #expect(FieldGroup.arcText(38.4) == "38′" && FieldGroup.arcText(150) == "2.5°")
        let a = Equatorial(ra: 10, dec: 0)
        #expect(abs(FieldGroup.bearing(from: a, to: Equatorial(ra: 11, dec: 0)) - 90) < 1e-6)
        #expect(abs(FieldGroup.bearing(from: a, to: Equatorial(ra: 10, dec: -1)) - 180) < 1e-6)
    }

    @Test func bundledCatalogGroups() throws {
        let c = try BundledCatalog.load()
        // M31 on the FRA400: M32 and M110 in the frame with it.
        let m31 = try #require(c.target(id: "M31") ?? c.targets.first { $0.aliases.contains("M31") })
        let g = FieldGroup.build(for: m31, rig: rig, candidates: c.targets)
        let ids = Set(g.neighbours.filter { $0.onTarget.isInFrame || $0.recommended?.isInFrame == true }
            .flatMap { [$0.target.id] + $0.target.aliases })
        #expect(ids.contains("M32") || ids.contains("NGC221"), "\(ids.sorted())")
        #expect(ids.contains("M110") || ids.contains("NGC205"), "\(ids.sorted())")
        #expect(g.neighbours.count <= FieldGroup.maxNeighbours)
    }

    /// Frame-edge fault (group centre trade-offs framework, 2026-12-20): the Tadpoles on the FRA400 have a centre
    /// about 98′ north holding the Flaming Star and M38 whole, which a grid centre on the edge of the target's room hid.
    @Test func tadpolesHaveAGroupCentre() throws {
        let c = try BundledCatalog.load()
        let ic410 = try #require(c.target(id: "IC410"))
        let g = FieldGroup.build(for: ic410, rig: rig, candidates: c.targets)
        let off = try #require(g.recommendedOffsetArcmin)
        #expect(abs(off - 98) < 12, "\(off)")
        let whole = Set(g.wholeRecommended.map(\.target.id))
        #expect(whole.contains("IC405") && whole.contains("M38"), "\(whole.sorted())")
    }
}

@Suite struct PlanEntryCentreTests {
    @Test func singleFrameKeepsAMovedCentreForTheASIAIR() throws {
        let t = Target(id: "NGC7822", kind: .emission, raDeg: 0.8, decDeg: 67.2, majArcmin: 60)
        let moved = Equatorial(ra: 1.5, dec: 67.6)
        let rows = ASIAIRPlan.rows(name: "NGC 7822", target: t, mosaic: nil, centre: moved, rig: .fra400)
        #expect(rows.count == 1 && rows[0].position == moved)
        #expect(ASIAIRPlan.rows(name: "NGC 7822", target: t, mosaic: nil, rig: .fra400)[0].position
                == Equatorial(ra: 0.8, dec: 67.2))
        var e = PlanEntry(targetID: t.id, targetName: "NGC 7822", filter: .d1)
        #expect(e.centre == nil)
        e.centre = moved
        let data = try JSONEncoder().encode(e)
        let back = try JSONDecoder().decode(PlanEntry.self, from: data)
        #expect(back.centre == moved)
        // Plans saved before the field holds still load.
        let old = #"{"id":"3F2504E0-4F89-11D3-9A0C-0305E82C3301","targetID":"M31","targetName":"M 31","filter":"D1","goal":"clean","logs":[]}"#
        let decoded = try JSONDecoder().decode(PlanEntry.self, from: Data(old.utf8))
        #expect(decoded.centre == nil)
    }
}

/// Group centre trade-offs (framework 2026-12-20; Jake: "Trade-offs shown, complex kept", "Keep 0.45 and say why"):
/// a second, labelled trade-off centre that may give up neighbours the centred frame holds whole, the surrounding
/// complex kept whole by both centres, the true-geometry grid, and the one-line reason when there is no centre.
@Suite struct FieldGroupTradeOffTests {
    private let rig = Rig.fra400   // at ASIAIR 90 the 4.8° side runs north-south
    private let box = FrameBox(rig: .fra400, angle: Rig.fra400.cameraAngle)

    private func neb(_ id: String, north: Double = 0, east: Double = 0, size: Double = 25, kind: TargetKind = .emission,
                     at centre: Equatorial = Equatorial(ra: 60, dec: 30)) -> Target {
        let p = TangentPlane.deproject(xi: east, eta: north, center: centre)
        return Target(id: id, kind: kind, raDeg: p.ra, decDeg: p.dec, majArcmin: size, haR: 50, confidence: "measured")
    }

    private func whole(_ t: Target, at c: Equatorial) -> Bool {
        box.fraction(FieldGroup.samples(t, angle: rig.cameraAngle), centre: c) == 1
    }

    /// Test 1's field: a 25′ nebula whole 2° south, two 40′ nebulae 2.9° and 3.3° north, out of reach unless the
    /// southern one is given up.
    private func blockedField() -> [Target] {
        [neb("A", size: 20), neb("S", north: -2.0), neb("N1", north: 2.9, size: 40), neb("N2", north: 3.3, size: 40)]
    }

    @Test func tradeOffAppearsWhenTheKeepRuleBlocks() throws {
        let field = blockedField()
        let g = FieldGroup.build(for: field[0], rig: rig, candidates: field)
        #expect(g.recommendedCentre == nil)
        let c = try #require(g.tradeOffCentre)
        let off = try #require(g.offsetArcmin(.tradeOff)), bearing = try #require(g.bearing(.tradeOff))
        #expect(off > 1.3 * 60 && off < 2.1 * 60, "\(off)")
        #expect(bearing < 10 || bearing > 350)
        #expect(Set(g.tradeOffAdds.map(\.id)) == ["N1", "N2"])
        #expect(g.tradeOffDrops.map(\.id) == ["S"])
        #expect(g.tradeOffDrops.first?.placement != .whole)
        #expect(try #require(g.tradeOffGain) >= FieldGroup.tradeOffMinimumGain)
        #expect(whole(field[0], at: c))
        // The list shows each framing: S whole centred, not with the trade-off; N1 and N2 the other way round.
        let s = try #require(g.neighbours.first { $0.id == "S" })
        #expect(s.onTarget == .whole && s.tradeOff != .whole && s.recommended == nil)
        #expect(g.wholeTradeOff.count == 2 && g.mostWhole == 2)
        #expect(g.noCentreReason == nil)
    }

    @Test func noTradeOffForAnEvenSwap() {
        let field = [neb("A", size: 20), neb("S", north: -2.0), neb("N", north: 3.0)]
        let g = FieldGroup.build(for: field[0], rig: rig, candidates: field)
        #expect(g.recommendedCentre == nil && g.tradeOffCentre == nil)
        #expect(g.noCentreReason == .addsTooLittle)
        #expect(g.noCentreReason?.text(targetName: "A") == "No group centre: the best move adds too little to be worth leaving A centred.")
    }

    @Test func bothCentresWhenTheTradeOffGainsClearlyMore() throws {
        let field = blockedField() + [neb("E", east: 1.6)]
        let g = FieldGroup.build(for: field[0], rig: rig, candidates: field)
        // East to take E in; the no-loss centre also slides south toward S, the middle of the group.
        let rec = try #require(g.recommendedBearing)
        #expect(rec > 60 && rec < 180, "\(rec)")
        #expect(g.neighbours.first { $0.id == "E" }?.recommended == .whole)
        let trade = try #require(g.bearing(.tradeOff))
        #expect(trade < 30 || trade > 330, "\(trade)")
        #expect(try #require(g.tradeOffGain) - #require(g.recommendedGain) >= FieldGroup.tradeOffMargin)
        // The no-loss centre still keeps S whole.
        #expect(g.neighbours.first { $0.id == "S" }?.recommended == .whole)
    }

    @Test func tradeOffMustBeatTheNoLossCentreByTheMargin() throws {
        // Giving up S for one 40′ nebula nets about 0.19: with E reachable either way the trade-off gains 0.91 but only
        // 0.19 more than the no-loss centre's 0.72.
        let field = [neb("A", size: 20), neb("S", north: -2.0), neb("N", north: 2.9, size: 40), neb("E", east: 1.6)]
        let g = FieldGroup.build(for: field[0], rig: rig, candidates: field)
        #expect(g.recommendedCentre != nil)
        #expect(g.tradeOffCentre == nil)
        // Without the margin it would qualify.
        let a = field[0], samples = FieldGroup.samples(a, angle: rig.cameraAngle)
        let items = field.dropFirst().map { t in
            let s = FieldGroup.samples(t, angle: rig.cameraAngle)
            return FieldGroup.Item(target: t, separation: 0, relation: nil, weight: FieldGroup.weight(t, rig: rig),
                                   prominence: FieldGroup.weight(t, rig: rig), samples: s,
                                   onTarget: box.fraction(s, centre: Equatorial(ra: a.raDeg, dec: a.decDeg)))
        }
        let search = try #require(CentreSearch(frame: box, centre: Equatorial(ra: a.raDeg, dec: a.decDeg), targetSamples: samples, scored: items,
                                               keep: items.filter { $0.onTarget == 1 }, complexes: []))
        let free = try #require(search.best(keepNeighbours: false, keepComplexes: true))
        #expect(free.gain >= FieldGroup.tradeOffMinimumGain && !free.dropped.isEmpty && !free.added.isEmpty)
    }

    @Test func keptComplexIsNeverCut() throws {
        // A 10′ target inside a 120′ complex the centred frame holds whole; a 40′ nebula 3.5° north is reachable only
        // by cutting the complex.
        let field = [neb("A", size: 10), neb("X", size: 120), neb("N", north: 3.5, size: 40)]
        let g = FieldGroup.build(for: field[0], rig: rig, candidates: field)
        #expect(g.keptComplexes.map(\.id) == ["X"])
        #expect(g.recommendedCentre == nil && g.tradeOffCentre == nil)
        #expect(g.noCentreReason == .wouldCut(field[1]))
        #expect(g.noCentreReason?.text(targetName: "A")
                == "No group centre: a better field would cut X, which this frame holds whole.")
        let x = try #require(g.neighbours.first { $0.id == "X" })
        #expect(x.onTarget == .around && x.outlineOnTarget == .whole)
    }

    @Test func complexTheCentredFrameCutsIsNotKept() throws {
        let field = [neb("A", size: 10), neb("X", size: 200), neb("N", north: 3.5, size: 40)]
        let g = FieldGroup.build(for: field[0], rig: rig, candidates: field)
        #expect(g.keptComplexes.isEmpty)
        #expect(g.recommendedCentre != nil)
        let x = try #require(g.neighbours.first { $0.id == "X" })
        #expect(x.onTarget == .around && x.outlineOnTarget == .partly && x.weight == 0)
    }

    @Test func edgeCentreAtHighDeclination() throws {
        // At dec 60 a neighbour 2.62° east fits only with the target near the frame's west edge. Grid centres on the
        // very edge of the room fail on the frame's own plane; before the fix they hid the centre (none offered).
        let centre = Equatorial(ra: 60, dec: 60)
        let target = neb("A", size: 20, at: centre)
        let g = FieldGroup.build(for: target, rig: rig, candidates: [target, neb("E", east: 2.62, at: centre)])
        let c = try #require(g.recommendedCentre)
        #expect(whole(target, at: c))
        #expect(g.neighbours.first?.recommended == .whole)
        let b = try #require(g.recommendedBearing)
        #expect(abs(b - 90) < 20, "\(b)")
    }

    @Test func keptNeighbourBeyondTheTopSixtyIsScoredAndNamed() throws {
        // 58 large nebulae out of reach to the east fill the top 60 with N1 and N2 (all weight 1); S (weight 0.72) is
        // the 61st and only scored because the centred frame holds it whole.
        let fillers = (0..<58).map { neb("F\($0)", north: -2 + Double($0) * 0.07, east: 4.5, size: 50) }
        let field = [neb("A", size: 20), neb("S", north: -2.0), neb("N1", north: 2.9, size: 50), neb("N2", north: 3.3, size: 50)]
            + fillers
        let g = FieldGroup.build(for: field[0], rig: rig, candidates: field)
        #expect(g.recommendedCentre == nil)
        #expect(g.tradeOffCentre != nil)
        #expect(g.tradeOffDrops.map(\.id) == ["S"])
    }

    // MARK: Bundled catalog, FRA400 at ASIAIR 90 (values from the framework's expected-result files)

    private func check(_ id: String, in c: Catalog) throws -> FieldGroup {
        let t = try #require(c.target(id: id), "\(id)")
        return FieldGroup.build(for: t, rig: rig, candidates: c.targets)
    }

    private func near(_ value: Double?, _ expected: Double, _ label: String) {
        #expect(value.map { abs($0 - expected) <= 12 } == true, "\(label): \(String(describing: value)) vs \(expected)")
    }

    @Test func bundledCatalogCheckTargets() throws {
        let c = try BundledCatalog.load()

        let sh2185 = try check("Sh2-185", in: c)
        #expect(sh2185.recommendedCentre == nil && sh2185.tradeOffCentre == nil)
        #expect(sh2185.noCentreReason == .addsTooLittle)

        let ic59 = try check("IC59", in: c)
        near(ic59.recommendedOffsetArcmin, 70, "IC 59")
        #expect(ic59.keptComplexes.map(\.id) == ["Sh2-185"])
        let sh = try #require(c.target(id: "Sh2-185"))
        #expect(whole(sh, at: try #require(ic59.recommendedCentre)))

        for (id, complex) in [("IC63", "Sh2-185"), ("IC1848", "Sh2-199")] {
            let g = try check(id, in: c)
            #expect(g.recommendedCentre == nil && g.tradeOffCentre == nil, "\(id)")
            #expect(g.noCentreReason == .wouldCut(try #require(c.target(id: complex))), "\(id)")
        }

        let pacman = try check("NGC281", in: c)
        near(pacman.recommendedOffsetArcmin, 71, "NGC 281")
        #expect(pacman.wholeRecommended.contains { $0.id == "LBN605" })

        let m42 = try check("M42", in: c)
        near(m42.recommendedOffsetArcmin, 45, "M42 no-loss")
        near(m42.offsetArcmin(.tradeOff), 92, "M42 trade-off")
        #expect(Set(["IC434", "NGC2023", "LBN950"]).isSubset(of: Set(m42.tradeOffAdds.map(\.id))))
        #expect(m42.tradeOffDrops.map(\.id) == ["IC430"])

        let nam = try check("NGC7000", in: c)
        near(nam.recommendedOffsetArcmin, 42, "NGC 7000 no-loss")
        near(nam.offsetArcmin(.tradeOff), 77, "NGC 7000 trade-off")
        #expect(nam.tradeOffAdds.contains { $0.id == "IC5070" })
        #expect(Set(nam.tradeOffDrops.map(\.id)) == ["LBN371", "LBN385", "LBN384", "LDN945", "LDN950"])

        let rosette = try check("NGC2239", in: c)
        near(rosette.recommendedOffsetArcmin, 96, "NGC 2239")
        #expect(whole(try #require(c.target(id: "NGC2237")), at: try #require(rosette.recommendedCentre)))

        let m81 = try check("M81", in: c)
        near(m81.recommendedOffsetArcmin, 77, "M81")
        #expect(m81.tradeOffCentre == nil)
        #expect(Set(m81.wholeRecommended.map(\.id)).isSuperset(of: ["NGC2985", "NGC3027"]))

        for id in ["M66", "NGC7822"] {
            let g = try check(id, in: c)
            #expect(g.recommendedCentre == nil && g.tradeOffCentre == nil, "\(id)")
            #expect(g.noCentreReason == .addsTooLittle, "\(id)")
        }
    }

    /// Every tenth listable nebula on both rigs: at any offered centre the target and every kept complex are whole on
    /// true geometry; a no-loss centre keeps every listed neighbour the centred frame holds whole; a trade-off drops
    /// and adds at least one.
    @Test func bundledCatalogInvariants() throws {
        let c = try BundledCatalog.load()
        let kinds: Set<TargetKind> = [.emission, .reflection, .snr, .clusterNebula]
        for rig in [Rig.fra400, Rig.rc6] {
            let box = FrameBox(rig: rig, angle: rig.cameraAngle)
            let pop = c.targets.filter { kinds.contains($0.kind) && $0.decDeg > -30 && $0.majArcmin >= FieldGroup.minimumSize(rig) }
            var offered = 0
            for (i, t) in pop.enumerated() where i % 10 == 0 {
                let g = FieldGroup.build(for: t, rig: rig, candidates: c.targets)
                let ts = FieldGroup.samples(t, angle: rig.cameraAngle)
                for centre in [g.recommendedCentre, g.tradeOffCentre].compactMap({ $0 }) {
                    offered += 1
                    #expect(box.fraction(ts, centre: centre) == 1, "\(t.id) \(rig.id)")
                    for x in g.keptComplexes {
                        #expect(box.fraction(FieldGroup.samples(x, angle: rig.cameraAngle), centre: centre) == 1, "\(t.id) \(x.id)")
                    }
                }
                if g.recommendedCentre != nil {
                    #expect(g.neighbours.allSatisfy { $0.onTarget != .whole || $0.recommended == .whole }, "\(t.id) \(rig.id)")
                }
                if g.tradeOffCentre != nil {
                    #expect(!g.tradeOffDrops.isEmpty && !g.tradeOffAdds.isEmpty, "\(t.id) \(rig.id)")
                    #expect(!g.tradeOffDrops.contains { d in g.keptComplexes.contains { $0.id == d.id } })
                } else {
                    #expect(g.tradeOffDrops.isEmpty && g.tradeOffAdds.isEmpty)
                }
                if g.recommendedCentre != nil || g.tradeOffCentre != nil { #expect(g.noCentreReason == nil) }
            }
            #expect(offered > 10, "\(rig.id) \(offered)")
        }
    }
}
