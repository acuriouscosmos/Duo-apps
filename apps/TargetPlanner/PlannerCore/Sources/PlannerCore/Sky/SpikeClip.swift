import Foundation

/// The dot clip (sky map v2, 2026-12-20): removes the faint stars the survey left in its emission tiles. The v2 packs
/// are clipped in the tile build (tools/skymap/dotclip.py); the app runs the same rule on the order-6 tiles it
/// fetches from the survey. Framework: "Build framework for option B" in the star removal review
/// (https://claude.ai/artifact/QXPoc9CLT13Fbhqiqv4ULL).
///
/// Per line, in rayleighs: for each pixel take the four neighbours at 1 and 2 pixels either side along each of four
/// directions (row, column, both diagonals) and the median of each set of four; `up` is the largest of the four
/// medians, `lo` the smallest. A pixel more than max(threshold, 3 % of |up|) above `up` becomes `up`; otherwise one
/// more than max(threshold, 3 % of |lo|) below `lo` becomes `lo`. Three passes. NaN is no data: never changed and
/// never a neighbour. Guarded pixels (small catalog objects) are never changed but still serve as neighbours. A lone
/// tile has no neighbours, so its edges are mirrored without repeating the edge pixel (numpy's "reflect").
public enum SpikeClip {
    /// Rayleighs. Hydrogen-alpha and sulfur 0.3, oxygen 0.1 (the review's thresholds).
    public static func threshold(_ line: EmissionLine) -> Float {
        line == .oxygen ? 0.1 : 0.3
    }

    public static let relative: Float = 0.03
    public static let reach = 2
    public static let passes = 3

    /// Clips a row-major plane (`width` × `height`) in place. `near` and `far` are the neighbour offsets (1 and 2
    /// for the dot clip; SpeckTone uses a ring further out); `clipLow` false leaves dips alone.
    public static func clip(_ values: inout [Float], width w: Int, height h: Int, threshold: Float,
                            guarded: [Bool]? = nil, passes: Int = SpikeClip.passes,
                            near: Int = 1, far: Int = reach, clipLow: Bool = true) {
        precondition(values.count == w * h && w > far && h > far && near >= 1 && far > near)
        var next = values
        for _ in 0..<passes {
            var changed = false
            values.withUnsafeBufferPointer { a in
                next.withUnsafeMutableBufferPointer { out in
                    for y in 0..<h {
                        for x in 0..<w {
                            let i = y * w + x
                            let v = a[i]
                            out[i] = v
                            guard v.isFinite, guarded?[i] != true else { continue }
                            guard let (up, lo) = medians(a, x: x, y: y, width: w, height: h, value: v,
                                                         threshold: threshold, near: near, far: far,
                                                         clipLow: clipLow) else { continue }
                            if v - up > max(threshold, relative * abs(up)) {
                                out[i] = up
                                changed = true
                            } else if clipLow, lo - v > max(threshold, relative * abs(lo)) {
                                out[i] = lo
                                changed = true
                            }
                        }
                    }
                }
            }
            swap(&values, &next)
            if !changed { break }
        }
    }

    /// Mirrored index (numpy "reflect": -1 → 1, n → n - 2).
    @inline(__always) static func reflect(_ i: Int, _ n: Int) -> Int {
        i < 0 ? -i : (i >= n ? 2 * n - 2 - i : i)
    }

    /// The largest and smallest of the four directional neighbour medians, or nil when the pixel cannot be clipped:
    /// no direction has data, or one median already lies within `threshold` of `value` (then `up` is at least
    /// value − threshold and `lo` at most value + threshold, so neither test can pass; this early exit gives the same
    /// result as the full rule and skips most pixels).
    @inline(__always)
    static func medians(_ a: UnsafeBufferPointer<Float>, x: Int, y: Int, width w: Int, height h: Int,
                        value v: Float, threshold: Float, near n: Int = 1, far f: Int = reach,
                        clipLow: Bool = true) -> (Float, Float)? {
        var up = -Float.infinity, lo = Float.infinity
        var any = false
        var canHigh = true, canLow = clipLow
        let inside = x >= f && y >= f && x < w - f && y < h - f
        for k in 0..<4 {
            let (dy, dx) = k == 0 ? (0, 1) : (k == 1 ? (1, 0) : (k == 2 ? (1, 1) : (1, -1)))
            var q0: Float, q1: Float, q2: Float, q3: Float
            if inside {
                q0 = a[(y - f * dy) * w + x - f * dx]
                q1 = a[(y - n * dy) * w + x - n * dx]
                q2 = a[(y + n * dy) * w + x + n * dx]
                q3 = a[(y + f * dy) * w + x + f * dx]
            } else {
                q0 = a[reflect(y - f * dy, h) * w + reflect(x - f * dx, w)]
                q1 = a[reflect(y - n * dy, h) * w + reflect(x - n * dx, w)]
                q2 = a[reflect(y + n * dy, h) * w + reflect(x + n * dx, w)]
                q3 = a[reflect(y + f * dy, h) * w + reflect(x + f * dx, w)]
            }
            guard let m = median4(q0, q1, q2, q3) else { continue }
            any = true
            up = max(up, m)
            lo = min(lo, m)
            if m >= v - threshold { canHigh = false }
            if m <= v + threshold { canLow = false }
            if !canHigh && !canLow { return nil }
        }
        return any ? (up, lo) : nil
    }

    /// Median of the finite values among four (two middle values averaged); nil when none is finite.
    @inline(__always) static func median4(_ a: Float, _ b: Float, _ c: Float, _ d: Float) -> Float? {
        if a.isFinite, b.isFinite, c.isFinite, d.isFinite {
            // Sorting network: the two middle values of four.
            let lo1 = min(a, b), hi1 = max(a, b), lo2 = min(c, d), hi2 = max(c, d)
            let second = max(lo1, lo2), third = min(hi1, hi2)
            return (second + third) * 0.5
        }
        var v: [Float] = []
        for x in [a, b, c, d] where x.isFinite { v.append(x) }
        v.sort()
        switch v.count {
        case 1: return v[0]
        case 2: return (v[0] + v[1]) * 0.5
        case 3: return v[1]
        default: return nil
        }
    }
}

/// Small catalog objects the dot clip leaves alone (the same rule as the pack build's guard list): longest size under
/// 1 arcminute, or a planetary nebula under 2. Each gets a disc 1.5 times its size across (radius 0.75 × size), at
/// least 30 arcseconds in radius; a pixel is guarded when its centre is inside a disc.
public struct ClipGuard: Sendable {
    public struct Disc: Sendable, Equatable {
        public var id: String
        public var centre: SkyVector
        public var radius: Double     // radians
    }

    public let discs: [Disc]

    public init(targets: [Target]) {
        discs = targets.filter { Self.isGuarded($0) }.map {
            Disc(id: $0.id, centre: SkyFrames.vector(ra: $0.raDeg, dec: $0.decDeg),
                 radius: Self.radiusArcsec(majorArcmin: $0.majArcmin) / 3600 * .pi / 180)
        }
    }

    public static func isGuarded(_ t: Target) -> Bool {
        t.majArcmin < 1 || (t.kind == .pn && t.majArcmin < 2)
    }

    public static func radiusArcsec(majorArcmin: Double) -> Double { max(0.75 * majorArcmin * 60, 30) }

    /// Discs that reach a tile.
    public func discs(for key: TileKey) -> [Disc] {
        let cap = HEALPix.cap(pixel: key.pixel, order: key.order)
        return discs.filter { cap.intersects(SkyCap(centre: $0.centre, radius: $0.radius)) }
    }

    /// Row-major mask of a tile's guarded pixels (array index = row × width + column in `orientation`), or nil if
    /// none is guarded. A disc whose centre lies on another base face than the tile is left out (rare: within a
    /// few arcminutes of a face edge).
    public func mask(for key: TileKey, orientation: TileOrientation = .pack) -> [Bool]? {
        let near = discs(for: key)
        guard !near.isEmpty else { return nil }
        let w = HiPS.tileWidth
        let order = key.order + HiPS.tileBits
        let nside = Double(HEALPix.nside(order))
        let (face, tx, ty) = HEALPix.faceXY(pixel: key.pixel, order: key.order)
        let x0 = Int(tx) * w, y0 = Int(ty) * w
        let pixelWidth = HEALPix.pixelWidth(order) * .pi / 180
        var out = [Bool](repeating: false, count: w * w)
        var any = false
        for d in near {
            let (gface, gx, gy) = HEALPix.faceXY(pixel: HEALPix.pixel(of: d.centre, order: order), order: order)
            guard gface == face else { continue }
            let lx = Int(gx) - x0, ly = Int(gy) - y0
            // Search box: twice the radius in mean pixel widths (HEALPix pixels are not square), plus two.
            let r = Int((d.radius / pixelWidth * 2).rounded(.up)) + 2
            let xa = max(0, lx - r), xb = min(w - 1, lx + r), ya = max(0, ly - r), yb = min(w - 1, ly + r)
            guard xa <= xb, ya <= yb else { continue }
            let cosR = cos(d.radius)
            for x in xa...xb {
                for y in ya...yb {
                    let v = HEALPix.vector(face: face, x: (Double(x0 + x) + 0.5) / nside, y: (Double(y0 + y) + 0.5) / nside)
                    guard v.dot(d.centre) >= cosR else { continue }
                    let (row, col) = orientation.rowCol(x: x, y: y, width: w)
                    out[row * w + col] = true
                    any = true
                }
            }
        }
        return any ? out : nil
    }
}

/// An order-6 survey tile through the dot clip: the survey's 8-bit codes for one line → rayleighs (lookup table) →
/// clip → pack curve codes. Pixels the clip leaves alone keep the plain remap, so switching the clip off and on
/// changes only the clipped pixels.
public enum SurveyTileClip {
    public static func codes(_ survey: [UInt8], line: EmissionLine, rayleigh table: [Double], remap: [UInt8],
                             curve: EmissionCurve, guarded: [Bool]?, width: Int = HiPS.tileWidth) -> [UInt8] {
        guard table.count == 256, remap.count == 256, survey.count == width * width else { return survey.map { remap[Int($0)] } }
        let f = table.map(Float.init)
        var values = survey.map { f[Int($0)] }
        let before = values
        SpikeClip.clip(&values, width: width, height: width, threshold: SpikeClip.threshold(line), guarded: guarded)
        var out = [UInt8](repeating: 0, count: survey.count)
        for i in 0..<survey.count {
            out[i] = values[i] == before[i] ? remap[Int(survey[i])] : curve.code(rayleighs: Double(values[i]), line)
        }
        return out
    }
}
