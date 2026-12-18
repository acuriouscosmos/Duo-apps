import Foundation

/// A direction on the sky as a unit vector: x toward right ascension 0, z toward the north pole (J2000 unless stated).
public typealias SkyVector = SIMD3<Double>

extension SIMD3 where Scalar == Double {
    public func dot(_ o: SIMD3<Double>) -> Double { (self * o).sum() }
    public func cross(_ o: SIMD3<Double>) -> SIMD3<Double> {
        SIMD3(y * o.z - z * o.y, z * o.x - x * o.z, x * o.y - y * o.x)
    }
    public var length: Double { dot(self).squareRoot() }
    public var normalized: SIMD3<Double> { self / length }
}

/// A 3 × 3 rotation stored as rows. `m * v` rotates a column vector; `a * b` applies b first.
public struct SkyMatrix: Sendable, Equatable {
    public var r0: SkyVector, r1: SkyVector, r2: SkyVector

    public init(rows r0: SkyVector, _ r1: SkyVector, _ r2: SkyVector) {
        self.r0 = r0
        self.r1 = r1
        self.r2 = r2
    }

    public static let identity = SkyMatrix(rows: SkyVector(1, 0, 0), SkyVector(0, 1, 0), SkyVector(0, 0, 1))

    public var transposed: SkyMatrix {
        SkyMatrix(rows: SkyVector(r0.x, r1.x, r2.x), SkyVector(r0.y, r1.y, r2.y), SkyVector(r0.z, r1.z, r2.z))
    }

    public static func * (m: SkyMatrix, v: SkyVector) -> SkyVector {
        SkyVector(m.r0.dot(v), m.r1.dot(v), m.r2.dot(v))
    }

    public static func * (a: SkyMatrix, b: SkyMatrix) -> SkyMatrix {
        let t = b.transposed
        return SkyMatrix(rows: SkyVector(a.r0.dot(t.r0), a.r0.dot(t.r1), a.r0.dot(t.r2)),
                         SkyVector(a.r1.dot(t.r0), a.r1.dot(t.r1), a.r1.dot(t.r2)),
                         SkyVector(a.r2.dot(t.r0), a.r2.dot(t.r1), a.r2.dot(t.r2)))
    }

    /// Frame rotation about z by `deg` (coordinates in a frame turned by +deg), as Meeus / IAU R3.
    static func r3(_ deg: Double) -> SkyMatrix {
        let c = AstroMath.cosd(deg), s = AstroMath.sind(deg)
        return SkyMatrix(rows: SkyVector(c, s, 0), SkyVector(-s, c, 0), SkyVector(0, 0, 1))
    }

    /// Frame rotation about y by `deg`, as IAU R2.
    static func r2(_ deg: Double) -> SkyMatrix {
        let c = AstroMath.cosd(deg), s = AstroMath.sind(deg)
        return SkyMatrix(rows: SkyVector(c, 0, -s), SkyVector(0, 1, 0), SkyVector(s, 0, c))
    }
}

/// Frame changes for the sky map: one matrix per change, tested against astropy (Fixtures/sky/frames.json).
public enum SkyFrames {
    public static func vector(ra: Double, dec: Double) -> SkyVector {
        let cd = AstroMath.cosd(dec)
        return SkyVector(cd * AstroMath.cosd(ra), cd * AstroMath.sind(ra), AstroMath.sind(dec))
    }

    public static func vector(_ p: Equatorial) -> SkyVector { vector(ra: p.ra, dec: p.dec) }

    /// Right ascension 0..<360 and declination, degrees.
    public static func equatorial(_ v: SkyVector) -> Equatorial {
        let ra = AstroMath.norm360(atan2(v.y, v.x) * AstroMath.r2d)
        let dec = atan2(v.z, (v.x * v.x + v.y * v.y).squareRoot()) * AstroMath.r2d
        return Equatorial(ra: ra, dec: dec)
    }

    /// Angle between two directions in degrees, accurate at small and large angles.
    public static func angle(_ a: SkyVector, _ b: SkyVector) -> Double {
        atan2(a.cross(b).length, a.dot(b)) * AstroMath.r2d
    }

    /// Galactic to FK5 J2000 (astropy's Galactic and FK5(equinox=J2000) frames).
    public static let galacticToJ2000 = SkyMatrix(
        rows: SkyVector(-0.054875539396, 0.494109453623, -0.867666135686),
        SkyVector(-0.873437104727, -0.444829594299, -0.198076389611),
        SkyVector(-0.48383499177, 0.746982248702, 0.455983794518))

    /// J2000 to the mean equator and equinox of date: the same angles as `Precession` (Meeus 21.2).
    public static func precession(to time: AstroTime) -> SkyMatrix {
        let t = time.t
        let zeta = (2306.2181 * t + 0.30188 * t * t + 0.017998 * t * t * t) / 3600
        let z = (2306.2181 * t + 1.09468 * t * t + 0.018203 * t * t * t) / 3600
        let theta = (2004.3109 * t - 0.42665 * t * t - 0.041833 * t * t * t) / 3600
        return SkyMatrix.r3(-z) * SkyMatrix.r2(theta) * SkyMatrix.r3(-zeta)
    }

    /// Equator of date to the horizon frame: x toward the north point, y toward the west point, z to the zenith.
    /// Altitude = asin(z); azimuth (north through east) = atan2(−y, x). `lst` and `latitude` in degrees.
    public static func horizon(latitude: Double, lst: Double) -> SkyMatrix {
        let sp = AstroMath.sind(latitude), cp = AstroMath.cosd(latitude)
        // In the frame turned by the sidereal time, x points to the meridian on the equator and y east.
        let local = SkyMatrix(rows: SkyVector(-sp, 0, cp), SkyVector(0, -1, 0), SkyVector(cp, 0, sp))
        return local * SkyMatrix.r3(lst)
    }

    public static func horizontal(_ v: SkyVector) -> Horizontal {
        Horizontal(alt: atan2(v.z, (v.x * v.x + v.y * v.y).squareRoot()) * AstroMath.r2d,
                   az: AstroMath.norm360(atan2(-v.y, v.x) * AstroMath.r2d))
    }
}
