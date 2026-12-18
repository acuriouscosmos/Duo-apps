import Foundation

/// Stereographic projection, the only projection the map uses. A view-frame vector (x right, y up, z toward the
/// centre of the screen) goes to the plane point 2·(x, y)/(1 + z), in radians at the centre's scale.
public enum Stereographic {
    public static func project(_ v: SkyVector) -> SIMD2<Double>? {
        let d = 1 + v.z
        guard d > 1e-9 else { return nil }
        return SIMD2(v.x, v.y) * (2 / d)
    }

    public static func unproject(_ p: SIMD2<Double>) -> SkyVector {
        let r2 = (p * p).sum()
        return SkyVector(4 * p.x, 4 * p.y, 4 - r2) / (4 + r2)
    }
}

/// Everything needed to put the sky on a screen of `size` points: J2000 → view `matrix` (rows: screen right,
/// screen up, toward the viewer's centre) and the scale at the centre. Screen points have y down, as UIKit.
/// The shader does the same arithmetic in Float.
public struct ViewState: Sendable, Equatable {
    public var matrix: SkyMatrix
    public var degreesPerPoint: Double
    public var size: SIMD2<Double>

    public init(matrix: SkyMatrix, degreesPerPoint: Double, size: SIMD2<Double>) {
        self.matrix = matrix
        self.degreesPerPoint = degreesPerPoint
        self.size = size
    }

    public var pointsPerRadian: Double { AstroMath.r2d / degreesPerPoint }
    public var centre: SkyVector { matrix.r2 }

    /// Screen point of a J2000 direction; nil at the antipode of the centre.
    public func screen(of v: SkyVector) -> SIMD2<Double>? {
        guard let p = Stereographic.project(matrix * v) else { return nil }
        let k = pointsPerRadian
        return SIMD2(size.x / 2 + p.x * k, size.y / 2 - p.y * k)
    }

    /// The J2000 direction under a screen point.
    public func sky(at point: SIMD2<Double>) -> SkyVector {
        let k = pointsPerRadian
        let p = SIMD2((point.x - size.x / 2) / k, (size.y / 2 - point.y) / k)
        return matrix.transposed * Stereographic.unproject(p)
    }

    /// A cap holding everything on screen: the angle from the centre to the farthest corner (stereographic
    /// distance grows with radius, so the corners are the farthest points).
    public var cone: SkyCap {
        let k = pointsPerRadian
        let r = (size / 2 / k)
        let rho = (r * r).sum().squareRoot()
        return SkyCap(centre: centre, radius: min(Double.pi, 2 * atan(rho / 2)))
    }
}
