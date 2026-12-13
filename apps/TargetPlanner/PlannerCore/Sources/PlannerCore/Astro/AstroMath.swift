import Foundation

/// Small angle helpers. All public Astro APIs take and return degrees.
enum AstroMath {
    static let d2r = Double.pi / 180
    static let r2d = 180 / Double.pi

    static func sind(_ x: Double) -> Double { sin(x * d2r) }
    static func cosd(_ x: Double) -> Double { cos(x * d2r) }
    static func tand(_ x: Double) -> Double { tan(x * d2r) }
    static func asind(_ x: Double) -> Double { asin(min(1, max(-1, x))) * r2d }
    static func acosd(_ x: Double) -> Double { acos(min(1, max(-1, x))) * r2d }
    static func atan2d(_ y: Double, _ x: Double) -> Double { atan2(y, x) * r2d }

    /// Wraps an angle into [0, 360).
    static func norm360(_ x: Double) -> Double {
        let r = x.truncatingRemainder(dividingBy: 360)
        return r < 0 ? r + 360 : r
    }

    /// Great-circle separation of two points on a sphere (both in degrees, lon/lat order).
    static func separation(lon1: Double, lat1: Double, lon2: Double, lat2: Double) -> Double {
        acosd(sind(lat1) * sind(lat2) + cosd(lat1) * cosd(lat2) * cosd(lon1 - lon2))
    }
}

/// Right ascension and declination in degrees (equinox of date unless stated).
public struct Equatorial: Sendable, Equatable {
    public var ra: Double
    public var dec: Double
    public init(ra: Double, dec: Double) {
        self.ra = ra
        self.dec = dec
    }
}

/// Altitude above the horizon and azimuth from north through east, in degrees.
public struct Horizontal: Sendable, Equatable {
    public var alt: Double
    public var az: Double
    public init(alt: Double, az: Double) {
        self.alt = alt
        self.az = az
    }
}

/// An observing site. Longitude is east-positive (East Providence is −71.37).
public struct Observer: Sendable, Equatable, Codable {
    public var latitude: Double
    public var longitude: Double
    public var elevation: Double

    public init(latitude: Double, longitude: Double, elevation: Double = 0) {
        self.latitude = latitude
        self.longitude = longitude
        self.elevation = elevation
    }
}
