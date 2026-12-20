import Foundation

/// Softens the survey's blotchy noise in faint sulfur and oxygen at the finest zoom (Jake, 2026-12-20: "tone it
/// down a bit", on Sh2-124 in SHO). The dot clip removes one-pixel star specks; what is left in faint sulfur and
/// oxygen is the survey's own mottling, a few pixels across, which no rule can tell from faint nebulosity. So this
/// only turns it down: each pixel moves toward a Gaussian blur of its neighbourhood, fully where the blurred level
/// is near the noise and hardly at all where the line is bright.
///
///     g = Gaussian(r, sigma 2 px);  w = amount / (1 + (g / (reach * noise))^2);  r' = r + w (g - r)
///
/// in rayleighs, per tile with mirrored edges; "no data" (code 0) is left alone and left out of the blur.
/// Hydrogen-alpha is not touched. Reference: tools/skymap/faint_tone.py (fixture Fixtures/sky/faint-tone.json).
public enum FaintTone {
    public static let sigma = 2.0
    public static let amount = 0.85
    public static let reach = 8.0
    /// Orders it applies to: the packs' finest (5) and the survey's on-demand tiles (6).
    public static let minimumOrder = 5

    /// Typical pixel noise at order 5 (v2 packs, measured on Sh2-124), rayleighs; nil for a line left alone.
    public static func noise(_ line: EmissionLine) -> Double? {
        switch line {
        case .sulfur: 1.3
        case .oxygen: 0.55
        case .hydrogen: nil
        }
    }

    public static func applies(order: Int, line: EmissionLine) -> Bool { order >= minimumOrder && noise(line) != nil }

    /// Normalised Gaussian taps for offsets -radius...radius (radius 3 sigma).
    public static func kernel(sigma: Double = sigma) -> [Float] {
        let r = Int((3 * sigma).rounded(.up))
        let raw = (-r...r).map { exp(-Double($0 * $0) / (2 * sigma * sigma)) }
        let sum = raw.reduce(0, +)
        return raw.map { Float($0 / sum) }
    }

    /// One plane of pack codes (width × width, on `curve`) toned for `line`; unchanged for a line left alone.
    public static func codes(_ plane: [UInt8], line: EmissionLine, curve: EmissionCurve,
                             width: Int = HiPS.tileWidth) -> [UInt8] {
        guard let n = noise(line), plane.count == width * width else { return plane }
        let k = curve.knee(line), scale = curve.scale(line)
        let table: [Float] = (0..<256).map { $0 == 0 ? 0 : Float(curve.rayleighs(code: UInt8($0), line) ?? 0) }
        let count = width * width
        var r = [Float](repeating: 0, count: count)
        var m = [Float](repeating: 0, count: count)
        for i in 0..<count where plane[i] != 0 {
            r[i] = table[Int(plane[i])]
            m[i] = 1
        }
        let taps = kernel()
        let blurred = blur(r, width: width, taps: taps)
        let weight = blur(m, width: width, taps: taps)
        let rn = Float(reach * n), a = Float(amount)
        let base = curve.base, span = curve.span
        var out = plane
        for i in 0..<count where plane[i] != 0 {
            let wsum = weight[i]
            guard wsum > 0 else { continue }
            let g = blurred[i] / wsum
            let q = max(g, 0) / rn
            let w = a / (1 + q * q)
            let v = r[i] + w * (g - r[i])
            if abs(v - r[i]) < 1e-6 { continue }
            let c = base + span * asinh(Double(v) / k) / scale
            out[i] = UInt8(min(255, max(1, c.rounded(.toNearestOrEven))))
        }
        return out
    }

    /// Separable blur with mirrored edges (-1 → 1, n → n - 2).
    static func blur(_ a: [Float], width w: Int, taps: [Float]) -> [Float] {
        let r = taps.count / 2
        var tmp = [Float](repeating: 0, count: a.count)
        var out = [Float](repeating: 0, count: a.count)
        @inline(__always) func mirror(_ i: Int) -> Int {
            var j = i
            if j < 0 { j = -j }
            if j >= w { j = 2 * (w - 1) - j }
            return min(max(j, 0), w - 1)
        }
        a.withUnsafeBufferPointer { src in
            tmp.withUnsafeMutableBufferPointer { dst in
                for y in 0..<w {
                    let row = y * w
                    for x in 0..<w {
                        var s: Float = 0
                        if x >= r && x < w - r {
                            for t in 0..<taps.count { s += taps[t] * src[row + x + t - r] }
                        } else {
                            for t in 0..<taps.count { s += taps[t] * src[row + mirror(x + t - r)] }
                        }
                        dst[row + x] = s
                    }
                }
            }
        }
        tmp.withUnsafeBufferPointer { src in
            out.withUnsafeMutableBufferPointer { dst in
                for y in 0..<w {
                    for x in 0..<w {
                        var s: Float = 0
                        if y >= r && y < w - r {
                            for t in 0..<taps.count { s += taps[t] * src[(y + t - r) * w + x] }
                        } else {
                            for t in 0..<taps.count { s += taps[t] * src[mirror(y + t - r) * w + x] }
                        }
                        dst[y * w + x] = s
                    }
                }
            }
        }
        return out
    }
}
