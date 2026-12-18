import Foundation

/// Gnomonic (tangent-plane) projection about a centre: standard coordinates ξ east and η north, in degrees.
/// The one gnomonic projection in the app (Mosaic, footprints and fixtures share it).
public enum TangentPlane {
    /// RA/Dec (degrees) to (ξ, η) in degrees; nil for points 90° or more from the centre.
    public static func project(_ p: Equatorial, center: Equatorial) -> (xi: Double, eta: Double)? {
        let d0 = center.dec * AstroMath.d2r, d = p.dec * AstroMath.d2r
        let da = (p.ra - center.ra) * AstroMath.d2r
        let cosc = sin(d0) * sin(d) + cos(d0) * cos(d) * cos(da)
        guard cosc > 1e-12 else { return nil }
        let xi = cos(d) * sin(da) / cosc
        let eta = (cos(d0) * sin(d) - sin(d0) * cos(d) * cos(da)) / cosc
        return (xi * AstroMath.r2d, eta * AstroMath.r2d)
    }

    /// Inverse gnomonic projection: standard coordinates (degrees) to RA/Dec (degrees).
    public static func deproject(xi: Double, eta: Double, center: Equatorial) -> Equatorial {
        let x = xi * .pi / 180, y = eta * .pi / 180
        let d0 = center.dec * .pi / 180
        let rho = (x * x + y * y).squareRoot()
        guard rho > 0 else { return center }
        let c = atan(rho)
        let dec = asin(cos(c) * sin(d0) + y * sin(c) * cos(d0) / rho)
        let ra = center.ra * .pi / 180 + atan2(x * sin(c), rho * cos(d0) * cos(c) - y * sin(d0) * sin(c))
        return Equatorial(ra: AstroMath.norm360(ra * 180 / .pi), dec: dec * 180 / .pi)
    }
}
