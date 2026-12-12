import Foundation

public struct SunPosition: Sendable {
    /// Apparent RA/Dec of date.
    public let equatorial: Equatorial
    /// Apparent ecliptic longitude, degrees.
    public let longitude: Double
    public let distanceKm: Double
}

public enum Sun {
    /// Meeus ch. 25, low precision (about 0.01°).
    public static func position(_ time: AstroTime) -> SunPosition {
        let t = time.t
        let l0 = 280.46646 + 36_000.76983 * t + 0.0003032 * t * t
        let m = 357.52911 + 35_999.05029 * t - 0.0001537 * t * t
        let e = 0.016708634 - 0.000042037 * t - 0.0000001267 * t * t
        let c = (1.914602 - 0.004817 * t - 0.000014 * t * t) * AstroMath.sind(m)
            + (0.019993 - 0.000101 * t) * AstroMath.sind(2 * m)
            + 0.000289 * AstroMath.sind(3 * m)
        let trueLongitude = l0 + c
        let nu = m + c
        let r = 1.000001018 * (1 - e * e) / (1 + e * AstroMath.cosd(nu))
        let om = 125.04 - 1934.136 * t
        let lambda = trueLongitude - 0.00569 - 0.00478 * AstroMath.sind(om)
        let eps = Nutation(t: t).meanObliquity + 0.00256 * AstroMath.cosd(om)
        return SunPosition(equatorial: Ecliptic.toEquatorial(lambda: lambda, beta: 0, eps: eps),
                           longitude: AstroMath.norm360(lambda),
                           distanceKm: r * 149_597_870.7)
    }
}
