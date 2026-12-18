import Foundation

/// Where the map looks, in one of two non-rotating frames (`SkyMapMode`). The centre is right ascension and
/// declination (J2000) in equatorial mode, azimuth and altitude in horizon mode. A horizon camera needs a
/// `SkyViewpoint` (site and time) to reach J2000; every method takes the frame matrix from it. Pure value type;
/// the app's map model owns one.
public struct SkyCamera: Sendable, Equatable, Codable {
    public var mode: SkyMapMode
    /// Centre longitude: right ascension, or azimuth (north through east), degrees.
    public var longitude: Double
    /// Centre latitude: declination, or altitude, degrees.
    public var latitude: Double
    /// Scale at the centre of the screen.
    public var degreesPerPoint: Double

    public init(mode: SkyMapMode, longitude: Double, latitude: Double, degreesPerPoint: Double) {
        self.mode = mode
        self.longitude = AstroMath.norm360(longitude)
        self.latitude = min(90, max(-90, latitude))
        self.degreesPerPoint = degreesPerPoint
    }

    public init(ra: Double, dec: Double, degreesPerPoint: Double) {
        self.init(mode: .equatorial, longitude: ra, latitude: dec, degreesPerPoint: degreesPerPoint)
    }

    public init(azimuth: Double, altitude: Double, degreesPerPoint: Double) {
        self.init(mode: .horizon, longitude: azimuth, latitude: altitude, degreesPerPoint: degreesPerPoint)
    }

    /// Narrowest field across the shorter side of the screen, and widest across the longer side (degrees).
    public static let minimumField = 0.25
    public static let maximumField = 180.0

    /// First view (Jake, 2026-12-18): facing north, 40° up (the pole near the centre from New England), about 70°
    /// across the outer display.
    public static let start = SkyCamera(azimuth: 0, altitude: 40, degreesPerPoint: 0.15)

    /// Frame → view for a centre: rows are screen right, screen up and the centre direction. `basisLongitude` is
    /// the longitude counted the way right ascension is (azimuth runs the other way, so it enters negated): the
    /// right-hand row then points west in equatorial mode and toward growing azimuth in horizon mode.
    public static func basis(longitude: Double, latitude: Double) -> SkyMatrix {
        let sa = AstroMath.sind(longitude), ca = AstroMath.cosd(longitude)
        let sd = AstroMath.sind(latitude), cd = AstroMath.cosd(latitude)
        let east = SkyVector(-sa, ca, 0)
        let north = SkyVector(-sd * ca, -sd * sa, cd)
        return SkyMatrix(rows: -east, north, SkyVector(cd * ca, cd * sa, sd))
    }

    /// J2000 → view for an equatorial centre (north up, east left).
    public static func matrix(ra: Double, dec: Double) -> SkyMatrix { basis(longitude: ra, latitude: dec) }

    private var basisLongitude: Double { mode == .horizon ? -longitude : longitude }

    /// A camera of `mode` centred on the frame direction `v`.
    static func centred(on v: SkyVector, mode: SkyMapMode, degreesPerPoint: Double) -> SkyCamera {
        let e = SkyFrames.equatorial(v)
        return SkyCamera(mode: mode, longitude: mode == .horizon ? -e.ra : e.ra, latitude: e.dec,
                         degreesPerPoint: degreesPerPoint)
    }

    /// J2000 → view. `viewpoint` is needed in horizon mode; without one a horizon camera falls back to the
    /// identity frame (only tests and previews do that).
    public func matrix(_ viewpoint: SkyViewpoint?) -> SkyMatrix {
        let b = Self.basis(longitude: basisLongitude, latitude: latitude)
        return mode == .horizon ? b * (viewpoint?.toHorizon ?? .identity) : b
    }

    public func view(size: SIMD2<Double>, viewpoint: SkyViewpoint? = nil) -> ViewState {
        ViewState(matrix: matrix(viewpoint), degreesPerPoint: degreesPerPoint, size: size)
    }

    /// J2000 direction of the centre.
    public func centre(_ viewpoint: SkyViewpoint?) -> SkyVector { matrix(viewpoint).r2 }

    /// The same centre and scale held the other way.
    public func converted(to newMode: SkyMapMode, viewpoint: SkyViewpoint) -> SkyCamera {
        guard newMode != mode else { return self }
        let c = viewpoint.frame(newMode) * centre(viewpoint)
        return Self.centred(on: c, mode: newMode, degreesPerPoint: degreesPerPoint)
    }

    public static func scaleLimits(size: SIMD2<Double>) -> ClosedRange<Double> {
        let short = max(1, min(size.x, size.y)), long = max(1, max(size.x, size.y))
        let lo = minimumField / short, hi = maximumField / long
        return lo...max(lo, hi)
    }

    public func clamped(size: SIMD2<Double>) -> SkyCamera {
        let l = Self.scaleLimits(size: size)
        var c = self
        c.degreesPerPoint = min(l.upperBound, max(l.lowerBound, degreesPerPoint))
        return c
    }

    /// Field across the screen's width, degrees at the centre's scale.
    public func fieldWidth(size: SIMD2<Double>) -> Double { degreesPerPoint * size.x }

    /// Moves the centre so that `sky` (J2000) lands under `point` (a drag: the grabbed point stays under the
    /// finger). One rotation gets close; Newton steps on the centre's longitude and latitude finish the job.
    /// The map never rotates, so near the pole or the zenith an exact solve may not exist; it then keeps the best
    /// centre it found.
    public func panned(keeping sky: SkyVector, at point: SIMD2<Double>, size: SIMD2<Double>,
                       viewpoint: SkyViewpoint? = nil) -> SkyCamera {
        func error(_ c: SkyCamera) -> SIMD2<Double>? {
            c.view(size: size, viewpoint: viewpoint).screen(of: sky).map { $0 - point }
        }
        func norm(_ e: SIMD2<Double>?) -> Double { e.map { ($0 * $0).sum().squareRoot() } ?? .infinity }
        func moved(_ dLon: Double, _ dLat: Double, from c: SkyCamera) -> SkyCamera {
            SkyCamera(mode: mode, longitude: c.longitude + dLon, latitude: c.latitude + dLat,
                      degreesPerPoint: degreesPerPoint)
        }

        var best = self
        var bestErr = norm(error(self))
        // Rotation step, in the camera's frame: carry what is under the point now onto the grabbed point.
        let frame = mode == .horizon ? (viewpoint?.toHorizon ?? .identity) : .identity
        let view = self.view(size: size, viewpoint: viewpoint)
        let under = frame * view.sky(at: point)
        let target = frame * sky
        let axis = under.cross(target)
        let s = axis.length, c = under.dot(target)
        if s > 1e-15 {
            let k = axis / s
            let v = frame * view.centre
            let r = v * c + k.cross(v) * s + k * k.dot(v) * (1 - c)
            let cand = Self.centred(on: r, mode: mode, degreesPerPoint: degreesPerPoint)
            let e = norm(error(cand))
            if e < bestErr { best = cand; bestErr = e }
        }
        // Newton steps with a numerical Jacobian (screen points per degree of centre).
        let h = max(1e-9, degreesPerPoint * 1e-3)
        for _ in 0..<10 where bestErr > 1e-4 {
            // Step latitude away from a pole so the probe stays on the sphere.
            let dLat = best.latitude + h > 90 ? -h : h
            guard let e0 = error(best),
                  let ea = error(moved(h, 0, from: best)),
                  let ed = error(moved(0, dLat, from: best))
            else { break }
            let ja = (ea - e0) / h, jd = (ed - e0) / dLat
            let det = ja.x * jd.y - jd.x * ja.y
            guard abs(det) > 1e-12 else { break }
            let stepLon = -(jd.y * e0.x - jd.x * e0.y) / det
            let stepLat = -(-ja.y * e0.x + ja.x * e0.y) / det
            var improved = false
            var t = 1.0
            for _ in 0..<6 {
                let cand = moved(t * stepLon, t * stepLat, from: best)
                let e = norm(error(cand))
                if e < bestErr { best = cand; bestErr = e; improved = true; break }
                t /= 2
            }
            if !improved { break }
        }
        return best
    }

    /// Zooms by `factor` (2 = twice as close) about a screen point, which keeps its sky point.
    public func zoomed(by factor: Double, about point: SIMD2<Double>, size: SIMD2<Double>,
                       viewpoint: SkyViewpoint? = nil) -> SkyCamera {
        let grabbed = view(size: size, viewpoint: viewpoint).sky(at: point)
        var cam = self
        cam.degreesPerPoint = degreesPerPoint / factor
        cam = cam.clamped(size: size)
        return cam.panned(keeping: grabbed, at: point, size: size, viewpoint: viewpoint)
    }

    /// A pinch from `start`: `scale` since the pinch began, the sky point first under the fingers' midpoint kept
    /// under the midpoint now.
    public static func pinched(from start: SkyCamera, grabbed: SkyVector, scale: Double, midpoint: SIMD2<Double>,
                               size: SIMD2<Double>, viewpoint: SkyViewpoint? = nil) -> SkyCamera {
        var cam = start
        cam.degreesPerPoint = start.degreesPerPoint / max(scale, 1e-6)
        cam = cam.clamped(size: size)
        return cam.panned(keeping: grabbed, at: midpoint, size: size, viewpoint: viewpoint)
    }
}
