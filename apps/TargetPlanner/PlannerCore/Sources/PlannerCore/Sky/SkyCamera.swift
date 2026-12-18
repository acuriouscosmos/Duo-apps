import Foundation

/// Where the map looks: equatorial, north up and east left (the ASIAIR atlas). Pure value type; the app's map
/// model owns one. Horizon mode joins in Phase G.
public struct SkyCamera: Sendable, Equatable, Codable {
    /// Centre, J2000 degrees.
    public var ra: Double
    public var dec: Double
    /// Scale at the centre of the screen.
    public var degreesPerPoint: Double

    public init(ra: Double, dec: Double, degreesPerPoint: Double) {
        self.ra = AstroMath.norm360(ra)
        self.dec = min(90, max(-90, dec))
        self.degreesPerPoint = degreesPerPoint
    }

    /// Narrowest field across the shorter side of the screen, and widest across the longer side (degrees).
    public static let minimumField = 0.25
    public static let maximumField = 180.0

    /// Whole sky around Cygnus, the first view.
    public static let start = SkyCamera(ra: 300, dec: 35, degreesPerPoint: 0.15)

    public var centre: Equatorial { Equatorial(ra: ra, dec: dec) }

    /// J2000 → view: rows are screen right (west), screen up (north) and the centre direction.
    public static func matrix(ra: Double, dec: Double) -> SkyMatrix {
        let sa = AstroMath.sind(ra), ca = AstroMath.cosd(ra)
        let sd = AstroMath.sind(dec), cd = AstroMath.cosd(dec)
        let east = SkyVector(-sa, ca, 0)
        let north = SkyVector(-sd * ca, -sd * sa, cd)
        return SkyMatrix(rows: -east, north, SkyVector(cd * ca, cd * sa, sd))
    }

    public func view(size: SIMD2<Double>) -> ViewState {
        ViewState(matrix: Self.matrix(ra: ra, dec: dec), degreesPerPoint: degreesPerPoint, size: size)
    }

    public static func scaleLimits(size: SIMD2<Double>) -> ClosedRange<Double> {
        let short = max(1, min(size.x, size.y)), long = max(1, max(size.x, size.y))
        let lo = minimumField / short, hi = maximumField / long
        return lo...max(lo, hi)
    }

    public func clamped(size: SIMD2<Double>) -> SkyCamera {
        let l = Self.scaleLimits(size: size)
        return SkyCamera(ra: ra, dec: dec, degreesPerPoint: min(l.upperBound, max(l.lowerBound, degreesPerPoint)))
    }

    /// Field across the screen's width, degrees at the centre's scale.
    public func fieldWidth(size: SIMD2<Double>) -> Double { degreesPerPoint * size.x }

    /// Moves the centre so that `sky` lands under `point` (a drag: the grabbed point stays under the finger).
    /// One rotation gets close; Newton steps on the centre's right ascension and declination finish the job.
    /// North stays up, so near a pole an exact solve may not exist; it then keeps the best centre it found.
    public func panned(keeping sky: SkyVector, at point: SIMD2<Double>, size: SIMD2<Double>) -> SkyCamera {
        func error(_ c: SkyCamera) -> SIMD2<Double>? {
            c.view(size: size).screen(of: sky).map { $0 - point }
        }
        func norm(_ e: SIMD2<Double>?) -> Double { e.map { ($0 * $0).sum().squareRoot() } ?? .infinity }

        var best = self
        var bestErr = norm(error(self))
        // Rotation step: carry what is under the point now onto the grabbed point.
        let view = self.view(size: size)
        let under = view.sky(at: point)
        let axis = under.cross(sky)
        let s = axis.length, c = under.dot(sky)
        if s > 1e-15 {
            let k = axis / s
            let v = view.centre
            let r = SkyFrames.equatorial(v * c + k.cross(v) * s + k * k.dot(v) * (1 - c))
            let cand = SkyCamera(ra: r.ra, dec: r.dec, degreesPerPoint: degreesPerPoint)
            let e = norm(error(cand))
            if e < bestErr { best = cand; bestErr = e }
        }
        // Newton steps with a numerical Jacobian (screen points per degree of centre).
        let h = max(1e-9, degreesPerPoint * 1e-3)
        for _ in 0..<10 where bestErr > 1e-4 {
            // Step declination away from a pole so the probe stays on the sphere.
            let dDec = best.dec + h > 90 ? -h : h
            guard let e0 = error(best),
                  let ea = error(SkyCamera(ra: best.ra + h, dec: best.dec, degreesPerPoint: degreesPerPoint)),
                  let ed = error(SkyCamera(ra: best.ra, dec: best.dec + dDec, degreesPerPoint: degreesPerPoint))
            else { break }
            let ja = (ea - e0) / h, jd = (ed - e0) / dDec
            let det = ja.x * jd.y - jd.x * ja.y
            guard abs(det) > 1e-12 else { break }
            let stepRA = -(jd.y * e0.x - jd.x * e0.y) / det
            let stepDec = -(-ja.y * e0.x + ja.x * e0.y) / det
            var improved = false
            var t = 1.0
            for _ in 0..<6 {
                let cand = SkyCamera(ra: best.ra + t * stepRA, dec: best.dec + t * stepDec, degreesPerPoint: degreesPerPoint)
                let e = norm(error(cand))
                if e < bestErr { best = cand; bestErr = e; improved = true; break }
                t /= 2
            }
            if !improved { break }
        }
        return best
    }

    /// Zooms by `factor` (2 = twice as close) about a screen point, which keeps its sky point.
    public func zoomed(by factor: Double, about point: SIMD2<Double>, size: SIMD2<Double>) -> SkyCamera {
        let grabbed = view(size: size).sky(at: point)
        var cam = self
        cam.degreesPerPoint = degreesPerPoint / factor
        cam = cam.clamped(size: size)
        return cam.panned(keeping: grabbed, at: point, size: size)
    }

    /// A pinch from `start`: `scale` since the pinch began, the sky point first under the fingers' midpoint kept
    /// under the midpoint now.
    public static func pinched(from start: SkyCamera, grabbed: SkyVector, scale: Double, midpoint: SIMD2<Double>,
                               size: SIMD2<Double>) -> SkyCamera {
        var cam = start
        cam.degreesPerPoint = start.degreesPerPoint / max(scale, 1e-6)
        cam = cam.clamped(size: size)
        return cam.panned(keeping: grabbed, at: midpoint, size: size)
    }
}
