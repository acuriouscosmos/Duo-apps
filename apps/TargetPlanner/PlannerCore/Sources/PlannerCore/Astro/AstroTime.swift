import Foundation

/// Julian dates for one instant: UT for Earth rotation, TT for ephemerides.
public struct AstroTime: Sendable, Equatable {
    /// TT − UT. About 69 s in 2026; the error from holding it fixed is far below 0.01°.
    public static let deltaT: Double = 69.0

    public let jdUT: Double
    public var jdTT: Double { jdUT + Self.deltaT / 86_400 }
    /// Julian centuries of TT since J2000.0.
    public var t: Double { (jdTT - 2_451_545.0) / 36_525 }

    public init(_ date: Date) {
        jdUT = date.timeIntervalSince1970 / 86_400 + 2_440_587.5
    }

    public init(jdUT: Double) {
        self.jdUT = jdUT
    }

    /// Greenwich mean sidereal time in degrees (Meeus 12.4).
    public var gmst: Double {
        let tu = (jdUT - 2_451_545.0) / 36_525
        return AstroMath.norm360(280.46061837 + 360.98564736629 * (jdUT - 2_451_545.0)
                                 + 0.000387933 * tu * tu - tu * tu * tu / 38_710_000)
    }
}

/// Nutation and obliquity (Meeus ch. 22, low-accuracy series), degrees.
struct Nutation {
    let dPsi: Double
    let dEps: Double
    let meanObliquity: Double
    var trueObliquity: Double { meanObliquity + dEps }

    init(t: Double) {
        let om = 125.04452 - 1934.136261 * t
        let ls = 280.4665 + 36_000.7698 * t
        let lm = 218.3165 + 481_267.8813 * t
        dPsi = (-17.20 * AstroMath.sind(om) - 1.32 * AstroMath.sind(2 * ls)
                - 0.23 * AstroMath.sind(2 * lm) + 0.21 * AstroMath.sind(2 * om)) / 3600
        dEps = (9.20 * AstroMath.cosd(om) + 0.57 * AstroMath.cosd(2 * ls)
                + 0.10 * AstroMath.cosd(2 * lm) - 0.09 * AstroMath.cosd(2 * om)) / 3600
        meanObliquity = 23 + 26.0 / 60 + 21.448 / 3600
            - (46.8150 * t + 0.00059 * t * t - 0.001813 * t * t * t) / 3600
    }
}

enum Ecliptic {
    /// Ecliptic longitude/latitude to RA/Dec for obliquity `eps` (all degrees).
    static func toEquatorial(lambda: Double, beta: Double, eps: Double) -> Equatorial {
        let ra = AstroMath.atan2d(AstroMath.sind(lambda) * AstroMath.cosd(eps) - AstroMath.tand(beta) * AstroMath.sind(eps),
                                  AstroMath.cosd(lambda))
        let dec = AstroMath.asind(AstroMath.sind(beta) * AstroMath.cosd(eps)
                                  + AstroMath.cosd(beta) * AstroMath.sind(eps) * AstroMath.sind(lambda))
        return Equatorial(ra: AstroMath.norm360(ra), dec: dec)
    }
}
