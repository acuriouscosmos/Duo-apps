import Foundation
import Testing
@testable import PlannerCore

/// Sky map Phase D: which targets show, outlines, label placement, the tap rule, the bundled star names and
/// constellation lines, Show on map and the Phase D settings file.
@Suite struct MapOverlayTests {
    /// The outer display, equatorial (north up, east left), centred on the North America Nebula at 10° across.
    private func view(ra: Double = 314.75, dec: Double = 44.3, field: Double = 10,
                      size: SIMD2<Double> = SIMD2(466, 678)) -> ViewState {
        SkyCamera(ra: ra, dec: dec, degreesPerPoint: field / size.x).view(size: size)
    }

    private func target(_ id: String, ra: Double, dec: Double, maj: Double, min: Double? = nil, pa: Double? = nil,
                        kind: TargetKind = .emission, name: String? = nil) -> Target {
        Target(id: id, commonName: name, kind: kind, raDeg: ra, decDeg: dec, majArcmin: maj, minArcmin: min, paDeg: pa)
    }

    /// A crowded synthetic field: 400 targets scattered over the view, sizes 1′ to 3°.
    private func crowd(seed: UInt64 = 7) -> [Target] {
        var g = SplitMix(seed)
        return (0..<400).map { i in
            target("T\(i)", ra: 314.75 + g.uniform(-6, 6), dec: 44.3 + g.uniform(-6, 6), maj: g.uniform(1, 180),
                   min: g.uniform(1, 60), pa: i % 3 == 0 ? nil : g.uniform(0, 180),
                   kind: TargetKind.allCases[i % TargetKind.allCases.count])
        }
    }

    @Test func indexSortsBySizeAndCutsAtAThreshold() {
        let ts = [target("a", ra: 0, dec: 0, maj: 10), target("b", ra: 0, dec: 0, maj: 120), target("c", ra: 0, dec: 0, maj: 60)]
        let index = MapTargetIndex(ts)
        #expect(index.entries.map(\.target.id) == ["b", "c", "a"])
        #expect(index.atLeast(1).map(\.target.id) == ["b", "c"])
        #expect(index.atLeast(5).isEmpty)
        #expect(index.atLeast(0).count == 3)
    }

    @Test func allDrawsOnlyTargetsBigEnoughOnScreenOfTheChosenKinds() {
        let v = view()
        let small = target("small", ra: 314.75, dec: 44.3, maj: 10)          // 10′ at 10°/466 pt ≈ 7.8 points
        let big = target("big", ra: 314.75, dec: 44.3, maj: 120)            // ≈ 93 points
        let dark = target("dark", ra: 314.75, dec: 44.3, maj: 120, kind: .dark)
        let away = target("away", ra: 120, dec: -30, maj: 120)               // far outside the view
        let index = MapTargetIndex([small, big, dark, away])
        let all = MapOverlay.candidates(MapOverlay.Input(set: .all), index: index, view: v).map(\.target.id)
        #expect(all == ["big"])
        // Ranked targets draw at any size in "All" and "Tonight's best"; none in "off".
        let ranked = MapOverlay.Input(set: .all, ranked: [small])
        #expect(MapOverlay.candidates(ranked, index: index, view: v).map(\.target.id) == ["small", "big"])
        var best = ranked
        best.set = .tonightsBest
        #expect(MapOverlay.candidates(best, index: index, view: v).map(\.target.id) == ["small"])
        best.set = .off
        #expect(MapOverlay.candidates(best, index: index, view: v).isEmpty)
        // Selected and planned always draw, selected first, each once.
        let always = MapOverlay.Input(set: .off, selected: big, planned: [small, big])
        let c = MapOverlay.candidates(always, index: index, view: v)
        #expect(c.map(\.target.id) == ["big", "small"])
        #expect(c.map(\.tier) == [.selected, .planned])
        // Kinds: dark nebulae are out by default, in when chosen.
        let withDark = MapOverlay.Input(set: .all, kinds: [.dark])
        #expect(MapOverlay.candidates(withDark, index: index, view: v).map(\.target.id) == ["dark"])
    }

    @Test func tonightsBestTakesTheTopForty() {
        let ranked = (0..<60).map { target("R\($0)", ra: 314.75, dec: 44.3, maj: 5) }
        let c = MapOverlay.candidates(MapOverlay.Input(ranked: ranked), index: nil, view: view())
        #expect(c.count == MapOverlay.bestCount)
        #expect(c.first?.rank == 0 && c.last?.rank == 39)
    }

    @Test func belowTheHorizonIsLeftOutButNotTheSelection() {
        let viewpoint = SkyViewpoint(observer: Site.home.observer, date: Date(timeIntervalSince1970: 1_798_000_000))
        // A target 30° below the horizon, straight down from the centre of a horizon view looking at the ground.
        let below = viewpoint.vector(azimuth: 180, altitude: -30)
        let e = SkyFrames.equatorial(below)
        let t = target("low", ra: e.ra, dec: e.dec, maj: 60)
        let v = SkyCamera(azimuth: 180, altitude: -20, degreesPerPoint: 60.0 / 466).view(size: SIMD2(466, 678), viewpoint: viewpoint)
        var input = MapOverlay.Input(ranked: [t], toHorizon: viewpoint.toHorizon)
        #expect(MapOverlay.candidates(input, index: nil, view: v).isEmpty)
        input.selected = t
        #expect(MapOverlay.candidates(input, index: nil, view: v).map(\.target.id) == ["low"])
        input.toHorizon = nil
        input.selected = nil
        #expect(MapOverlay.candidates(input, index: nil, view: v).count == 1)
    }

    @Test func capsHold() {
        let index = MapTargetIndex((0..<500).map { target("C\($0)", ra: 314.75 + Double($0 % 25) * 0.3,
                                                            dec: 41 + Double($0 / 25) * 0.3, maj: 60) })
        let frame = MapOverlay.build(MapOverlay.Input(set: .all), index: index, view: view())
        #expect(frame.items.count <= MapOverlay.maxItems)
        #expect(frame.items.filter { $0.labelRect != nil }.count <= MapOverlay.maxLabels)
    }

    @Test func labelsNeverOverlapAndStayOnScreen() {
        for seed in 1...5 as ClosedRange<UInt64> {
            let ts = crowd(seed: seed)
            let v = view()
            let stars = [NamedStar(name: "Deneb", ra: 310.358, dec: 45.28, mag: 1.25)]
            let frame = MapOverlay.build(MapOverlay.Input(set: .all, kinds: Set(TargetKind.allCases), starNames: stars),
                                         index: MapTargetIndex(ts), view: v)
            let rects = frame.items.compactMap(\.labelRect) + frame.starLabels.map(\.rect)
            #expect(rects.count > 10)
            let screen = ScreenRect(x: 0, y: 0, width: v.size.x, height: v.size.y)
            for (i, a) in rects.enumerated() {
                #expect(screen.contains(a))
                for b in rects[(i + 1)...] { #expect(!a.intersects(b)) }
            }
        }
    }

    @Test func labelPriorityIsSelectedThenPlannedThenRank() {
        // Five targets on one spot: only so many labels fit around it, and they go in priority order.
        let spot = (0..<5).map { target("P\($0)", ra: 314.75, dec: 44.3, maj: 2, name: "Name number \($0)") }
        let input = MapOverlay.Input(set: .tonightsBest, selected: spot[4], planned: [spot[3]], ranked: [spot[0], spot[1], spot[2]])
        let frame = MapOverlay.build(input, index: nil, view: view())
        let labelled = Set(frame.items.filter { $0.labelRect != nil }.map(\.id))
        #expect(labelled.contains("P4"))
        #expect(labelled.contains("P3"))
        #expect(labelled.contains("P0"))
        // Four spots around one point: the lowest ranked is left out.
        #expect(labelled == ["P4", "P3", "P0", "P1"])
        #expect(frame.items.first { $0.id == "P4" }?.tier == .selected)
    }

    @Test func noAngleGivesADashedCircleAtTheMajorDiameter() throws {
        let v = view(field: 4)
        let t = target("round", ra: 314.75, dec: 44.3, maj: 60, min: 20)
        let o = try #require(MapOverlay.outline(t, vector: SkyFrames.vector(ra: t.raDeg, dec: t.decDeg), view: v))
        #expect(o.dashed)
        let c = try #require(v.screen(of: SkyFrames.vector(ra: t.raDeg, dec: t.decDeg)))
        let radii = o.points.map { (($0 - c) * ($0 - c)).sum().squareRoot() }
        let expected = 0.5 / v.degreesPerPoint
        for r in radii { #expect(abs(r - expected) < expected * 0.01) }
        #expect(o.points.first == o.points.last)
    }

    @Test func positionAngleRunsNorthThroughEast() throws {
        // North up, east left: angle 0 is tall, 90 is wide, 45 leans toward the upper left (north-east).
        let v = view(field: 4)
        func extent(_ pa: Double) throws -> (w: Double, h: Double, upperLeft: Bool) {
            let t = target("e", ra: 314.75, dec: 44.3, maj: 60, min: 15, pa: pa)
            let o = try #require(MapOverlay.outline(t, vector: SkyFrames.vector(ra: 314.75, dec: 44.3), view: v))
            #expect(!o.dashed)
            let b = MapOverlay.bounds(o.points)
            let c = v.size / 2
            let top = o.points.min { $0.y < $1.y }!
            return (b.width, b.height, top.x < c.x)
        }
        let north = try extent(0), east = try extent(90), ne = try extent(45)
        #expect(north.h > 3 * north.w)
        #expect(east.w > 3 * east.h)
        #expect(ne.upperLeft)
        // The major axis on screen matches the catalog size.
        #expect(abs(north.h - 1 / v.degreesPerPoint) < 0.02 / v.degreesPerPoint)
    }

    @Test func smallestContainingOutlineWinsTheTap() {
        // A large complex with a small patch inside, neither labelled near the tap.
        let complex = target("IC1396", ra: 324.75, dec: 57.5, maj: 170)
        let trunk = target("vdB142", ra: 324.2, dec: 57.5, maj: 20)
        let v = view(ra: 324.75, dec: 57.5, field: 6)
        var frame = MapOverlay.build(MapOverlay.Input(ranked: [complex, trunk]), index: nil, view: v)
        for i in frame.items.indices { frame.items[i].labelRect = nil }
        let p = v.screen(of: SkyFrames.vector(ra: 324.2, dec: 57.5))!
        #expect(MapHitTest.candidates(at: p, in: frame) == ["vdB142", "IC1396"])
        // Inside the complex but outside the patch.
        let q = v.screen(of: SkyFrames.vector(ra: 325.6, dec: 57.0))!
        #expect(MapHitTest.candidates(at: q, in: frame) == ["IC1396"])
    }

    @Test func labelOrMarkerWithinReachBeatsOutlines() {
        let complex = target("big", ra: 314.75, dec: 44.3, maj: 300)
        let tiny = target("tiny", ra: 314.75, dec: 44.3, maj: 1)
        var frame = MapOverlay.build(MapOverlay.Input(ranked: [complex, tiny]), index: nil, view: view())
        for i in frame.items.indices { frame.items[i].labelRect = nil }
        let tinyItem = frame.items.first { $0.id == "tiny" }!
        #expect(tinyItem.hasMarker)
        // 15 points from the tiny target's marker: the marker wins over the big outline the tap sits in.
        let p = tinyItem.centre + SIMD2(15, 0)
        #expect(MapHitTest.candidates(at: p, in: frame).first == "tiny")
        // A label wins too: put the big one's label right under the finger.
        let i = frame.items.firstIndex { $0.id == "big" }!
        frame.items[i].labelRect = ScreenRect(x: p.x - 5, y: p.y - 5, width: 60, height: 15)
        #expect(MapHitTest.candidates(at: p, in: frame).first == "big")
        // Beyond 22 points of the marker and outside every outline: nothing.
        let far = SIMD2<Double>(5, 5)
        #expect(MapHitTest.candidates(at: far, in: frame).isEmpty)
    }

    @Test func repeatTapsCycleAndEmptySkyClears() {
        let a = target("A", ra: 314.75, dec: 44.3, maj: 200), b = target("B", ra: 314.75, dec: 44.3, maj: 100),
            c = target("C", ra: 314.75, dec: 44.3, maj: 50)
        var frame = MapOverlay.build(MapOverlay.Input(ranked: [a, b, c]), index: nil, view: view())
        for i in frame.items.indices { frame.items[i].labelRect = nil }
        let p = SIMD2<Double>(233, 339)
        var memory: MapHitTest.Memory?
        var picks: [String] = []
        for _ in 0..<4 {
            let r = MapHitTest.pick(at: p, in: frame, after: memory)
            picks.append(r.id ?? "-")
            memory = r.memory
        }
        #expect(picks == ["C", "B", "A", "C"])
        // A tap elsewhere (outside C, inside B) starts again from the top of its own list.
        let r = MapHitTest.pick(at: p + SIMD2(30, 0), in: frame, after: memory)
        #expect(r.id == "B" && r.memory?.index == 0)
        let empty = MapHitTest.pick(at: SIMD2(2, 2), in: frame, after: r.memory)
        #expect(empty.id == nil && empty.memory == nil)
    }

    @Test func pointInPolygon() {
        let square: [SIMD2<Double>] = [SIMD2(0, 0), SIMD2(10, 0), SIMD2(10, 10), SIMD2(0, 10), SIMD2(0, 0)]
        #expect(MapHitTest.contains(square, SIMD2(5, 5)))
        #expect(!MapHitTest.contains(square, SIMD2(15, 5)))
        #expect(!MapHitTest.contains(square, SIMD2(5, -1)))
    }

    @Test func starNamesFollowTheField() {
        #expect(abs(MapOverlay.starNameMagnitude(fieldDegrees: 90) - 1.55) < 0.01)
        #expect(MapOverlay.starNameMagnitude(fieldDegrees: 3) == 3)
        #expect(MapOverlay.starNameMagnitude(fieldDegrees: 180) == 1.5)
        let stars = [NamedStar(name: "Deneb", ra: 310.358, dec: 45.28, mag: 1.25),
                     NamedStar(name: "Sadr", ra: 305.557, dec: 40.257, mag: 2.23)]
        // At 10° (limit 2.5) both show, at 60° (limit about 1.7) only Deneb.
        let near = MapOverlay.build(MapOverlay.Input(starNames: stars), index: nil, view: view(ra: 308, dec: 43, field: 10))
        #expect(near.starLabels.map(\.name) == ["Deneb", "Sadr"])
        let wide = MapOverlay.build(MapOverlay.Input(starNames: stars), index: nil, view: view(ra: 308, dec: 43, field: 60))
        #expect(wide.starLabels.map(\.name) == ["Deneb"])
        // The label sits beside its star.
        let deneb = near.starLabels[0]
        #expect(deneb.rect.distance(to: deneb.star) <= 7)
    }

    @Test func bundledStarNamesAndConstellationLinesDecode() throws {
        let names = try NamedStar.decode(Data(contentsOf: Self.resource("sky-star-names.json")))
        #expect(names.count > 100)
        #expect(names.first?.name == "Sirius")
        let deneb = try #require(names.first { $0.name == "Deneb" })
        #expect(abs(deneb.ra - 310.36) < 0.05 && abs(deneb.dec - 45.28) < 0.05)
        #expect(names.allSatisfy { $0.mag <= 3 && $0.name.count > 1 })

        let lines = try ConstellationLines.decode(Data(contentsOf: Self.resource("sky-constellation-lines.json")))
        #expect(lines.count > 100)
        #expect(lines.allSatisfy { $0.count >= 2 })
        // Every vertex is a unit vector, and Cygnus' cross passes through Deneb.
        #expect(lines.joined().allSatisfy { abs($0.length - 1) < 1e-9 })
        #expect(lines.joined().contains { SkyFrames.angle($0, deneb.vector) < 0.05 })
    }

    @Test func constellationLinesFollowTheViewAndBreakBehindIt() {
        let a = SkyFrames.vector(ra: 310, dec: 45), b = SkyFrames.vector(ra: 300, dec: 35)
        let v = view(ra: 305, dec: 40, field: 40)
        let lines = MapOverlay.lines([[a, b]], view: v)
        #expect(lines.count == 1)
        let run = lines[0]
        #expect(run.count > 3)
        // Ends land on the stars' screen points.
        let pa = v.screen(of: a)!, pb = v.screen(of: b)!
        #expect(((run.first! - pa) * (run.first! - pa)).sum() < 1e-6)
        #expect(((run.last! - pb) * (run.last! - pb)).sum() < 1e-6)
        // A figure on the far side of the sky draws nothing.
        let back = MapOverlay.lines([[SkyFrames.vector(ra: 125, dec: -40), SkyFrames.vector(ra: 130, dec: -35)]], view: v)
        #expect(back.isEmpty)
    }

    @Test func showingCentresTheTargetInEitherMode() {
        let t = target("NGC7000", ra: 314.75, dec: 44.3, maj: 120)
        let size = SIMD2<Double>(466, 678)
        let eq = SkyCamera.start.converted(to: .equatorial, viewpoint: SkyViewpoint(observer: Site.home.observer, date: .now))
            .showing(t, size: size, viewpoint: SkyViewpoint(observer: Site.home.observer, date: .now))
        #expect(eq.mode == .equatorial)
        #expect(abs(eq.longitude - 314.75) < 1e-9 && abs(eq.latitude - 44.3) < 1e-9)
        #expect(abs(eq.degreesPerPoint * 466 - 6) < 1e-9)
        let viewpoint = SkyViewpoint(observer: Site.home.observer, date: Date(timeIntervalSince1970: 1_798_000_000))
        let hz = SkyCamera.start.showing(t, size: size, viewpoint: viewpoint)
        #expect(hz.mode == .horizon)
        let centre = hz.centre(viewpoint)
        #expect(SkyFrames.angle(centre, SkyFrames.vector(ra: 314.75, dec: 44.3)) < 1e-6)
        // Tiny targets open at 1°, huge ones at 60°.
        let tiny = target("tiny", ra: 10, dec: 10, maj: 1)
        #expect(abs(eq.showing(tiny, size: size, viewpoint: viewpoint).degreesPerPoint * 466 - 1) < 1e-9)
        let huge = target("huge", ra: 10, dec: 10, maj: 3000)
        #expect(abs(eq.showing(huge, size: size, viewpoint: viewpoint).degreesPerPoint * 466 - 60) < 1e-9)
    }

    @Test func phaseDSettingsFileLoads() throws {
        let d = try JSONDecoder().decode(SkyMapSettings.self, from: Fixture.data("saved/skymap-d.json"))
        #expect(d.targetSet == .all)
        #expect(d.targetKinds == [.emission, .snr])
        #expect(!d.showConstellations && !d.showStarNames)
        // A Phase C file gets the Phase D defaults.
        let c = try JSONDecoder().decode(SkyMapSettings.self, from: Fixture.data("saved/skymap-c.json"))
        #expect(c.targetSet == .tonightsBest)
        #expect(c.targetKinds == MapOverlay.defaultKinds)
        #expect(c.showConstellations && c.showStarNames)
        // Round trip.
        let again = try JSONDecoder().decode(SkyMapSettings.self, from: JSONEncoder().encode(d))
        #expect(again == d)
    }

    @Test func labelPrefersTheCommonName() {
        #expect(MapOverlay.label(target("NGC7000", ra: 0, dec: 0, maj: 1, name: "North America Nebula")) == "North America Nebula")
        #expect(MapOverlay.label(target("NGC6888", ra: 0, dec: 0, maj: 1)) == "NGC 6888")
        // Shared descriptions give way to the catalog name.
        #expect(MapOverlay.label(target("G73.9+0.9", ra: 0, dec: 0, maj: 1, kind: .snr, name: "Supernova remnant")) == "G73.9+0.9")
        #expect(MapOverlay.label(target("NSNS-O026.2", ra: 0, dec: 0, maj: 1, name: "Uncatalogued oxygen III region"))
                == "NSNS-O026.2")
    }

    @Test func constellationNamesAreSpelledOut() throws {
        #expect(Constellation.names.count == 90)
        #expect(Constellation.name("Cyg") == "Cygnus")
        #expect(Constellation.name("CVn") == "Canes Venatici")
        #expect(Constellation.name("Se2") == "Serpens Cauda")
        #expect(Constellation.name("UMA") == "Ursa Major")
        #expect(Constellation.name("Xyz") == "Xyz")
        // Every abbreviation in the bundled catalog has a name.
        let catalog = try Catalog(url: BundledCatalog.url)
        for c in Set(catalog.targets.compactMap(\.constellation)) { #expect(Constellation.names[c] != nil, "\(c)") }
    }

    @Test func namedTargetsAreLabelledBeforeLargerUnnamedOnes() {
        // One spot: the big unnamed outlines would take every label place, but the named one is labelled first.
        let unnamed = (0..<6).map { target("LBN\($0)", ra: 314.75, dec: 44.3, maj: 60 + Double($0)) }
        let named = target("IC5070", ra: 314.75, dec: 44.3, maj: 40, name: "Pelican Nebula")
        let index = MapTargetIndex(unnamed + [named])
        let frame = MapOverlay.build(MapOverlay.Input(set: .all), index: index, view: view())
        #expect(frame.items.first { $0.id == "IC5070" }?.labelRect != nil)
        #expect(frame.items.filter { $0.labelRect != nil }.count < frame.items.count)
    }

    /// apps/TargetPlanner/Resources/Sky/<name>, read from the repo.
    static func resource(_ name: String) -> URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appending(path: "Resources/Sky/\(name)")
    }
}

extension SplitMix {
    mutating func uniform(_ lo: Double, _ hi: Double) -> Double {
        lo + (hi - lo) * Double(next() >> 11) / Double(UInt64(1) << 53)
    }
}
