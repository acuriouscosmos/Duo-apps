import Foundation

/// The Moon on the map (sky map Phase G) at the viewpoint's time: topocentric direction in the map's J2000 frame,
/// apparent size, phase and the Sun's direction for the bright limb. Positions are Meeus (`Moon`, `Sun`) of date,
/// taken back to J2000 by precession (nutation and aberration, under 30″, are left out like everywhere on the map).
public struct MapMoon: Sendable, Equatable {
    /// J2000 unit vector from the site (parallax included: up to about 1° near the horizon).
    public let direction: SkyVector
    /// Geometric altitude and azimuth from the site, degrees (no refraction, like the map's lines).
    public let horizontal: Horizontal
    /// Apparent radius, degrees (about 0.25°).
    public let radius: Double
    /// Illuminated fraction, 0…1.
    public let illuminated: Double
    /// J2000 unit vector to the Sun.
    public let sunDirection: SkyVector

    /// Mean equatorial radius of the Earth, km (as `HorizonMath.moonTopocentricAltitude`).
    static let earthRadiusKm = 6378.14
    static let moonRadiusKm = 1737.4

    public init(viewpoint: SkyViewpoint) {
        let time = AstroTime(viewpoint.date)
        let toJ2000 = SkyFrames.precession(to: time).transposed
        let moon = Moon.position(time)
        let geo = toJ2000 * SkyFrames.vector(moon.equatorial)
        // From the Earth's centre to the site: the zenith (horizon frame z), one Earth radius.
        let h = viewpoint.toHorizon * geo * moon.distanceKm - SkyVector(0, 0, Self.earthRadiusKm)
        let distance = h.length
        direction = viewpoint.toHorizon.transposed * (h / distance)
        horizontal = SkyFrames.horizontal(h / distance)
        radius = asin(Self.moonRadiusKm / distance) * AstroMath.r2d
        illuminated = Moon.illumination(time).fraction
        sunDirection = toJ2000 * SkyFrames.vector(Sun.position(time).equatorial)
    }

    /// The disc as drawn on a view, or nil when the Moon is behind the viewer or off the view's edge by more than
    /// its size. `minimumRadius` (points) keeps it visible on wide fields.
    public func disc(in view: ViewState, minimumRadius: Double = 7) -> MoonDisc? {
        guard view.matrix.r2.dot(direction) > -0.5, let c = view.screen(of: direction) else { return nil }
        let r = max(radius / view.degreesPerPoint, minimumRadius)
        guard c.x > -r, c.y > -r, c.x < view.size.x + r, c.y < view.size.y + r else { return nil }
        // The bright limb faces the Sun along the great circle from the Moon: a point a little that way, projected.
        let toward = sunDirection - direction * sunDirection.dot(direction)
        var limb = SIMD2<Double>(1, 0)
        if toward.length > 1e-9, let p = view.screen(of: (direction + toward.normalized * 1e-3).normalized) {
            let d = p - c
            let len = (d * d).sum().squareRoot()
            if len > 1e-12 { limb = d / len }
        }
        return MoonDisc(centre: c, radius: r, limb: limb, illuminated: illuminated)
    }
}

/// The Moon's disc in screen points: centre, radius and the direction of the bright limb (unit, screen axes).
public struct MoonDisc: Sendable, Equatable {
    public let centre: SIMD2<Double>
    public let radius: Double
    public let limb: SIMD2<Double>
    public let illuminated: Double

    /// The lit part as a polygon: the half disc toward the Sun closed by the terminator, an ellipse whose half-width
    /// is |1 − 2k| of the radius (k the illuminated fraction), so its area is k of the disc.
    public func litPolygon(segments: Int = 24) -> [SIMD2<Double>] {
        let n = SIMD2(-limb.y, limb.x)
        let k = min(1, max(0, illuminated))
        var points: [SIMD2<Double>] = []
        for i in 0...segments {
            let a = -Double.pi / 2 + Double.pi * Double(i) / Double(segments)
            points.append(centre + radius * (cos(a) * limb + sin(a) * n))
        }
        for i in 1..<segments {
            let a = Double.pi / 2 - Double.pi * Double(i) / Double(segments)
            points.append(centre + radius * ((1 - 2 * k) * cos(a) * limb + sin(a) * n))
        }
        return points
    }
}
