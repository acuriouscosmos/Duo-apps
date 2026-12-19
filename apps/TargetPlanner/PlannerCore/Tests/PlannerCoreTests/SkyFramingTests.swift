import Foundation
import Testing
@testable import PlannerCore

/// Sky map Phase F: true frame footprints, the framing on the map, the moved mosaic centre.
@Suite struct SkyFramingTests {
    private func separation(_ a: Equatorial, _ b: Equatorial) -> Double {
        let u = SkyFrames.vector(a), v = SkyFrames.vector(b)
        return atan2(u.cross(v).length, u.dot(v)) * AstroMath.r2d
    }

    @Test func singleFrameAtASIAIRNinety() {
        // Jake's FRA400 at ASIAIR rotation 90: long side (4.8°) north to south.
        let rig = Rig.fra400
        let c = Footprint.corners(centre: Equatorial(ra: 60, dec: 0), angle: rig.cameraAngle, rig: rig)
        #expect(c.count == 4)
        let decSpan = (c.map(\.dec).max() ?? 0) - (c.map(\.dec).min() ?? 0)
        let raSpan = (c.map(\.ra).max() ?? 0) - (c.map(\.ra).min() ?? 0)
        #expect(abs(decSpan - rig.fovLongDeg) < 0.02)
        #expect(abs(raSpan - rig.fovShortDeg) < 0.02)
        // Neighbouring corners are a side apart on the sky.
        #expect(abs(separation(c[0], c[1]) - rig.fovLongDeg) < 0.01)
        #expect(abs(separation(c[1], c[2]) - rig.fovShortDeg) < 0.01)
    }

    @Test func ringIsClosedAndOnTheEdges() {
        let rig = Rig.rc6
        let centre = Equatorial(ra: 10.68, dec: 41.27)
        let ring = Footprint.ring(centre: centre, angle: 30, rig: rig)
        #expect(ring.count == 4 * Footprint.samplesPerEdge + 1)
        #expect(ring.first == ring.last)
        let half = (rig.fovLongDeg * rig.fovLongDeg + rig.fovShortDeg * rig.fovShortDeg).squareRoot() / 2
        for v in ring {
            let d = separation(SkyFrames.equatorial(v), centre)
            // Gnomonic: an edge sits a little inside its tangent-plane distance on the sky.
            #expect(d <= half + 1e-6 && d >= rig.fovShortDeg / 2 * 0.999)
        }
    }

    @Test func mosaicFramesMatchTheEditorsDrawing() {
        // Mosaic.frameCorners (the editor and the overlap check) is these corners on the mosaic's tangent plane.
        let rig = Rig.fra400
        let centre = Equatorial(ra: 0.8, dec: 67.0)
        let spec = MosaicSpec(rows: 3, columns: 1, angle: rig.cameraAngle)
        let frames = Footprint.frames(spec, rig: rig, centre: centre)
        let panels = Mosaic.panels(spec, rig: rig, center: centre)
        #expect(frames.map(\.panel) == panels)
        #expect(Set(frames.map(\.number)) == [1, 2, 3])
        for f in frames {
            let drawn = Mosaic.frameCorners(f.panel, spec: spec, rig: rig, center: centre)
            for (a, b) in zip(f.corners, drawn) {
                let p = TangentPlane.project(a, center: centre)!
                #expect(abs(p.xi - b.xi) < 1e-9 && abs(p.eta - b.eta) < 1e-9)
            }
        }
    }

    @Test func eastWestMosaicFansNearThePole() {
        // NGC 7822 (declination +67°): three FRA400 frames side by side east to west (rows along the short side at
        // rotation 90) turn against each other by about 6° per panel; north to south (columns) they barely turn.
        let rig = Rig.fra400
        let centre = Equatorial(ra: 0.8, dec: 67.0)
        let eastWest = MosaicSpec(rows: 3, columns: 1, angle: rig.cameraAngle)
        let northSouth = MosaicSpec(rows: 1, columns: 3, angle: rig.cameraAngle)
        let fan = Mosaic.overlapCheck(eastWest, rig: rig, center: centre).maxTurn
        let straight = Mosaic.overlapCheck(northSouth, rig: rig, center: centre).maxTurn
        #expect(fan > 10 && fan < 16)
        #expect(straight < 0.5)
    }

    @Test func framingOverlayOnAnEquatorialMap() throws {
        // North America Nebula, FRA400, north up: the frame stands taller than wide on screen at rotation 90.
        let rig = Rig.fra400
        let size = SIMD2(466.0, 678.0)
        let target = Equatorial(ra: 314.75, dec: 44.3)
        let spec = MosaicSpec(rows: 1, columns: 1, angle: rig.cameraAngle)
        let dpp = Footprint.fit(spec, rig: rig, size: size)
        let view = SkyCamera(ra: target.ra, dec: target.dec, degreesPerPoint: dpp).view(size: size)
        let anchor = size / 2
        let centre = MapFraming.centre(view: view, anchor: anchor)
        #expect(separation(centre, target) < 1e-6)
        let overlay = FramingOverlay.build(Footprint.frames(spec, rig: rig, centre: centre), view: view, anchor: anchor)
        let poly = try #require(overlay.panels.first?.polygon)
        let w = (poly.map(\.x).max() ?? 0) - (poly.map(\.x).min() ?? 0)
        let h = (poly.map(\.y).max() ?? 0) - (poly.map(\.y).min() ?? 0)
        #expect(h > w * 1.4)
        // The frame fits the narrow side at the fit's 60% (diagonal).
        #expect((w * w + h * h).squareRoot() < 0.62 * size.x)
        #expect(overlay.panel(at: anchor) == 0)
        #expect(overlay.panel(at: SIMD2(5, 5)) == nil)
    }

    @Test func tapPicksTheNearestPanel() {
        let rig = Rig.fra400
        let size = SIMD2(669.0, 951.0)
        let centre = Equatorial(ra: 0.8, dec: 67.0)
        let spec = MosaicSpec(rows: 3, columns: 2, angle: rig.cameraAngle)
        let view = SkyCamera(ra: centre.ra, dec: centre.dec, degreesPerPoint: Footprint.fit(spec, rig: rig, size: size)).view(size: size)
        let overlay = FramingOverlay.build(Footprint.frames(spec, rig: rig, centre: centre), view: view, anchor: size / 2)
        #expect(overlay.panels.count == 6)
        for p in overlay.panels { #expect(overlay.panel(at: p.centre) == p.index) }
    }

    @Test func movedCentreIsKeptOnlyWhenMoved() throws {
        let target = Equatorial(ra: 314.75, dec: 44.3)
        var f = MapFraming(targetID: "NGC7000", targetPosition: target, spec: MosaicSpec(rows: 1, columns: 2, angle: 0))
        #expect(f.savedCentre(target) == nil)
        #expect(f.planSpec(centre: Equatorial(ra: 314.75, dec: 44.3005)).centre == nil)
        let moved = Equatorial(ra: 313.2, dec: 44.0)
        let d = try #require(f.offsetArcmin(moved))
        #expect(d > 60 && d < 80)
        #expect(f.planSpec(centre: moved).centre == moved)
        f.targetPosition = nil
        f.targetID = nil
        #expect(f.offsetArcmin(moved) == nil && f.savedCentre(moved) == nil)
    }

    @Test func savedPlansWithAndWithoutAMovedCentre() throws {
        // Package 5 plans (no centre) still load strictly; the Phase F fixture keeps the moved centre.
        let old = try SafeStore.decoder(lenient: false).decode(UserLog.self, from: Fixture.data("saved/userlog-pkg5.json"))
        let oldSpec = try #require(old.plans.flatMap(\.entries).first { $0.targetID == "NGC7000" }?.mosaic)
        #expect(oldSpec.centre == nil)
        let new = try SafeStore.decoder(lenient: false).decode(UserLog.self, from: Fixture.data("saved/userlog-skymap-f.json"))
        let spec = try #require(new.plans.flatMap(\.entries).first { $0.targetID == "NGC7000" }?.mosaic)
        #expect(spec.centre == Equatorial(ra: 313.2, dec: 44.0))
        #expect(spec.rows == oldSpec.rows && spec.columns == oldSpec.columns)
        let again = try JSONDecoder().decode(UserLog.self, from: JSONEncoder().encode(new))
        #expect(again == new)

        // The panels and the ASIAIR rows are laid out about the moved centre.
        let nan = Target(id: "NGC7000", kind: .emission, raDeg: 314.75, decDeg: 44.3, majArcmin: 120, confidence: "catalog")
        #expect(spec.centre(for: nan) == Equatorial(ra: 313.2, dec: 44.0))
        #expect(oldSpec.centre(for: nan) == Equatorial(ra: 314.75, dec: 44.3))
        let rows = ASIAIRPlan.rows(name: "NGC 7000", target: nan, mosaic: spec, rig: .fra400)
        let mid = Mosaic.panels(spec, rig: .fra400, center: spec.centre(for: nan))
        #expect(rows.count == 2)
        #expect(Set(rows.map { "\($0.position.ra),\($0.position.dec)" }) == Set(mid.map { "\($0.center.ra),\($0.center.dec)" }))
        // A grid turned to the camera keeps its centre.
        var turned = spec
        turned.angle = 45
        #expect(turned.shot(by: .fra400).centre == spec.centre)
    }

    @Test func placingPutsTheFramingUnderTheAnchor() {
        // The outer display's card covers the lower part: the framing sits a third of the way down, in both views.
        let size = SIMD2(466.0, 678.0)
        let anchor = SIMD2(size.x / 2, size.y * 0.3)
        let target = Equatorial(ra: 314.75, dec: 44.3)
        let viewpoint = SkyViewpoint(observer: Site.home.observer, date: Date(timeIntervalSince1970: 1_797_000_000))
        for start in [SkyCamera(ra: 10, dec: 20, degreesPerPoint: 0.02), SkyCamera(azimuth: 300, altitude: 50, degreesPerPoint: 0.02)] {
            let c = start.placing(target, at: anchor, size: size, viewpoint: viewpoint)
            #expect(c.mode == start.mode && abs(c.degreesPerPoint - 0.02) < 1e-12)
            let centre = MapFraming.centre(view: c.view(size: size, viewpoint: viewpoint), anchor: anchor)
            #expect(separation(centre, target) < 0.002)
        }
    }

    /// Jake on 197.1: M81 inside a frame on NSNS-H143.5 could not be picked. A target that fits in one frame takes
    /// the framing over and the frame stays put; the framing's own target or a region larger than the frame does not.
    @Test func tapInsideFrameRetargets() {
        let rig = Rig.fra400
        let region = Target(id: "NSNS-H143.5", kind: .emission, raDeg: 152, decDeg: 70, majArcmin: 600)
        let m81 = Target(id: "M81", kind: .galaxy, raDeg: 148.888, decDeg: 69.065, majArcmin: 27)
        var f = MapFraming(targetID: region.id, targetPosition: Equatorial(ra: region.raDeg, dec: region.decDeg),
                           spec: MosaicSpec(rows: 1, columns: 1, angle: rig.cameraAngle), selectedPanel: 0)
        #expect(f.retargets(to: m81, rig: rig))
        #expect(!f.retargets(to: region, rig: rig))
        #expect(!f.retargets(to: nil, rig: rig))
        let other = Target(id: "Big", kind: .emission, raDeg: 150, decDeg: 69, majArcmin: rig.fovLongDeg * 60 + 1)
        #expect(!f.retargets(to: other, rig: rig))
        f.retarget(to: m81)
        #expect(f.targetID == "M81")
        #expect(f.selectedPanel == nil)
        #expect(f.targetPosition == Equatorial(ra: 148.888, dec: 69.065))
    }
}
