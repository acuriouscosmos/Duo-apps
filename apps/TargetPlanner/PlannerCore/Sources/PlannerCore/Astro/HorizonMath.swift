import Foundation

public enum HorizonMath {
    /// Geometric (airless) altitude and azimuth of an RA/Dec of date.
    public static func horizontal(_ p: Equatorial, time: AstroTime, observer: Observer) -> Horizontal {
        horizontal(p, lst: AstroMath.norm360(time.gmst + observer.longitude), latitude: observer.latitude)
    }

    /// Same, with local sidereal time already computed (degrees). Used in grid loops.
    public static func horizontal(_ p: Equatorial, lst: Double, latitude: Double) -> Horizontal {
        let h = lst - p.ra
        let alt = AstroMath.asind(AstroMath.sind(latitude) * AstroMath.sind(p.dec)
                                  + AstroMath.cosd(latitude) * AstroMath.cosd(p.dec) * AstroMath.cosd(h))
        let az = AstroMath.atan2d(AstroMath.sind(h),
                                  AstroMath.cosd(h) * AstroMath.sind(latitude) - AstroMath.tand(p.dec) * AstroMath.cosd(latitude)) + 180
        return Horizontal(alt: alt, az: AstroMath.norm360(az))
    }

    /// Refraction to add to a true altitude (degrees); Bennett/Saemundsson, zero below −1°.
    public static func refraction(trueAltitude h: Double) -> Double {
        guard h > -1 else { return 0 }
        return 1.02 / AstroMath.tand(h + 10.3 / (h + 5.11)) / 60
    }

    /// Kasten–Young 1989 airmass for an apparent altitude; infinite at or below the horizon.
    public static func airmass(apparentAltitude alt: Double) -> Double {
        guard alt > 0 else { return .infinity }
        let z = 90 - alt
        return 1 / (AstroMath.cosd(z) + 0.50572 * pow(96.07995 - z, -1.6364))
    }

    /// Topocentric altitude of the Moon from its geocentric altitude (parallax up to about 1°).
    public static func moonTopocentricAltitude(geocentric alt: Double, distanceKm: Double) -> Double {
        alt - AstroMath.asind(6378.14 / distanceKm * AstroMath.cosd(alt))
    }
}
