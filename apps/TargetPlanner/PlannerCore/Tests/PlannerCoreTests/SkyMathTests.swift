import Foundation
import Testing
@testable import PlannerCore

/// Deterministic random numbers for property tests.
struct SplitMix: RandomNumberGenerator {
    var state: UInt64
    init(_ seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

private func arcsec(_ a: SkyVector, _ b: SkyVector) -> Double { SkyFrames.angle(a, b) * 3600 }
private func v(_ p: [Double]) -> SkyVector { SkyFrames.vector(ra: p[0], dec: p[1]) }

/// Sky map Phase B maths against astropy / astropy-healpix (tools/skymap/make_fixtures.py, Fixtures/sky/).
@Suite struct HEALPixTests {
    struct File: Decodable {
        struct Pixel: Decodable {
            let pixel: Int64
            let centre: [Double]
            let corners: [[Double]]
            let parent: Int64?
            let children: [Int64]
            let mesh: [[Double]]?
        }
        struct Order: Decodable {
            let nside: Int64
            let pixel_of_point: [Int64]
            let pixels: [Pixel]
        }
        let points: [[Double]]
        let orders: [String: Order]
    }

    @Test func pixelsCentresCornersAndMesh() throws {
        let f = try JSONDecoder().decode(File.self, from: Fixture.data("sky/healpix.json"))
        var wrong = 0, worst = 0.0
        for (key, entry) in f.orders {
            let order = try #require(Int(key))
            #expect(HEALPix.nside(order) == entry.nside)
            for (p, want) in zip(f.points, entry.pixel_of_point) where HEALPix.pixel(of: v(p), order: order) != want {
                wrong += 1
            }
            for px in entry.pixels {
                worst = max(worst, arcsec(HEALPix.vector(pixel: px.pixel, order: order), v(px.centre)))
                for (c, want) in zip(HEALPix.corners(pixel: px.pixel, order: order), px.corners) {
                    worst = max(worst, arcsec(c, v(want)))
                }
                for m in px.mesh ?? [] {
                    let got = HEALPix.vector(pixel: px.pixel, order: order, dx: m[0], dy: m[1])
                    worst = max(worst, arcsec(got, v([m[2], m[3]])))
                }
                if let parent = px.parent { #expect(HEALPix.parent(px.pixel) == parent) }
                #expect(HEALPix.children(px.pixel) == px.children)
            }
        }
        #expect(wrong == 0, "\(wrong) points in the wrong pixel")
        #expect(worst < 0.05, "positions off by \(worst)″")
    }

    @Test func bitsRoundTrip() {
        var rng = SplitMix(1)
        for _ in 0..<1000 {
            let x = Int64.random(in: 0..<(1 << 29), using: &rng), y = Int64.random(in: 0..<(1 << 29), using: &rng)
            let (a, b) = HEALPix.deinterleave(HEALPix.interleave(x: x, y: y))
            #expect(a == x && b == y)
        }
    }

    /// Every pixel's cap holds points spread over the pixel.
    @Test func capsHoldTheirPixels() {
        var rng = SplitMix(2)
        for _ in 0..<300 {
            let order = Int.random(in: 0...8, using: &rng)
            let p = Int64.random(in: 0..<HEALPix.pixelCount(order), using: &rng)
            let cap = HEALPix.cap(pixel: p, order: order)
            for _ in 0..<20 {
                let q = HEALPix.vector(pixel: p, order: order, dx: .random(in: 0...1, using: &rng),
                                       dy: .random(in: 0...1, using: &rng))
                #expect(cap.contains(q))
            }
        }
    }
}

@Suite struct TileOrientationTests {
    struct File: Decodable {
        struct Case: Decodable {
            let ra: Double, dec: Double
            let order: Int
            let tile: Int64
            let x: Int, y: Int
            let fits_rc: [Int]
            let pack_rc: [Int]
        }
        let fits_orientation: [Bool]
        let pack_orientation: [Bool]
        let cases: [Case]
    }

    @Test func skyPointToTileAndPixel() throws {
        let f = try JSONDecoder().decode(File.self, from: Fixture.data("sky/tiles.json"))
        let pack = try #require(TileOrientation(f.pack_orientation))
        let fits = try #require(TileOrientation(f.fits_orientation))
        #expect(pack == .pack)
        var wrong = 0
        for c in f.cases {
            let (tile, x, y) = HiPS.locate(SkyFrames.vector(ra: c.ra, dec: c.dec), order: c.order)
            let pr = pack.rowCol(x: x, y: y), fr = fits.rowCol(x: x, y: y)
            if tile.pixel != c.tile || x != c.x || y != c.y || [pr.row, pr.col] != c.pack_rc
                || [fr.row, fr.col] != c.fits_rc { wrong += 1 }
        }
        #expect(wrong == 0, "\(wrong) of \(f.cases.count) cases differ")
    }

    /// The mesh path (tile-local position → vector, texture coordinate) agrees with the lookup path (vector →
    /// tile pixel → row and column): what the GPU samples is the pixel the sky point falls in.
    @Test func meshTextureMatchesLookup() {
        var rng = SplitMix(3)
        var wrong = 0
        for _ in 0..<2000 {
            let order = [0, 1, 2, 3, 5].randomElement(using: &rng)!
            let tile = Int64.random(in: 0..<HEALPix.pixelCount(order), using: &rng)
            let x = Double.random(in: 0.001...0.999, using: &rng), y = Double.random(in: 0.001...0.999, using: &rng)
            let (face, ix, iy) = HEALPix.faceXY(pixel: tile, order: order)
            let n = Double(HEALPix.nside(order))
            let dir = HEALPix.vector(face: face, x: (Double(ix) + x) / n, y: (Double(iy) + y) / n)
            let hit = HiPS.locate(dir, order: order)
            let uv = TileOrientation.pack.texture(x: x, y: y) * Double(HiPS.tileWidth)
            let rc = TileOrientation.pack.rowCol(x: hit.x, y: hit.y)
            if hit.tile.pixel != tile || rc.row != Int(uv.y) || rc.col != Int(uv.x) { wrong += 1 }
        }
        #expect(wrong <= 4, "\(wrong) of 2000 disagree (a few may sit exactly on a pixel edge)")
    }

    /// A child drawn from its ancestor's texture lands on the same texels as the child itself.
    @Test func ancestorSubRectangle() {
        var rng = SplitMix(4)
        for o in [TileOrientation.pack, TileOrientation(swap: false, flipColumns: true, flipRows: true)] {
            for _ in 0..<200 {
                let order = Int.random(in: 2...6, using: &rng)
                let key = TileKey(order: order, pixel: .random(in: 0..<HEALPix.pixelCount(order), using: &rng))
                let up = Int.random(in: 1...min(order, 3), using: &rng)
                let anc = key.ancestor(at: order - up)
                let rect = HiPS.rect(of: key, in: anc, orientation: o)
                let x = Double.random(in: 0...1, using: &rng), y = Double.random(in: 0...1, using: &rng)
                // The same sky point as a position inside the ancestor.
                let (_, kx, ky) = HEALPix.faceXY(pixel: key.pixel, order: order)
                let (_, ax, ay) = HEALPix.faceXY(pixel: anc.pixel, order: anc.order)
                let n = Double(1 << up)
                let inAnc = o.texture(x: (Double(kx) - Double(ax) * n + x) / n, y: (Double(ky) - Double(ay) * n + y) / n)
                let viaRect = rect.apply(o.texture(x: x, y: y))
                #expect(abs(inAnc.x - viaRect.x) < 1e-12 && abs(inAnc.y - viaRect.y) < 1e-12)
            }
        }
    }
}

@Suite struct TangentPlaneTests {
    struct File: Decodable {
        struct Projection: Decodable { let centre: [Double]; let xi_eta: [[Double]]; let ra_dec: [[Double]] }
        struct Frame: Decodable { let centre: [Double]; let long: Double; let short: Double; let angle: Double
            let corners: [[Double]] }
        let projection: [Projection]
        let frames: [Frame]
    }

    @Test func projectDeprojectAndFrameCorners() throws {
        let f = try JSONDecoder().decode(File.self, from: Fixture.data("sky/tangent.json"))
        var worst = 0.0
        for p in f.projection {
            let c = Equatorial(ra: p.centre[0], dec: p.centre[1])
            for (xe, rd) in zip(p.xi_eta, p.ra_dec) {
                let got = TangentPlane.deproject(xi: xe[0], eta: xe[1], center: c)
                worst = max(worst, arcsec(SkyFrames.vector(got), v(rd)))
                let back = try #require(TangentPlane.project(Equatorial(ra: rd[0], dec: rd[1]), center: c))
                worst = max(worst, max(abs(back.xi - xe[0]), abs(back.eta - xe[1])) * 3600)
            }
        }
        for fr in f.frames {
            let c = Equatorial(ra: fr.centre[0], dec: fr.centre[1])
            let (ax, ay) = Mosaic.axes(angle: fr.angle)
            let signs: [(Double, Double)] = [(1, 1), (1, -1), (-1, -1), (-1, 1)]
            for ((sx, sy), want) in zip(signs, fr.corners) {
                let xi = sx * fr.long / 2 * ax.0 + sy * fr.short / 2 * ay.0
                let eta = sx * fr.long / 2 * ax.1 + sy * fr.short / 2 * ay.1
                worst = max(worst, arcsec(SkyFrames.vector(TangentPlane.deproject(xi: xi, eta: eta, center: c)), v(want)))
            }
        }
        #expect(worst < 0.01, "off by \(worst)″")
    }
}

@Suite struct SkyFramesTests {
    struct File: Decodable {
        struct Gal: Decodable { let l: Double; let b: Double; let ra: Double; let dec: Double }
        struct Prec: Decodable {
            struct P: Decodable { let ra: Double; let dec: Double; let ra_date: Double; let dec_date: Double }
            let utc: String
            let j2000_to_date: [[Double]]
            let points: [P]
        }
        let galactic_to_j2000: [[Double]]
        let galactic_points: [Gal]
        let precession: [Prec]
    }

    @Test func galacticAndPrecession() throws {
        let f = try JSONDecoder().decode(File.self, from: Fixture.data("sky/frames.json"))
        for g in f.galactic_points {
            let got = SkyFrames.galacticToJ2000 * SkyFrames.vector(ra: g.l, dec: g.b)
            #expect(arcsec(got, SkyFrames.vector(ra: g.ra, dec: g.dec)) < 0.05)
        }
        let iso = ISO8601DateFormatter()
        for p in f.precession {
            let date = try #require(iso.date(from: p.utc + "Z"))
            let m = SkyFrames.precession(to: AstroTime(date))
            let rows = [m.r0, m.r1, m.r2]
            for i in 0..<3 { for j in 0..<3 { #expect(abs(rows[i][j] - p.j2000_to_date[i][j]) < 2e-6) } }
            for q in p.points {
                let got = m * SkyFrames.vector(ra: q.ra, dec: q.dec)
                #expect(arcsec(got, SkyFrames.vector(ra: q.ra_date, dec: q.dec_date)) < 0.3)
                // Same angles as the app's existing precession.
                let old = Precession.fromJ2000(Equatorial(ra: q.ra, dec: q.dec), to: AstroTime(date))
                #expect(arcsec(got, SkyFrames.vector(old)) < 0.001)
            }
        }
    }

    /// The horizon matrix agrees with HorizonMath (itself checked against astropy in AstroTests).
    @Test func horizonMatrixMatchesHorizonMath() {
        var rng = SplitMix(5)
        for _ in 0..<300 {
            let lat = Double.random(in: -70...70, using: &rng), lst = Double.random(in: 0..<360, using: &rng)
            let p = Equatorial(ra: .random(in: 0..<360, using: &rng), dec: .random(in: -85...85, using: &rng))
            let h = SkyFrames.horizontal(SkyFrames.horizon(latitude: lat, lst: lst) * SkyFrames.vector(p))
            let want = HorizonMath.horizontal(p, lst: lst, latitude: lat)
            #expect(AstroMath.separation(lon1: h.az, lat1: h.alt, lon2: want.az, lat2: want.alt) < 1e-5)
        }
    }
}

@Suite struct SkyProjectionTests {
    let size = SIMD2<Double>(951, 669)

    @Test func screenSkyRoundTripAndHandedness() {
        var rng = SplitMix(6)
        for _ in 0..<200 {
            let cam = SkyCamera(ra: .random(in: 0..<360, using: &rng), dec: .random(in: -85...85, using: &rng),
                                degreesPerPoint: .random(in: 0.0005...0.15, using: &rng))
            let view = cam.view(size: size)
            let p = SIMD2(Double.random(in: 0...size.x, using: &rng), Double.random(in: 0...size.y, using: &rng))
            let back = view.screen(of: view.sky(at: p))!
            #expect(((back - p) * (back - p)).sum().squareRoot() < 1e-6)
            // Centre on screen centre; north is up (smaller y); greater right ascension is further left.
            let c = view.screen(of: cam.centre(nil))!
            #expect(abs(c.x - size.x / 2) < 1e-6 && abs(c.y - size.y / 2) < 1e-6)
            let step = cam.degreesPerPoint * 20
            let north = view.screen(of: SkyFrames.vector(ra: cam.longitude, dec: cam.latitude + step))!
            #expect(north.y < c.y - 10 && abs(north.x - c.x) < 1)
            let east = view.screen(of: SkyFrames.vector(ra: cam.longitude + step / AstroMath.cosd(cam.latitude), dec: cam.latitude))!
            #expect(east.x < c.x - 10)
        }
    }

    /// Phase B's device check: the North America Nebula in the centre, the Pelican to its right, Deneb further right.
    @Test func northAmericaNebulaLayout() {
        let cam = SkyCamera(ra: 314.75, dec: 44.3, degreesPerPoint: 10.0 / 951)
        let view = cam.view(size: size)
        let nan = view.screen(of: SkyFrames.vector(ra: 314.75, dec: 44.3))!
        let pelican = view.screen(of: SkyFrames.vector(ra: 312.75, dec: 44.35))!
        let deneb = view.screen(of: SkyFrames.vector(ra: 310.358, dec: 45.280))!
        #expect(pelican.x > nan.x + 50 && deneb.x > pelican.x + 50)
        #expect(deneb.y < nan.y)
        #expect(CoordinateFormat.ra(cam.longitude).hasPrefix("20h 59m"))
    }

    @Test func coneHoldsTheScreen() {
        var rng = SplitMix(7)
        for _ in 0..<200 {
            let cam = SkyCamera(ra: .random(in: 0..<360, using: &rng), dec: .random(in: -90...90, using: &rng),
                                degreesPerPoint: .random(in: 0.0003...0.19, using: &rng))
            let view = cam.view(size: size)
            let cone = view.cone
            for x in stride(from: 0.0, through: size.x, by: size.x / 8) {
                for y in stride(from: 0.0, through: size.y, by: size.y / 8) {
                    #expect(cone.angle(to: view.sky(at: SIMD2(x, y))) <= cone.radius + 1e-9)
                }
            }
        }
    }
}

@Suite struct SkyCameraTests {
    let size = SIMD2<Double>(669, 951)

    private func dist(_ a: SIMD2<Double>?, _ b: SIMD2<Double>) -> Double {
        guard let a else { return .infinity }
        return ((a - b) * (a - b)).sum().squareRoot()
    }

    /// A drag keeps the grabbed sky point under the finger, followed in ten steps as touches arrive. With the pole
    /// on screen north-up cannot always hold the point exactly, so those views are left out of the bound (but
    /// must still give a usable camera).
    @Test func panKeepsTheGrabbedPoint() {
        var rng = SplitMix(8)
        var worst = 0.0, tested = 0
        for _ in 0..<200 {
            let cam = SkyCamera(ra: .random(in: 0..<360, using: &rng), dec: .random(in: -75...75, using: &rng),
                                degreesPerPoint: .random(in: 0.001...0.1, using: &rng))
            let start = SIMD2(Double.random(in: 50...(size.x - 50), using: &rng),
                              Double.random(in: 50...(size.y - 50), using: &rng))
            let grabbed = cam.view(size: size).sky(at: start)
            let drag = SIMD2(Double.random(in: -150...150, using: &rng), Double.random(in: -150...150, using: &rng))
            var moved = cam
            for i in 1...10 { moved = moved.panned(keeping: grabbed, at: start + drag * Double(i) / 10, size: size) }
            #expect(moved.longitude.isFinite && moved.latitude.isFinite && abs(moved.latitude) <= 90)
            let reach = moved.view(size: size).cone.radius * AstroMath.r2d
            guard max(abs(cam.latitude), abs(moved.latitude)) + reach < 88 else { continue }
            tested += 1
            worst = max(worst, dist(moved.view(size: size).screen(of: grabbed), start + drag))
        }
        #expect(tested > 100)
        #expect(worst < 0.5, "grabbed point drifted \(worst) points")
    }

    @Test func pinchKeepsTheMidpointAndLimitsHold() {
        var rng = SplitMix(9)
        var worst = 0.0
        for _ in 0..<200 {
            let cam = SkyCamera(ra: .random(in: 0..<360, using: &rng), dec: .random(in: -60...60, using: &rng),
                                degreesPerPoint: .random(in: 0.001...0.1, using: &rng))
            let mid = SIMD2(Double.random(in: 100...(size.x - 100), using: &rng),
                            Double.random(in: 100...(size.y - 100), using: &rng))
            let grabbed = cam.view(size: size).sky(at: mid)
            let scale = Double.random(in: 0.5...2.5, using: &rng)
            let pinched = SkyCamera.pinched(from: cam, grabbed: grabbed, scale: scale, midpoint: mid, size: size)
            let limits = SkyCamera.scaleLimits(size: size)
            #expect(limits.contains(pinched.degreesPerPoint))
            let reach = max(cam.view(size: size).cone.radius, pinched.view(size: size).cone.radius) * AstroMath.r2d
            if max(abs(cam.latitude), abs(pinched.latitude)) + reach < 88 {
                worst = max(worst, dist(pinched.view(size: size).screen(of: grabbed), mid))
            }
        }
        #expect(worst < 0.5, "midpoint drifted \(worst) points")
        let tight = SkyCamera(ra: 10, dec: 10, degreesPerPoint: 1e-6).clamped(size: size)
        #expect(abs(tight.degreesPerPoint * size.x - SkyCamera.minimumField) < 1e-9)
        let wide = SkyCamera(ra: 10, dec: 10, degreesPerPoint: 5).clamped(size: size)
        #expect(abs(wide.degreesPerPoint * size.y - SkyCamera.maximumField) < 1e-9)
    }

    @Test func doubleTapZoomKeepsThePoint() {
        let cam = SkyCamera(ra: 83.8, dec: -5.4, degreesPerPoint: 0.02)
        let p = SIMD2<Double>(200, 300)
        let grabbed = cam.view(size: size).sky(at: p)
        let z = cam.zoomed(by: 2, about: p, size: size)
        #expect(abs(z.degreesPerPoint - 0.01) < 1e-12)
        #expect(dist(z.view(size: size).screen(of: grabbed), p) < 0.5)
    }
}

/// Horizon mode (Jake's ask on build 144): zenith up, azimuth growing to the right, no rotation.
@Suite struct SkyHorizonTests {
    let size = SIMD2<Double>(466, 678)

    private func viewpoint(_ rng: inout SplitMix) -> SkyViewpoint {
        let date = Date(timeIntervalSince1970: .random(in: 1.7e9...1.9e9, using: &rng))
        return SkyViewpoint(observer: Observer(latitude: .random(in: -60...65, using: &rng),
                                               longitude: .random(in: -180...180, using: &rng)), date: date)
    }

    @Test func horizonFrameMatchesHorizonMath() {
        var rng = SplitMix(21)
        for _ in 0..<200 {
            let vp = viewpoint(&rng)
            let p = Equatorial(ra: .random(in: 0..<360, using: &rng), dec: .random(in: -85...85, using: &rng))
            let got = vp.horizontal(SkyFrames.vector(p))
            let want = HorizonMath.horizontal(Precession.fromJ2000(p, to: AstroTime(vp.date)), time: AstroTime(vp.date),
                                              observer: vp.observer)
            #expect(AstroMath.separation(lon1: got.az, lat1: got.alt, lon2: want.az, lat2: want.alt) < 1e-4)
            let back = vp.horizontal(vp.vector(azimuth: want.az, altitude: want.alt))
            #expect(AstroMath.separation(lon1: back.az, lat1: back.alt, lon2: want.az, lat2: want.alt) < 1e-6)
        }
    }

    @Test func zenithUpAzimuthRight() {
        var rng = SplitMix(22)
        for _ in 0..<200 {
            let vp = viewpoint(&rng)
            let cam = SkyCamera(azimuth: .random(in: 0..<360, using: &rng), altitude: .random(in: -60...80, using: &rng),
                                degreesPerPoint: .random(in: 0.001...0.15, using: &rng))
            let view = cam.view(size: size, viewpoint: vp)
            let c = view.screen(of: vp.vector(azimuth: cam.longitude, altitude: cam.latitude))!
            #expect(abs(c.x - size.x / 2) < 1e-6 && abs(c.y - size.y / 2) < 1e-6)
            let step = cam.degreesPerPoint * 20
            let up = view.screen(of: vp.vector(azimuth: cam.longitude, altitude: cam.latitude + step))!
            #expect(up.y < c.y - 10 && abs(up.x - c.x) < 1e-6)
            let right = view.screen(of: vp.vector(azimuth: cam.longitude + step / AstroMath.cosd(cam.latitude),
                                                  altitude: cam.latitude))!
            #expect(right.x > c.x + 10)
        }
        // Facing south from the north: east (azimuth 90) is on the left, west on the right.
        let vp = SkyViewpoint(observer: Observer(latitude: 41.8, longitude: -71.4), date: Date(timeIntervalSince1970: 1.8e9))
        let view = SkyCamera(azimuth: 180, altitude: 0, degreesPerPoint: 0.5).view(size: size, viewpoint: vp)
        #expect(view.screen(of: vp.vector(azimuth: 135, altitude: 0))!.x < size.x / 2)
        #expect(view.screen(of: vp.vector(azimuth: 225, altitude: 0))!.x > size.x / 2)
    }

    @Test func modeSwitchKeepsTheCentre() {
        var rng = SplitMix(23)
        for _ in 0..<100 {
            let vp = viewpoint(&rng)
            let eq = SkyCamera(ra: .random(in: 0..<360, using: &rng), dec: .random(in: -80...80, using: &rng),
                               degreesPerPoint: 0.05)
            let hor = eq.converted(to: .horizon, viewpoint: vp)
            #expect(hor.mode == .horizon && hor.degreesPerPoint == eq.degreesPerPoint)
            #expect(SkyFrames.angle(hor.centre(vp), eq.centre(vp)) < 1e-9)
            let back = hor.converted(to: .equatorial, viewpoint: vp)
            #expect(SkyFrames.angle(back.centre(nil), eq.centre(nil)) < 1e-9)
        }
    }

    @Test func horizonPanKeepsTheGrabbedPoint() {
        var rng = SplitMix(24)
        var worst = 0.0, tested = 0
        for _ in 0..<200 {
            let vp = viewpoint(&rng)
            let cam = SkyCamera(azimuth: .random(in: 0..<360, using: &rng), altitude: .random(in: -40...70, using: &rng),
                                degreesPerPoint: .random(in: 0.001...0.1, using: &rng))
            let start = SIMD2(Double.random(in: 50...(size.x - 50), using: &rng),
                              Double.random(in: 50...(size.y - 50), using: &rng))
            let grabbed = cam.view(size: size, viewpoint: vp).sky(at: start)
            let drag = SIMD2(Double.random(in: -150...150, using: &rng), Double.random(in: -150...150, using: &rng))
            var moved = cam
            for i in 1...10 {
                moved = moved.panned(keeping: grabbed, at: start + drag * Double(i) / 10, size: size, viewpoint: vp)
            }
            #expect(moved.mode == .horizon && moved.latitude.isFinite && abs(moved.latitude) <= 90)
            let reach = moved.view(size: size, viewpoint: vp).cone.radius * AstroMath.r2d
            guard max(abs(cam.latitude), abs(moved.latitude)) + reach < 88 else { continue }
            tested += 1
            let p = moved.view(size: size, viewpoint: vp).screen(of: grabbed)!
            worst = max(worst, ((p - start - drag) * (p - start - drag)).sum().squareRoot())
        }
        #expect(tested > 80)
        #expect(worst < 0.5, "grabbed point drifted \(worst) points")
    }

    @Test func compassWords() {
        #expect(Compass.point(azimuth: 0) == "North" && Compass.point(azimuth: 359) == "North")
        #expect(Compass.point(azimuth: 200) == "South" && Compass.point(azimuth: 215) == "Southwest")
        #expect(Compass.point(azimuth: -90) == "West")
    }

    @Test func gridSteps() {
        #expect(SkyGrid.step(degreesPerPoint: 0.19, from: SkyGrid.angleSteps) == 15)
        #expect(SkyGrid.step(degreesPerPoint: 0.01, from: SkyGrid.angleSteps) == 1)
        #expect(SkyGrid.step(degreesPerPoint: 0.0003, from: SkyGrid.angleSteps) == 0.25)
        #expect(SkyGrid.step(degreesPerPoint: 1, from: SkyGrid.hourSteps) == 30)
        #expect(SkyGrid.step(degreesPerPoint: 0.05, from: SkyGrid.hourSteps) == 5)
    }

    /// Jake's rule (2026-12-18): astronomical dusk while it is ahead, otherwise now.
    @Test func mapTimeIsDuskBeforeDarkElseNow() {
        let t0 = Date(timeIntervalSince1970: 1.8e9)
        let n = NightTimes(sunset: t0, nauticalDusk: t0 + 3_600, astronomicalDusk: t0 + 5_400,
                           astronomicalDawn: t0 + 30_000, nauticalDawn: t0 + 32_000, sunrise: t0 + 36_000)
        #expect(SkyViewpoint.mapTime(now: t0 - 7_200, night: n) == t0 + 5_400)
        #expect(SkyViewpoint.mapTime(now: t0 + 100, night: n) == t0 + 5_400)
        #expect(SkyViewpoint.mapTime(now: t0 + 5_400, night: n) == t0 + 5_400)
        #expect(SkyViewpoint.mapTime(now: t0 + 20_000, night: n) == t0 + 20_000)
        #expect(SkyViewpoint.mapTime(now: t0 + 35_000, night: n) == t0 + 35_000)
        var light = n
        light.astronomicalDusk = nil
        light.astronomicalDawn = nil
        #expect(SkyViewpoint.mapTime(now: t0 - 7_200, night: light) == t0 + 3_600)
        #expect(SkyViewpoint.mapTime(now: t0, night: nil) == t0)
        #expect(SkyViewpoint.mapTime(now: t0, night: NightTimes()) == t0)
    }
}

@Suite struct TileSelectorTests {
    /// Every point of a 20 × 20 screen grid falls in a selected tile; the count stays bounded.
    @Test func gridIsCovered() {
        var rng = SplitMix(10)
        let sizes: [SIMD2<Double>] = [SIMD2(951, 669), SIMD2(669, 951), SIMD2(466, 678), SIMD2(469, 669)]
        var most = 0
        for _ in 0..<200 {
            let size = sizes.randomElement(using: &rng)!
            let limits = SkyCamera.scaleLimits(size: size)
            let dpp = exp(Double.random(in: log(limits.lowerBound)...log(limits.upperBound), using: &rng))
            let cam = SkyCamera(ra: .random(in: 0..<360, using: &rng), dec: .random(in: -90...90, using: &rng),
                                degreesPerPoint: dpp)
            let view = cam.view(size: size)
            let order = TileSelector.order(for: view, devicePixelsPerPoint: 3, maxOrder: 6)
            let tiles = Set(TileSelector.visible(view, order: order))
            most = max(most, tiles.count)
            for i in 0..<20 {
                for j in 0..<20 {
                    let p = SIMD2(size.x * (Double(i) + 0.5) / 20, size.y * (Double(j) + 0.5) / 20)
                    let hit = HiPS.locate(view.sky(at: p), order: order).tile
                    #expect(tiles.contains(hit), "\(hit) missing at order \(order), dpp \(dpp)")
                }
            }
        }
        #expect(most <= 160, "up to \(most) tiles in one view")
    }

    @Test func orderFollowsThePixelRule() {
        let size = SIMD2<Double>(951, 669)
        let whole = SkyCamera(ra: 0, dec: 0, degreesPerPoint: 180 / 951).view(size: size)
        #expect(TileSelector.order(for: whole, devicePixelsPerPoint: 3, maxOrder: 6) == 1)
        let close = SkyCamera(ra: 0, dec: 0, degreesPerPoint: 2.0 / 951).view(size: size)
        let o = TileSelector.order(for: close, devicePixelsPerPoint: 3, maxOrder: 9)
        let devicePixel = 2.0 / 951 / 3
        #expect(HEALPix.pixelWidth(o + 9) <= TileSelector.pixelRule * devicePixel)
        #expect(HEALPix.pixelWidth(o + 8) > TileSelector.pixelRule * devicePixel)
        #expect(TileSelector.order(for: close, devicePixelsPerPoint: 3, maxOrder: 2) == 2)
    }

    @Test func fallbackNamesTheDeepestLoadedAncestor() {
        let key = TileKey(order: 5, pixel: 9_876)
        let loaded: Set<TileKey> = [key.ancestor(at: 1), key.ancestor(at: 3)]
        let fb = TileSelector.fallback(for: key, orientation: .pack) { loaded.contains($0) }
        #expect(fb?.tile == key.ancestor(at: 3))
        #expect(fb?.rect == HiPS.rect(of: key, in: key.ancestor(at: 3), orientation: .pack))
        #expect(fb?.rect.scale == 0.25)
        #expect(TileSelector.fallback(for: key, orientation: .pack) { _ in false } == nil)
    }
}

@Suite struct EmissionCurveTests {
    struct File: Decodable {
        struct E: Decodable { let line: String; let rayleighs: Double; let code: Int }
        struct D: Decodable { let line: String; let code: Int; let rayleighs: Double }
        let encode: [E]
        let decode: [D]
    }

    @Test func matchesThePythonEncoder() throws {
        let f = try JSONDecoder().decode(File.self, from: Fixture.data("sky/curve.json"))
        let c = EmissionCurve.nsns
        for e in f.encode {
            let line = try #require(EmissionLine(packKey: e.line))
            #expect(Int(c.code(rayleighs: e.rayleighs, line)) == e.code, "\(e.line) \(e.rayleighs) R")
        }
        for d in f.decode {
            let line = try #require(EmissionLine(packKey: d.line))
            let got = try #require(c.rayleighs(code: UInt8(d.code), line))
            #expect(abs(got - d.rayleighs) < 1e-6 * max(1, abs(d.rayleighs)))
        }
        #expect(c.rayleighs(code: 0, .oxygen) == nil)
    }

    @Test func decodeOfEncodeWithinOneStep() {
        let c = EmissionCurve.nsns
        for line in EmissionLine.allCases {
            for code in 2...254 {
                let r = c.rayleighs(code: UInt8(code), line)!
                #expect(abs(Int(c.code(rayleighs: r, line)) - code) <= 1)
            }
        }
    }
}

@Suite struct SkyMapSettingsTests {
    @Test func savedFileAndDefaults() throws {
        let saved = try JSONDecoder().decode(SkyMapSettings.self, from: Fixture.data("saved/skymap-b.json"))
        // A Phase B file has no camera mode: its camera gives way to the horizon start view, its switches stay.
        #expect(saved.camera == .start && saved.camera.mode == .horizon)
        #expect(saved.showStars == false && saved.alignmentDiagnostics == true && saved.showGround)
        #expect(saved.camera.longitude == 0 && saved.showEquatorialGrid && saved.version == SkyMapSettings.currentVersion)
        let b2 = try JSONDecoder().decode(SkyMapSettings.self, from: Fixture.data("saved/skymap-b2.json"))
        #expect(b2.camera == SkyCamera(azimuth: 135, altitude: 20, degreesPerPoint: 0.1))
        #expect(b2.showAltAzGrid && b2.showEquatorialGrid && !b2.showMeridian && !b2.showGround)
        let empty = try JSONDecoder().decode(SkyMapSettings.self, from: Data("{}".utf8))
        #expect(empty == SkyMapSettings())
        let bad = try JSONDecoder().decode(SkyMapSettings.self,
                                           from: Data(#"{"camera":{"mode":"horizon","longitude":1,"latitude":2,"degreesPerPoint":-1}}"#.utf8))
        #expect(bad.camera == .start)
        var s = SkyMapSettings()
        s.camera = SkyCamera(ra: 10, dec: 20, degreesPerPoint: 0.01)
        let again = try JSONDecoder().decode(SkyMapSettings.self, from: JSONEncoder().encode(s))
        #expect(again == s)
    }
}
