import Foundation

public struct MoonPosition: Sendable {
    /// Apparent geocentric RA/Dec of date.
    public let equatorial: Equatorial
    public let distanceKm: Double
}

public enum Moon {
    /// Meeus ch. 47: all 60 longitude/distance terms, the 30 largest latitude terms (about 0.001°).
    public static func position(_ time: AstroTime) -> MoonPosition {
        let e = ecliptic(time)
        let nut = Nutation(t: time.t)
        return MoonPosition(equatorial: Ecliptic.toEquatorial(lambda: e.lambda + nut.dPsi, beta: e.beta,
                                                              eps: nut.trueObliquity),
                            distanceKm: e.distance)
    }

    /// Geometric ecliptic longitude, latitude (degrees, mean equinox of date) and distance (km).
    static func ecliptic(_ time: AstroTime) -> (lambda: Double, beta: Double, distance: Double) {
        let t = time.t, t2 = t * t, t3 = t2 * t, t4 = t3 * t
        let lp = 218.3164477 + 481_267.88123421 * t - 0.0015786 * t2 + t3 / 538_841 - t4 / 65_194_000
        let d = 297.8501921 + 445_267.1114034 * t - 0.0018819 * t2 + t3 / 545_868 - t4 / 113_065_000
        let m = 357.5291092 + 35_999.0502909 * t - 0.0001536 * t2 + t3 / 24_490_000
        let mp = 134.9633964 + 477_198.8675055 * t + 0.0087414 * t2 + t3 / 69_699 - t4 / 14_712_000
        let f = 93.2720950 + 483_202.0175233 * t - 0.0036539 * t2 - t3 / 3_526_000 + t4 / 863_310_000
        let a1 = 119.75 + 131.849 * t, a2 = 53.09 + 479_264.290 * t, a3 = 313.45 + 481_266.484 * t
        let ecc = 1 - 0.002516 * t - 0.0000074 * t2

        var sl = 0.0, sr = 0.0, sb = 0.0
        for (cd, cm, cmp, cf, l, r) in lrTerms {
            let arg = Double(cd) * d + Double(cm) * m + Double(cmp) * mp + Double(cf) * f
            let k = cm == 0 ? 1 : (abs(cm) == 1 ? ecc : ecc * ecc)
            sl += Double(l) * k * AstroMath.sind(arg)
            sr += Double(r) * k * AstroMath.cosd(arg)
        }
        for (cd, cm, cmp, cf, b) in bTerms {
            let arg = Double(cd) * d + Double(cm) * m + Double(cmp) * mp + Double(cf) * f
            let k = cm == 0 ? 1 : (abs(cm) == 1 ? ecc : ecc * ecc)
            sb += Double(b) * k * AstroMath.sind(arg)
        }
        sl += 3958 * AstroMath.sind(a1) + 1962 * AstroMath.sind(lp - f) + 318 * AstroMath.sind(a2)
        sb += -2235 * AstroMath.sind(lp) + 382 * AstroMath.sind(a3) + 175 * AstroMath.sind(a1 - f)
            + 175 * AstroMath.sind(a1 + f) + 127 * AstroMath.sind(lp - mp) - 115 * AstroMath.sind(lp + mp)
        return (AstroMath.norm360(lp + sl / 1e6), sb / 1e6, 385_000.56 + sr / 1000)
    }

    /// Illuminated fraction and phase angle (degrees), Meeus ch. 48.
    public static func illumination(_ time: AstroTime) -> (fraction: Double, phaseAngle: Double) {
        let moon = position(time), sun = Sun.position(time)
        let psi = AstroMath.separation(lon1: sun.equatorial.ra, lat1: sun.equatorial.dec,
                                       lon2: moon.equatorial.ra, lat2: moon.equatorial.dec)
        let i = AstroMath.atan2d(sun.distanceKm * AstroMath.sind(psi),
                                 moon.distanceKm - sun.distanceKm * AstroMath.cosd(psi))
        return ((1 + AstroMath.cosd(i)) / 2, i)
    }

    /// Meeus Table 47.A: D, M, M', F, Σl (1e-6 °), Σr (1e-3 km).
    static let lrTerms: [(Int, Int, Int, Int, Int, Int)] = [
        (0, 0, 1, 0, 6288774, -20905355),
        (2, 0, -1, 0, 1274027, -3699111),
        (2, 0, 0, 0, 658314, -2955968),
        (0, 0, 2, 0, 213618, -569925),
        (0, 1, 0, 0, -185116, 48888),
        (0, 0, 0, 2, -114332, -3149),
        (2, 0, -2, 0, 58793, 246158),
        (2, -1, -1, 0, 57066, -152138),
        (2, 0, 1, 0, 53322, -170733),
        (2, -1, 0, 0, 45758, -204586),
        (0, 1, -1, 0, -40923, -129620),
        (1, 0, 0, 0, -34720, 108743),
        (0, 1, 1, 0, -30383, 104755),
        (2, 0, 0, -2, 15327, 10321),
        (0, 0, 1, 2, -12528, 0),
        (0, 0, 1, -2, 10980, 79661),
        (4, 0, -1, 0, 10675, -34782),
        (0, 0, 3, 0, 10034, -23210),
        (4, 0, -2, 0, 8548, -21636),
        (2, 1, -1, 0, -7888, 24208),
        (2, 1, 0, 0, -6766, 30824),
        (1, 0, -1, 0, -5163, -8379),
        (1, 1, 0, 0, 4987, -16675),
        (2, -1, 1, 0, 4036, -12831),
        (2, 0, 2, 0, 3994, -10445),
        (4, 0, 0, 0, 3861, -11650),
        (2, 0, -3, 0, 3665, 14403),
        (0, 1, -2, 0, -2689, -7003),
        (2, 0, -1, 2, -2602, 0),
        (2, -1, -2, 0, 2390, 10056),
        (1, 0, 1, 0, -2348, 6322),
        (2, -2, 0, 0, 2236, -9884),
        (0, 1, 2, 0, -2120, 5751),
        (0, 2, 0, 0, -2069, 0),
        (2, -2, -1, 0, 2048, -4950),
        (2, 0, 1, -2, -1773, 4130),
        (2, 0, 0, 2, -1595, 0),
        (4, -1, -1, 0, 1215, -3958),
        (0, 0, 2, 2, -1110, 0),
        (3, 0, -1, 0, -892, 3258),
        (2, 1, 1, 0, -810, 2616),
        (4, -1, -2, 0, 759, -1897),
        (0, 2, -1, 0, -713, -2117),
        (2, 2, -1, 0, -700, 2354),
        (2, 1, -2, 0, 691, 0),
        (2, -1, 0, -2, 596, 0),
        (4, 0, 1, 0, 549, -1423),
        (0, 0, 4, 0, 537, -1117),
        (4, -1, 0, 0, 520, -1571),
        (1, 0, -2, 0, -487, -1739),
        (2, 1, 0, -2, -399, 0),
        (0, 0, 2, -2, -381, -4421),
        (1, 1, 1, 0, 351, 0),
        (3, 0, -2, 0, -340, 0),
        (4, 0, -3, 0, 330, 0),
        (2, -1, 2, 0, 327, 0),
        (0, 2, 1, 0, -323, 1165),
        (1, 1, -1, 0, 299, 0),
        (2, 0, 3, 0, 294, 0),
        (2, 0, -1, -2, 0, 8752)
    ]

    /// Meeus Table 47.B (largest 30): D, M, M', F, Σb (1e-6 °).
    static let bTerms: [(Int, Int, Int, Int, Int)] = [
        (0, 0, 0, 1, 5128122),
        (0, 0, 1, 1, 280602),
        (0, 0, 1, -1, 277693),
        (2, 0, 0, -1, 173237),
        (2, 0, -1, 1, 55413),
        (2, 0, -1, -1, 46271),
        (2, 0, 0, 1, 32573),
        (0, 0, 2, 1, 17198),
        (2, 0, 1, -1, 9266),
        (0, 0, 2, -1, 8822),
        (2, -1, 0, -1, 8216),
        (2, 0, -2, -1, 4324),
        (2, 0, 1, 1, 4200),
        (2, 1, 0, -1, -3359),
        (2, -1, -1, 1, 2463),
        (2, -1, 0, 1, 2211),
        (2, -1, -1, -1, 2065),
        (0, 1, -1, -1, -1870),
        (4, 0, -1, -1, 1828),
        (0, 1, 0, 1, -1794),
        (0, 0, 0, 3, -1749),
        (0, 1, -1, 1, -1565),
        (1, 0, 0, 1, -1491),
        (0, 1, 1, 1, -1475),
        (0, 1, 1, -1, -1410),
        (0, 1, 0, -1, -1344),
        (1, 0, 0, -1, -1335),
        (0, 0, 3, 1, 1107),
        (4, 0, 0, -1, 1021),
        (4, 0, -1, 1, 833)
    ]
}
