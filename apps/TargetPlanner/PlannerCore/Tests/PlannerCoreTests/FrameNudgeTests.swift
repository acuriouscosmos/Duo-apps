import Foundation
import Testing
@testable import PlannerCore

/// The target page's one framing and its nudge (Jake, 2026-12-21).
@Suite struct FrameNudgeTests {
    private let rig = Rig.fra400   // at ASIAIR 90 the 4.8° side runs north-south, the 3.2° side east-west
    private let centre = Equatorial(ra: 60, dec: 30)

    private func neb(_ id: String, north: Double = 0, east: Double = 0, size: Double = 25) -> Target {
        let p = TangentPlane.deproject(xi: east, eta: north, center: centre)
        return Target(id: id, kind: .emission, raDeg: p.ra, decDeg: p.dec, majArcmin: size, haR: 50, confidence: "measured")
    }

    @Test func stepIsASmallShareOfTheShortSide() {
        // 3.21° short side: 2% is 3.9′.
        #expect(FrameNudge.step(.fra400) == 4)
        #expect(FrameNudge.step(.rc6) >= 1 && FrameNudge.step(.rc6) < FrameNudge.step(.fra400))
    }

    @Test func nudgeMovesNorthAndEastOnTheSky() {
        let north = FrameNudge.centre(base: centre, eastArcmin: 0, northArcmin: 12)
        #expect(abs(north.dec - 30.2) < 1e-6 && abs(north.ra - 60) < 1e-9)
        let east = FrameNudge.centre(base: centre, eastArcmin: 12, northArcmin: 0)
        // East is increasing right ascension, by the offset over cos(declination).
        #expect(abs((east.ra - 60) - 0.2 / AstroMath.cosd(30)) < 1e-3)
        #expect(abs(east.dec - 30) < 1e-3)
        let back = FrameNudge.offset(of: FrameNudge.centre(base: centre, eastArcmin: -7, northArcmin: 9), from: centre)
        #expect(abs(back.east + 7) < 1e-9 && abs(back.north - 9) < 1e-9)
    }

    @Test func movedTextNamesDistanceAndDirection() {
        var c = FramingChoice()
        #expect(c.movedText == nil && !c.isMoved)
        c.nudge(north: 4)
        c.nudge(north: 4)
        #expect(c.movedText == "8′ north")
        c.nudge(east: 8)
        #expect(c.movedText == "11′ north-east")
        c.nudge(east: -8)
        c.nudge(north: -8)
        #expect(!c.isMoved)
        c.nudge(east: -4)
        #expect(c.movedText == "4′ west")
        c.reset()
        #expect(c == FramingChoice())
    }

    @Test func basesFollowTheGroup() throws {
        let target = neb("A", size: 20)
        #expect(FrameNudge.bases(group: nil) == [.target])
        let alone = FieldGroup.build(for: target, rig: rig, candidates: [target, neb("B", north: 1)])
        #expect(FrameNudge.bases(group: alone) == [.target])
        let g = FieldGroup.build(for: target, rig: rig, candidates: [target, neb("B", north: 1.2), neb("C", north: 2.6)])
        #expect(FrameNudge.bases(group: g) == [.target, .group])
        let rec = try #require(g.recommendedCentre)
        #expect(FrameNudge.centre(FramingChoice(base: .group), target: target, group: g) == rec)
        // A base the group no longer has falls back to the target.
        #expect(FrameNudge.centre(FramingChoice(base: .tradeOff), target: target, group: g) == centre)
        let moved = FrameNudge.centre(FramingChoice(base: .group, northArcmin: 8), target: target, group: g)
        #expect(abs(FrameNudge.offset(of: moved, from: rec).north - 8) < 1e-9)
    }

    @Test func contentsFollowTheFrame() throws {
        let target = neb("A", size: 20)
        let g = FieldGroup.build(for: target, rig: rig, candidates: [target, neb("B", north: 1.2), neb("C", north: 2.6)])
        let on = FrameNudge.contents(target: target, rig: rig, centre: centre, group: g)
        #expect(on.target == .whole && on.isOnTarget)
        #expect(on.whole.map(\.id) == ["B"])
        #expect(on.summary(targetName: "A") == "Holds all of A and 1 neighbour whole: B.")
        let rec = try #require(g.recommendedCentre)
        let group = FrameNudge.contents(target: target, rig: rig, centre: rec, group: g)
        #expect(group.target == .whole && Set(group.whole.map(\.id)) == ["B", "C"] && !group.isOnTarget)
        #expect(abs(group.offsetArcmin - (g.recommendedOffsetArcmin ?? 0)) < 1e-6)
        // 2.3° north: the target's outline crosses the south edge of the 4.8° frame.
        let far = FrameNudge.contents(target: target, rig: rig,
                                      centre: FrameNudge.centre(base: centre, eastArcmin: 0, northArcmin: 138), group: g)
        #expect(far.target == .partly)
        #expect(far.summary(targetName: "A").hasPrefix("Cuts A: part of its outline is outside the frame."))
        let gone = FrameNudge.contents(target: target, rig: rig,
                                       centre: FrameNudge.centre(base: centre, eastArcmin: 150, northArcmin: 0), group: nil)
        #expect(gone.target == .outside && gone.whole.isEmpty)
        #expect(gone.summary(targetName: "A") == "A is outside the frame. No neighbour is whole in it.")
        #expect(FrameNudge.contents(target: target, rig: rig, centre: centre, group: nil).summary(targetName: "A") == "Holds all of A.")
    }

    @Test func savedCentreBecomesAChoice() throws {
        let target = neb("A", size: 20)
        let g = FieldGroup.build(for: target, rig: rig, candidates: [target, neb("B", north: 1.2), neb("C", north: 2.6)])
        #expect(FrameNudge.choice(for: nil, target: target, group: g) == FramingChoice())
        let rec = try #require(g.recommendedCentre)
        #expect(FrameNudge.choice(for: rec, target: target, group: g) == FramingChoice(base: .group))
        let own = FrameNudge.centre(base: centre, eastArcmin: 12, northArcmin: -20)
        let c = FrameNudge.choice(for: own, target: target, group: g)
        #expect(c.base == .target && abs(c.eastArcmin - 12) < 1e-9 && abs(c.northArcmin + 20) < 1e-9)
        #expect(FieldGroup.separationDeg(FrameNudge.centre(c, target: target, group: g), own) < 1e-9)
    }
}
