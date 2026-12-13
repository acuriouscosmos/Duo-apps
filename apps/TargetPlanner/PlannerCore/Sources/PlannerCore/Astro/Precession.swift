import Foundation

public enum Precession {
    /// J2000 RA/Dec to the mean equinox of date (Meeus 21.2–21.4). Nutation and aberration are
    /// skipped on purpose (under 0.01°, far below any decision the app makes).
    public static func fromJ2000(_ p: Equatorial, to time: AstroTime) -> Equatorial {
        let t = time.t
        let zeta = (2306.2181 * t + 0.30188 * t * t + 0.017998 * t * t * t) / 3600
        let z = (2306.2181 * t + 1.09468 * t * t + 0.018203 * t * t * t) / 3600
        let theta = (2004.3109 * t - 0.42665 * t * t - 0.041833 * t * t * t) / 3600
        let a = AstroMath.cosd(p.dec) * AstroMath.sind(p.ra + zeta)
        let b = AstroMath.cosd(theta) * AstroMath.cosd(p.dec) * AstroMath.cosd(p.ra + zeta)
            - AstroMath.sind(theta) * AstroMath.sind(p.dec)
        let c = AstroMath.sind(theta) * AstroMath.cosd(p.dec) * AstroMath.cosd(p.ra + zeta)
            + AstroMath.cosd(theta) * AstroMath.sind(p.dec)
        return Equatorial(ra: AstroMath.norm360(AstroMath.atan2d(a, b) + z), dec: AstroMath.asind(c))
    }
}
