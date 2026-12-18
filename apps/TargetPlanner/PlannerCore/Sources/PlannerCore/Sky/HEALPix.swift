import Foundation

/// A cap on the sphere: every point within `radius` (radians) of `centre`.
public struct SkyCap: Sendable, Equatable {
    public var centre: SkyVector
    public var radius: Double

    public init(centre: SkyVector, radius: Double) {
        self.centre = centre
        self.radius = radius
    }

    public func contains(_ v: SkyVector) -> Bool { angle(to: v) <= radius }

    public func intersects(_ o: SkyCap) -> Bool { angle(to: o.centre) <= radius + o.radius }

    /// Angle from the centre to `v`, radians.
    public func angle(to v: SkyVector) -> Double { atan2(centre.cross(v).length, centre.dot(v)) }
}

/// HEALPix, nested scheme only (Górski et al. 2005). A pixel at `order` has nside = 2^order; within its base face it
/// sits at (ix, iy), ix on the even bits of the face-local index and iy on the odd bits. Continuous positions on a
/// face are (x, y) in 0...1 along ix and iy; (0, 0) is the face's south corner, (1, 1) its north corner.
/// Checked against astropy-healpix (Fixtures/sky/healpix.json).
public enum HEALPix {
    static let jpll = [1, 3, 5, 7, 0, 2, 4, 6, 1, 3, 5, 7]
    public static let maxOrder = 29

    public static func nside(_ order: Int) -> Int64 { Int64(1) << order }
    public static func pixelCount(_ order: Int) -> Int64 { 12 << (2 * order) }

    /// Mean pixel width at `order`, degrees.
    public static func pixelWidth(_ order: Int) -> Double {
        (4 * Double.pi / Double(pixelCount(order))).squareRoot() * AstroMath.r2d
    }

    // MARK: Bits

    static func spread(_ v: Int64) -> Int64 {
        var x = UInt64(truncatingIfNeeded: v) & 0xFFFF_FFFF
        x = (x | (x << 16)) & 0x0000_FFFF_0000_FFFF
        x = (x | (x << 8)) & 0x00FF_00FF_00FF_00FF
        x = (x | (x << 4)) & 0x0F0F_0F0F_0F0F_0F0F
        x = (x | (x << 2)) & 0x3333_3333_3333_3333
        x = (x | (x << 1)) & 0x5555_5555_5555_5555
        return Int64(bitPattern: x)
    }

    static func compact(_ v: Int64) -> Int64 {
        var x = UInt64(bitPattern: v) & 0x5555_5555_5555_5555
        x = (x | (x >> 1)) & 0x3333_3333_3333_3333
        x = (x | (x >> 2)) & 0x0F0F_0F0F_0F0F_0F0F
        x = (x | (x >> 4)) & 0x00FF_00FF_00FF_00FF
        x = (x | (x >> 8)) & 0x0000_FFFF_0000_FFFF
        x = (x | (x >> 16)) & 0x0000_0000_FFFF_FFFF
        return Int64(bitPattern: x)
    }

    /// x on the even bits, y on the odd bits.
    public static func interleave(x: Int64, y: Int64) -> Int64 { spread(x) | (spread(y) << 1) }

    public static func deinterleave(_ p: Int64) -> (x: Int64, y: Int64) { (compact(p), compact(p >> 1)) }

    public static func faceXY(pixel: Int64, order: Int) -> (face: Int, ix: Int64, iy: Int64) {
        let npface = Int64(1) << (2 * order)
        let (x, y) = deinterleave(pixel & (npface - 1))
        return (Int(pixel >> (2 * order)), x, y)
    }

    public static func pixel(face: Int, ix: Int64, iy: Int64, order: Int) -> Int64 {
        (Int64(face) << (2 * order)) | interleave(x: ix, y: iy)
    }

    public static func parent(_ pixel: Int64) -> Int64 { pixel >> 2 }
    public static func children(_ pixel: Int64) -> [Int64] { (0..<4).map { pixel << 2 | Int64($0) } }

    // MARK: Positions

    /// The direction at continuous face position (x, y), each 0...1.
    public static func vector(face: Int, x: Double, y: Double) -> SkyVector {
        let quarter = Double.pi / 4
        let xc = Double(jpll[face]) * quarter
        let yc = [quarter, 0, -quarter][face / 4]
        let xh = xc + (x - y) * quarter
        let yh = yc + (x + y - 1) * quarter
        let z: Double, sinTheta: Double, phi: Double
        if abs(yh) <= quarter {
            z = yh * 8 / (3 * .pi)
            sinTheta = max(0, 1 - z * z).squareRoot()
            phi = xh
        } else {
            let sigma = 2 - abs(yh) / quarter
            z = (1 - sigma * sigma / 3) * (yh < 0 ? -1 : 1)
            sinTheta = sigma * ((2 - sigma * sigma / 3) / 3).squareRoot()
            phi = sigma > 1e-15 ? xc + (xh - xc) / sigma : xc
        }
        return SkyVector(sinTheta * cos(phi), sinTheta * sin(phi), z)
    }

    /// The direction at fraction (dx, dy) across a pixel; (0.5, 0.5) is its centre.
    public static func vector(pixel: Int64, order: Int, dx: Double = 0.5, dy: Double = 0.5) -> SkyVector {
        let (face, ix, iy) = faceXY(pixel: pixel, order: order)
        let n = Double(nside(order))
        return vector(face: face, x: (Double(ix) + dx) / n, y: (Double(iy) + dy) / n)
    }

    /// Corners in the order (0, 0), (1, 0), (1, 1), (0, 1): south, east, north, west.
    public static func corners(pixel: Int64, order: Int) -> [SkyVector] {
        [(0.0, 0.0), (1, 0), (1, 1), (0, 1)].map { vector(pixel: pixel, order: order, dx: $0.0, dy: $0.1) }
    }

    /// The boundary as a closed loop of `steps` points per edge, starting at corner (0, 0).
    public static func boundary(pixel: Int64, order: Int, steps: Int = 4) -> [SkyVector] {
        let s = Double(steps)
        var out: [SkyVector] = []
        for i in 0..<steps { out.append(vector(pixel: pixel, order: order, dx: Double(i) / s, dy: 0)) }
        for i in 0..<steps { out.append(vector(pixel: pixel, order: order, dx: 1, dy: Double(i) / s)) }
        for i in 0..<steps { out.append(vector(pixel: pixel, order: order, dx: 1 - Double(i) / s, dy: 1)) }
        for i in 0..<steps { out.append(vector(pixel: pixel, order: order, dx: 0, dy: 1 - Double(i) / s)) }
        return out
    }

    /// A cap that holds the whole pixel: its centre and the farthest boundary sample, with a margin for the
    /// curved edges between samples.
    public static func cap(pixel: Int64, order: Int) -> SkyCap {
        let c = vector(pixel: pixel, order: order)
        var r = 0.0
        for v in boundary(pixel: pixel, order: order, steps: 4) {
            r = max(r, atan2(c.cross(v).length, c.dot(v)))
        }
        return SkyCap(centre: c, radius: r * 1.05 + 1e-9)
    }

    /// The pixel holding a direction (healpy ang2pix, nested).
    public static func pixel(of v: SkyVector, order: Int) -> Int64 {
        let ns = nside(order)
        let n = Double(ns)
        let len = v.length
        let z = v.z / len
        var tt = atan2(v.y, v.x) / (.pi / 2)
        if tt < 0 { tt += 4 }
        if tt >= 4 { tt -= 4 }
        let za = abs(z)
        let face: Int, ix: Int64, iy: Int64
        if za <= 2.0 / 3.0 {
            let t1 = n * (0.5 + tt), t2 = n * z * 0.75
            let jp = Int64(t1 - t2), jm = Int64(t1 + t2)
            let ifp = jp >> order, ifm = jm >> order
            if ifp == ifm { face = Int(ifp | 4) } else if ifp < ifm { face = Int(ifp) } else { face = Int(ifm) + 8 }
            ix = jm & (ns - 1)
            iy = ns - (jp & (ns - 1)) - 1
        } else {
            let ntt = min(3, Int(tt))
            let tp = tt - Double(ntt)
            let st = (v.x * v.x + v.y * v.y).squareRoot() / len
            let tmp = n * st * (3 / (1 + za)).squareRoot()
            let jp = min(ns - 1, Int64(tp * tmp)), jm = min(ns - 1, Int64((1 - tp) * tmp))
            if z > 0 {
                face = ntt
                ix = ns - jm - 1
                iy = ns - jp - 1
            } else {
                face = ntt + 8
                ix = jp
                iy = jm
            }
        }
        return pixel(face: face, ix: ix, iy: iy, order: order)
    }
}
