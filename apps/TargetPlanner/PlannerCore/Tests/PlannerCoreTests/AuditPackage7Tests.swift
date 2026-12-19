import Foundation
import Testing
@testable import PlannerCore

/// Audit package 7 (planner and mosaics): F13 weighted plans and mosaic panels per night, F14 rig settings,
/// B17 true frames at high declination.
@Suite struct AuditPackage7Tests {
    // MARK: F14 rig settings

    @Test func rigFieldsAreOptionalInSavedSettings() throws {
        // Settings from package 5 (no camera angle, no rotator switch) read strictly with the defaults.
        let old = try SafeStore.decoder(lenient: false).decode(PlannerSettings.self, from: Fixture.data("saved/settings-pkg5.json"))
        #expect(old.rigs.allSatisfy { $0.rotationDeg == 90 && $0.cameraAngle == 0 && !$0.canRotate })
        #expect(old.setupMinutes == 10 && old.flipMinutes == 10 && old.minimumPanelHours == 2)
        // Settings with the package 7 fields, including an added rig.
        let new = try SafeStore.decoder(lenient: false).decode(PlannerSettings.self, from: Fixture.data("saved/settings-pkg7.json"))
        #expect(new.rigs.count == 3)
        let copy = try #require(new.rigs.first { $0.id == "FRA400 400mm" })
        #expect(copy.focalLengthMM == 400 && copy.rotationDeg == 60 && copy.cameraAngle == 150 && copy.canRotate && copy.subSeconds == 300)
        #expect(!copy.isBuiltIn && new.rigs[0].isBuiltIn)
        #expect(new.setupMinutes == 15 && new.flipMinutes == 5 && new.minimumPanelHours == 1.5)
        let config = new.plannerConfig
        #expect(config.switchSteps == 3 && config.flipSteps == 1 && config.meridianFlip)
        // Round trip keeps every field.
        let again = try JSONDecoder().decode(PlannerSettings.self, from: JSONEncoder().encode(new))
        #expect(again == new)
    }

    @Test func rigCopyAndAngle() throws {
        // ASIAIR rotation to the long side's position angle (Jake's NGC 1499 solve, 2026-12-19: rotation 90.3°
        // with the long side north to south).
        var fra = Rig.fra400
        #expect(fra.rotationDeg == 90 && fra.cameraAngle == 0)
        fra.rotationDeg = 0
        #expect(fra.cameraAngle == 90)
        fra.rotationDeg = 270
        #expect(fra.cameraAngle == 0)
        fra.rotationDeg = -30
        #expect(abs(fra.cameraAngle - 60) < 1e-9)
        fra.rotationDeg = 90.3
        #expect(abs(fra.cameraAngle - 0.3) < 1e-9)
        for r in stride(from: 0.0, to: 180, by: 15) {
            #expect(abs(Rig.rotation(forLongSide: Rig.longSide(forRotation: r)) - r) < 1e-9)
        }
        // Build 177.1 stored "cameraAngleDeg" in the old meaning; it is ignored and the rig starts at rotation 90.
        var json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(Rig.fra400)) as! [String: Any]
        json.removeValue(forKey: "rotationDeg")
        json["cameraAngleDeg"] = 0
        let older = try JSONDecoder().decode(Rig.self, from: JSONSerialization.data(withJSONObject: json))
        #expect(older.rotationDeg == 90 && older.cameraAngle == 0)
        let first = Rig.fra400.copy(named: "FRA400 400mm", existing: Rig.defaults)
        #expect(first.id == "FRA400 400mm" && first.name == "FRA400 400mm" && first.focalLengthMM == 280)
        let second = Rig.fra400.copy(named: "FRA400 400mm", existing: Rig.defaults + [first])
        #expect(second.id == "FRA400 400mm 2")
        #expect(Rig.fra400.copy(named: "  ", existing: Rig.defaults).id == "FRA400 + 0.72× copy")
    }

    @Test func rotatorSwitchTurnsSuggestions() throws {
        // A long thin target along east-west: the fixed camera (long side north-south at ASIAIR 90) stacks
        // four panels; with the switch on, two turned ones.
        let thin = Target(id: "W", kind: .snr, raDeg: 0, decDeg: 0, majArcmin: 500, minArcmin: 60, paDeg: 90)
        var rig = Rig.fra400
        let fixed = try #require(Mosaic.suggest(for: thin, rig: rig))
        #expect(fixed.panels == 4 && fixed.angle == 0)
        rig.canRotate = true
        let turned = try #require(Mosaic.suggest(for: thin, rig: rig))
        #expect(turned.panels == 2 && abs(turned.angle - 90) < 1e-9)
        // A fixed camera at another rotation lays the grid at that angle.
        var tilted = Rig.fra400
        tilted.rotationDeg = 0
        #expect(try #require(Mosaic.suggest(for: thin, rig: tilted)).angle == 90)
        // A saved grid at another angle is shot at the camera's.
        #expect(MosaicSpec(rows: 2, columns: 1, angle: 90).shot(by: .fra400).angle == 0)
        #expect(MosaicSpec(rows: 2, columns: 1, angle: 90).shot(by: rig).angle == 90)
    }

    // MARK: B17 true frames

    @Test func framesTurnWithDeclination() {
        // Two FRA400 panels side by side: about 7° apart at declination 60°, 15° at 75° (the audit's figures),
        // none on the equator.
        func turn(_ dec: Double) -> Double {
            Mosaic.overlapCheck(MosaicSpec(rows: 1, columns: 2), rig: .fra400, center: Equatorial(ra: 300, dec: dec)).maxTurn
        }
        #expect(abs(turn(60) - 7.1) < 0.4, "\(turn(60))")
        #expect(abs(turn(75) - 15.3) < 0.6, "\(turn(75))")
        #expect(abs(turn(0)) < 0.05)
        // Below the pole the frames turn the other way round the grid: still the same size of turn.
        #expect(abs(turn(-60) - 7.1) < 0.4)
    }

    @Test func trueFramesKeepTheirSize() {
        let center = Equatorial(ra: 300, dec: 70)
        let spec = MosaicSpec(rows: 2, columns: 2)
        for p in Mosaic.panels(spec, rig: .fra400, center: center) {
            let c = Mosaic.frameCorners(p, spec: spec, rig: .fra400, center: center)
            // Opposite corners: the frame diagonal, about √(4.81² + 3.21²) = 5.78° (a little more off-centre on
            // the tangent plane).
            let d = ((c[0].xi - c[2].xi) * (c[0].xi - c[2].xi) + (c[0].eta - c[2].eta) * (c[0].eta - c[2].eta)).squareRoot()
            let diag = (pow(Rig.fra400.fovLongDeg, 2) + pow(Rig.fra400.fovShortDeg, 2)).squareRoot()
            #expect(d > diag - 0.01 && d < diag * 1.03, "\(d) vs \(diag)")
        }
        // On the equator the true frames are the grid's square panels.
        let eq = Equatorial(ra: 100, dec: 0)
        let one = Mosaic.panels(spec, rig: .fra400, center: eq)[0]
        let a = Mosaic.frameCorners(one, spec: spec, rig: .fra400, center: eq), b = Mosaic.corners(one, spec: spec, rig: .fra400)
        for (x, y) in zip(a, b) { #expect(abs(x.xi - y.xi) < 0.02 && abs(x.eta - y.eta) < 0.02) }
    }

    @Test func overlapWarningAndFix() throws {
        // Three panels east-west at declination 75°: the turn eats more than half the 15% overlap.
        let spec = MosaicSpec(rows: 1, columns: 3)
        let high = Equatorial(ra: 300, dec: 75)
        let check = Mosaic.overlapCheck(spec, rig: .fra400, center: high)
        #expect(check.isShort, "worst \(check.worst)")
        let needed = try #require(Mosaic.overlapNeeded(spec, rig: .fra400, center: high))
        #expect(needed > 0.15 && needed <= 0.5)
        var raised = spec
        raised.overlap = needed
        #expect(!Mosaic.overlapCheck(raised, rig: .fra400, center: high).isShort)
        // Low declination: fine as set, nothing to raise.
        let low = Equatorial(ra: 300, dec: 20)
        #expect(!Mosaic.overlapCheck(spec, rig: .fra400, center: low).isShort)
        #expect(Mosaic.overlapNeeded(spec, rig: .fra400, center: low) == nil)
        // Panels stacked north-south (same right ascension) barely turn.
        #expect(Mosaic.overlapCheck(MosaicSpec(rows: 3, columns: 1), rig: .fra400, center: high).maxTurn < 0.5)
    }

    // MARK: F13 mosaic panels per night

    @Test func threeByTwoNamesTwoPanelsTonight() {
        let center = Equatorial(ra: 314.7, dec: 44.3)
        let panels = Mosaic.panels(MosaicSpec(rows: 2, columns: 3), rig: .fra400, center: center)
        let order = Mosaic.shootingOrder(panels, center: center).map(\.index)
        // The audit's check: a 3 × 2 mosaic in a six-hour block shoots two panels, not six.
        let fresh = Mosaic.panelsTonight(panels, center: center, hours: [:], blockHours: 6, minimumHours: 2)
        #expect(fresh.map(\.index) == Array(order.prefix(2)))
        // The least-covered panels go first, whatever their place; returned in shooting order.
        var hours: [Int: Double] = [:]
        for i in panels.indices { hours[i] = 5 }
        hours[order[4]] = 1
        hours[order[2]] = 0.5
        let picked = Mosaic.panelsTonight(panels, center: center, hours: hours, blockHours: 6, minimumHours: 2)
        #expect(picked.map(\.index) == [order[2], order[4]])
        // A short block holds one panel; a block under the minimum still shoots one.
        #expect(Mosaic.panelsTonight(panels, center: center, hours: hours, blockHours: 3, minimumHours: 2).map(\.index) == [order[2]])
        #expect(Mosaic.panelsTonight(panels, center: center, hours: hours, blockHours: 1, minimumHours: 2).count == 1)
        // The schedule splits the block between tonight's panels only.
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let s = Mosaic.schedule(start: start, end: start.addingTimeInterval(6 * 3600), panels: picked, center: center)
        #expect(s.count == 2 && abs(s[0].end.timeIntervalSince(s[0].start) - 3 * 3600) < 1)
    }

    @Test func panelHoursByFilter() {
        var e = PlanEntry(targetID: "NGC7000", targetName: "North America", filter: .d1,
                          mosaic: MosaicSpec(rows: 1, columns: 2))
        let night = Date(timeIntervalSince1970: 1_800_000_000)
        e.logs = [HourLog(night: night, hours: 2, panel: 0, filter: .d1), HourLog(night: night, hours: 1, panel: 1, filter: .d2),
                  HourLog(night: night.addingTimeInterval(86_400), hours: 1.5, panel: 0)]
        #expect(e.panelHours(filter: .d1) == [0: 3.5])
        #expect(e.panelHours(filter: .d2) == [1: 1])
        #expect(e.panelHours(filter: nil) == [0: 3.5, 1: 1])
    }

    // MARK: F13 weighted plans

    @Test func builtPlansPreferHigherRank() throws {
        // Two targets up all night with the same sky: unweighted they tie; the higher-ranked one wins once weighted.
        let a = PlannerTests.track("A", 0, 120), b = PlannerTests.track("B", 0, 120)
        let wA = PlanWeight.rank(quality: 0.5, best: 0.9), wB = PlanWeight.rank(quality: 0.9, best: 0.9)
        #expect(wB == 1 && abs(wA - 0.5 / 0.9) < 1e-9)
        let plans = Planner.build(tracks: [a.weighted(wA), b.weighted(wB)], config: PlannerTests.config)
        let best = try #require(plans.first)
        #expect(best.order == [1], "\(best.order)")
        // Rank weight has a floor, so the bottom of the list can still fill a gap in the night.
        #expect(PlanWeight.rank(quality: 0.01, best: 1) == PlanWeight.minimumRankWeight)
        #expect(PlanWeight.rank(quality: 0.3, best: 0) == 1)
    }

    @Test func builtPlansPreferMoreHoursLeft() throws {
        // A sets at step 70, B rises at step 50: the overlap goes to whichever has more hours still wanted.
        let tracks = [PlannerTests.track("A", 0, 70), PlannerTests.track("B", 50, 120)]
        func handOff(_ shareA: Double, _ shareB: Double) throws -> Int {
            let w = [tracks[0].weighted(PlanWeight.hoursLeft(share: shareA)), tracks[1].weighted(PlanWeight.hoursLeft(share: shareB))]
            return try #require(Planner.time(order: [0, 1], tracks: w, minimumBlock: 12, config: PlannerTests.config)).blocks[0].end
        }
        #expect(try handOff(1, 0.1) == 70)        // A keeps everything until it sets
        #expect(try handOff(0.1, 1) <= 52)        // B takes over as soon as it rises (plus setup)
        #expect(PlanWeight.hoursLeft(share: 0) == 0.5 && PlanWeight.hoursLeft(share: 1) == 1)
    }

    @Test func keptPlansGiveTimeToEntriesWithMoreLeft() throws {
        let night = Date(timeIntervalSince1970: 1_800_000_000)
        var a = PlanEntry(targetID: "A", targetName: "A", filter: .d1)
        a.setGoal(10, for: .d1)
        var b = PlanEntry(targetID: "B", targetName: "B", filter: .d1)
        b.setGoal(10, for: .d1)
        b.logs = [HourLog(night: night, hours: 9, filter: .d1)]
        #expect(a.shareLeft == 1 && abs(b.shareLeft - 0.1) < 1e-9)
        #expect(PlanEntry(targetID: "C", targetName: "C", filter: .d1).shareLeft == 1)
        let tracks = [PlannerTests.track("A", 0, 70), PlannerTests.track("B", 50, 120)]
        let steps = (0..<120).map { night.addingTimeInterval(Double($0) * 300) }
        let plan = Plan(name: "P", rigID: "FRA400", entries: [a, b], firstNight: night, keepUntilGoals: true)
        let t = plan.timings(tracks: tracks, steps: steps, config: PlannerTests.config)
        let endA = try #require(t[0].end)
        #expect(endA == steps[69].addingTimeInterval(300), "A ends \(endA.timeIntervalSince(night) / 300) steps in")
    }

    @Test func setupAndFlipMinutes() {
        let c = PlannerConfig(meridianFlip: true, setupMinutes: 20, flipMinutes: 15)
        #expect(c.switchSteps == 4 && c.flipSteps == 3)
        #expect(PlannerConfig(meridianFlip: true, setupMinutes: 10, flipMinutes: 10) == PlannerConfig(meridianFlip: true))
    }
}

/// Jake, 2026-12-19: the ASIAIR imports plans as pasted text in its Share format.
@Suite struct ASIAIRPlanTests {
    @Test func matchesTheASIAIRShareFormat() {
        // Rows from Jake's own ASIAIR export.
        let m42 = ASIAIRPlan.Row(name: "M 42", position: Equatorial(ra: (5 + 35.0 / 60 + 26.0 / 3600) * 15,
                                                                    dec: -(5 + 19.0 / 60 + 26.0 / 3600)))
        let ic360 = ASIAIRPlan.Row(name: "IC 360", position: Equatorial(ra: (4 + 13.0 / 60 + 2.0 / 3600) * 15,
                                                                       dec: 25 + 36.0 / 60 + 11.0 / 3600))
        #expect(ASIAIRPlan.text([ic360, m42]) == """
            Name,RA,DEC,Angle
            IC 360|IC 360,04h 13m 02s,+25° 36′ 11″
            M 42|M 42,05h 35m 26s,-05° 19′ 26″

            """)
        // Seconds that round up carry; names can't break the fields.
        #expect(ASIAIRPlan.ra(359.99999) == "00h 00m 00s")
        #expect(ASIAIRPlan.dec(-0.00001) == "+00° 00′ 00″")
        #expect(ASIAIRPlan.line(.init(name: "Sh2-129, Flying Bat|x", position: Equatorial(ra: 0, dec: 0)))
                .hasPrefix("Sh2-129  Flying Bat x|"))
    }

    @Test func mosaicRowsArePanelsInShootingOrder() {
        let t = Target(id: "NGC7000", kind: .emission, raDeg: 314.7, decDeg: 44.3, majArcmin: 480, minArcmin: 300, paDeg: 90)
        let spec = MosaicSpec(rows: 2, columns: 2)
        let rows = ASIAIRPlan.rows(name: "North America", target: t, mosaic: spec, rig: .fra400)
        let center = Equatorial(ra: t.raDeg, dec: t.decDeg)
        let order = Mosaic.shootingOrder(Mosaic.panels(spec, rig: .fra400, center: center), center: center)
        #expect(rows.map(\.name) == ["North America panel 1", "North America panel 2", "North America panel 3", "North America panel 4"])
        #expect(rows.map(\.position) == order.map(\.center))
        #expect(ASIAIRPlan.rows(name: "N", target: t, mosaic: nil, rig: .fra400) == [.init(name: "N", position: center)])
    }
}
