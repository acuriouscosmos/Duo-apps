import Foundation

/// Fills the strips where AKARI's far-infrared survey has no data (Jake, 2026-12-21: dark straight bands through
/// Elnath with Dust survey AKARI). The strips are in CDS's own tiles, along the satellite's scans; 0.24% of the sky,
/// crowded toward the ecliptic. Each AKARI tile is repaired once, when it loads, before it becomes a texture; a tile
/// with nothing to repair is left byte for byte as it is. Framework: https://claude.ai/artifact/XMSgd7y9NnDpEWsFY6FAzv
/// ("Dust layer gaps: cause and build framework"); reference tools/skymap/dust_gap_fill.py (fixture
/// Fixtures/sky/dust-gap-fill.json).
///
/// 1. Gap: no 90 micrometre band (green under 8): black, or a thin red fringe. Strips that miss both red and blue
///    beside a present green are gaps too: their green runs about 11% low (median over the Elnath tiles), so it can't
///    carry the strip. Grown 6 pixels to take in the JPEG's smeared edge.
/// 2. Partly missing: green present, red or blue under 8, grown 6 pixels. Repaired from AKARI itself: the bands
///    there times the local ratio (brightness / those bands) of whole pixels, in widening windows; green alone where
///    the other band is under half what green predicts (smeared beside a strip). Never lowered.
/// 3. Gap pixels take Planck's dust strength (order 3, through the Planck stretch, blurred by half a Planck pixel)
///    plus the local AKARI-minus-Planck difference measured on whole pixels within 48 pixels, written back as a grey
///    pixel whose brightness gives that strength through the AKARI stretch. The shader is unchanged.
public enum DustGapFill {
    /// A band byte under this is missing.
    public static let missingBelow: UInt8 = 8
    /// Margins in city-block pixels (framework 4 for gaps; 6 leaves no bright fringe outside the strip on the Elnath
    /// tiles, 4 left one of +0.013 in dust strength).
    public static let gapGrow = 6
    public static let partialGrow = 6
    /// Whole pixels this close to a gap set its level.
    public static let ringWidth = 48
    /// Box half-widths tried in turn, and the share of the box that must hold usable pixels.
    public static let ratioWindows = [8, 32, 128]
    public static let ratioCover = 0.15
    public static let levelWindows = [16, 64, 256]
    public static let levelCover = 0.08
    /// A second band under this share of what green predicts is treated as smeared (see the partial repair).
    public static let attenuated = 0.5
    /// Planck's tiles used for every fill: order 3, 256-pixel tiles (pixels at order 11, 1.7′).
    public static let planckOrder = 3
    public static let planckBits = 8

    /// Brightness of a colour tile pixel, as the shader weighs it (ImageDisplay.dustWeights).
    @inline(__always)
    public static func brightness(_ r: UInt8, _ g: UInt8, _ b: UInt8) -> Double {
        let w = ImageDisplay.dustWeights
        return Double(r) / 255 * w.x + Double(g) / 255 * w.y + Double(b) / 255 * w.z
    }

    /// Dust strength 0…1 for a brightness through a stretch, and back.
    @inline(__always)
    static func strength(_ l: Double, _ s: ImageDisplay.DustStretch) -> Double {
        pow(min(1, max(0, (l - s.black) / (s.white - s.black))), s.gamma)
    }

    @inline(__always)
    static func brightness(strength a: Double, _ s: ImageDisplay.DustStretch) -> Double {
        s.black + (s.white - s.black) * pow(a, 1 / s.gamma)
    }

    /// What one tile needs: its masks. `partial` is 0 (none), 1 (red missing) or 2 (blue missing).
    public struct Plan: Sendable {
        public let width: Int
        public let gap: [Bool]
        public let partial: [UInt8]
        /// Whole pixels within `ringWidth` of a gap (their Planck sets the level).
        public let ring: [Bool]
        public let gapCount: Int
        public let partialCount: Int

        public var hasGaps: Bool { gapCount > 0 }

        /// Pixels whose Planck value the fill reads: gap and ring, row-major indices.
        public var planckPixels: [Int] { (0..<gap.count).filter { gap[$0] || ring[$0] } }
    }

    /// What a fill did.
    public struct Report: Sendable, Equatable {
        public var gapPixels = 0
        /// Gap pixels given a Planck value.
        public var filled = 0
        /// Partly missing pixels raised from their own bands.
        public var repaired = 0

        /// Every gap pixel was filled (false when Planck was not to hand: load the tile again later).
        public var complete: Bool { filled == gapPixels }
    }

    /// A quick look: does this RGBA tile have any pixel the fill would touch? Runs on every AKARI tile.
    public static func needsRepair(_ rgba: [UInt8]) -> Bool {
        var i = 0
        while i + 3 < rgba.count {
            let g = rgba[i + 1]
            if g < missingBelow || rgba[i] < missingBelow || rgba[i + 2] < missingBelow { return true }
            i += 4
        }
        return false
    }

    /// The masks for an RGBA tile (4 bytes a pixel, row-major), or nil when there is nothing to repair.
    public static func plan(_ rgba: [UInt8], width w: Int) -> Plan? {
        let n = w * w
        guard rgba.count >= 4 * n, needsRepair(rgba) else { return nil }
        var noGreen = [Bool](repeating: false, count: n)
        var noRed = [Bool](repeating: false, count: n)
        var noBlue = [Bool](repeating: false, count: n)
        for i in 0..<n {
            let r = rgba[4 * i], g = rgba[4 * i + 1], b = rgba[4 * i + 2]
            if g < missingBelow {
                noGreen[i] = true
            } else {
                noRed[i] = r < missingBelow
                noBlue[i] = b < missingBelow
            }
        }
        var gap = dilate(noGreen, width: w, by: gapGrow)
        let red = dilate(noRed, width: w, by: partialGrow)
        let blue = dilate(noBlue, width: w, by: partialGrow)
        var partial = [UInt8](repeating: 0, count: n)
        var gapCount = 0, partialCount = 0
        for i in 0..<n {
            if !gap[i] {
                if red[i] && blue[i] {
                    gap[i] = true
                } else if red[i] {
                    partial[i] = 1
                } else if blue[i] {
                    partial[i] = 2
                }
            }
            if gap[i] { gapCount += 1 } else if partial[i] != 0 { partialCount += 1 }
        }
        guard gapCount + partialCount > 0 else { return nil }
        var ring = [Bool](repeating: false, count: n)
        if gapCount > 0 {
            let near = dilate(gap, width: w, by: ringWidth)
            for i in 0..<n where near[i] && !gap[i] && partial[i] == 0 { ring[i] = true }
        }
        return Plan(width: w, gap: gap, partial: partial, ring: ring, gapCount: gapCount, partialCount: partialCount)
    }

    /// Repairs `rgba` in place. `planck` holds Planck's brightness (0…1) per pixel, NaN where it has none; nil when
    /// Planck is not to hand (the partial repair still runs; gaps stay). `planckPixelWidth`: how many tile pixels one
    /// Planck pixel spans (`planckPixelWidth(order:tileBits:)`). Whole pixels are never touched.
    @discardableResult
    public static func fill(_ rgba: inout [UInt8], plan: Plan, planck: [Double]?, planckPixelWidth: Double) -> Report {
        let w = plan.width, n = w * w
        var report = Report()
        report.gapPixels = plan.gapCount
        var l = [Double](repeating: 0, count: n)
        for i in 0..<n { l[i] = brightness(rgba[4 * i], rgba[4 * i + 1], rgba[4 * i + 2]) }
        var out = l
        var write = [Bool](repeating: false, count: n)
        let valid = (0..<n).map { !plan.gap[$0] && plan.partial[$0] == 0 }
        let wt = ImageDisplay.dustWeights

        // Partly missing strips: the bands there × the local ratio of whole pixels.
        if plan.partialCount > 0 {
            let lSum = BoxSums(width: w) { valid[$0] ? l[$0] : 0 }
            let count = BoxSums(width: w) { valid[$0] ? 1 : 0 }
            for kind in [UInt8(1), 2] {
                guard plan.partial.contains(kind) else { continue }
                func present(_ i: Int) -> Double {
                    let r = Double(rgba[4 * i]) / 255, g = Double(rgba[4 * i + 1]) / 255, b = Double(rgba[4 * i + 2]) / 255
                    return kind == 1 ? wt.y * g + wt.z * b : wt.x * r + wt.y * g
                }
                // The second band there beside green (blue when red is missing, red when blue is), 0…1.
                func other(_ i: Int) -> Double { Double(rgba[4 * i + (kind == 1 ? 2 : 0)]) / 255 }
                func greenOnly(_ i: Int) -> Double { wt.y * Double(rgba[4 * i + 1]) / 255 }
                let pSum = BoxSums(width: w) { valid[$0] ? present($0) : 0 }
                let gSum = BoxSums(width: w) { valid[$0] ? greenOnly($0) : 0 }
                let oSum = BoxSums(width: w) { valid[$0] ? other($0) : 0 }
                for i in 0..<n where plan.partial[i] == kind {
                    let row = i / w, col = i % w
                    for rad in ratioWindows {
                        let k = Double((2 * rad + 1) * (2 * rad + 1))
                        let d = pSum.sum(row: row, col: col, radius: rad)
                        let dg = gSum.sum(row: row, col: col, radius: rad)
                        guard count.sum(row: row, col: col, radius: rad) / k > ratioCover, d > 0, dg > 0 else { continue }
                        let lBox = lSum.sum(row: row, col: col, radius: rad)
                        // Beside a strip the second band can be there but faint (smeared toward the gap): under
                        // `attenuated` of what green predicts from whole pixels nearby, green alone carries the pixel.
                        let expect = oSum.sum(row: row, col: col, radius: rad) / dg
                        let faint = other(i) < attenuated * expect * greenOnly(i)
                        let v = faint ? greenOnly(i) * (lBox / dg) : present(i) * (lBox / d)
                        if v > l[i] {
                            out[i] = v
                            write[i] = true
                            report.repaired += 1
                        }
                        break
                    }
                }
            }
        }

        // Gaps from Planck, matched to AKARI's level around them.
        if plan.gapCount > 0, let planck, planck.count == n {
            let ps = ImageDisplay.dust, ak = ImageDisplay.akariDust
            var have = [Double](repeating: 0, count: n)
            var apl = [Double](repeating: 0, count: n)
            for i in 0..<n where (plan.gap[i] || plan.ring[i]) && planck[i].isFinite {
                have[i] = 1
                apl[i] = strength(planck[i], ps)
            }
            let sigma = planckPixelWidth / 2
            let num = gaussian(apl, width: w, sigma: sigma)
            let den = gaussian(have, width: w, sigma: sigma)
            var smooth = [Double](repeating: 0, count: n)
            for i in 0..<n { smooth[i] = num[i] / max(den[i], 1e-6) }
            var diff = [Double](repeating: 0, count: n)
            var used = [Bool](repeating: false, count: n)
            var total = 0.0, totalCount = 0
            for i in 0..<n where plan.ring[i] && have[i] > 0 {
                diff[i] = strength(out[i], ak) - smooth[i]
                used[i] = true
                total += diff[i]
                totalCount += 1
            }
            let fallback = totalCount > 0 ? total / Double(totalCount) : 0
            let dSum = BoxSums(width: w) { diff[$0] }
            let uSum = BoxSums(width: w) { used[$0] ? 1 : 0 }
            for i in 0..<n where plan.gap[i] && have[i] > 0 {
                let row = i / w, col = i % w
                var offset = fallback
                for rad in levelWindows {
                    let k = Double((2 * rad + 1) * (2 * rad + 1))
                    let c = uSum.sum(row: row, col: col, radius: rad)
                    guard c / k > levelCover else { continue }
                    offset = dSum.sum(row: row, col: col, radius: rad) / c
                    break
                }
                let a = smooth[i] + offset
                out[i] = a <= 0 ? 0 : brightness(strength: min(1, a), ak)
                write[i] = true
                report.filled += 1
            }
        }

        for i in 0..<n where write[i] {
            let v = UInt8(min(255, max(0, (min(1, max(0, out[i])) * 255 + 0.5).rounded(.down))))
            rgba[4 * i] = v
            rgba[4 * i + 1] = v
            rgba[4 * i + 2] = v
        }
        return report
    }

    /// Tile pixels per Planck pixel for a tile of `order` with `tileBits` (4 for AKARI at order 4).
    public static func planckPixelWidth(order: Int, tileBits: Int = HiPS.tileBits) -> Double {
        pow(2, Double(order + tileBits - planckOrder - planckBits))
    }

    // MARK: Planck lookup

    /// Where each gap and ring pixel of an AKARI tile falls in Planck's order-3 tiles (galactic frame).
    public struct PlanckLookup: Sendable {
        public let width: Int
        public let pixels: [Int]
        public let tiles: [Int64]
        /// row × 256 + column in that Planck tile.
        public let offsets: [Int32]

        /// The Planck order-3 tiles the fill needs, sorted.
        public var neededTiles: [Int64] { Array(Set(tiles)).sorted() }

        /// Planck brightness per tile pixel (NaN where none) from decoded Planck tiles (RGBA, 256 × 256).
        public func brightness(from planckTiles: [Int64: [UInt8]]) -> [Double] {
            var out = [Double](repeating: .nan, count: width * width)
            for (k, i) in pixels.enumerated() {
                guard let t = planckTiles[tiles[k]] else { continue }
                let o = 4 * Int(offsets[k])
                guard o + 2 < t.count else { continue }
                out[i] = DustGapFill.brightness(t[o], t[o + 1], t[o + 2])
            }
            return out
        }
    }

    /// The J2000 direction of the centre of pixel (row, col) of tile `key`.
    public static func direction(key: TileKey, row: Int, col: Int, tileBits: Int = HiPS.tileBits,
                                 orientation: TileOrientation = .pack) -> SkyVector {
        let (x, y) = orientation.subPixel(row: row, col: col, width: 1 << tileBits)
        let inner = HEALPix.interleave(x: Int64(x), y: Int64(y))
        return HEALPix.vector(pixel: key.pixel << (2 * Int64(tileBits)) | inner, order: key.order + tileBits)
    }

    /// The Planck tile and pixel (row × 256 + column) holding a J2000 direction.
    public static func planckPixel(_ v: SkyVector) -> (tile: Int64, offset: Int32) {
        let g = ImageSurvey.planckDust.toSurvey * v
        let p = HEALPix.pixel(of: g, order: planckOrder + planckBits)
        let width = 1 << planckBits
        let (x, y) = HEALPix.deinterleave(p & Int64(width * width - 1))
        let rc = ImageSurvey.planckDust.orientation.rowCol(x: Int(x), y: Int(y), width: width)
        return (p >> (2 * Int64(planckBits)), Int32(rc.row * width + rc.col))
    }

    public static func planckLookup(_ plan: Plan, key: TileKey, tileBits: Int = HiPS.tileBits,
                                    orientation: TileOrientation = .pack) -> PlanckLookup {
        let pixels = plan.planckPixels
        var tiles = [Int64](repeating: 0, count: pixels.count)
        var offsets = [Int32](repeating: 0, count: pixels.count)
        for (k, i) in pixels.enumerated() {
            let v = direction(key: key, row: i / plan.width, col: i % plan.width, tileBits: tileBits,
                              orientation: orientation)
            (tiles[k], offsets[k]) = planckPixel(v)
        }
        return PlanckLookup(width: plan.width, pixels: pixels, tiles: tiles, offsets: offsets)
    }

    // MARK: Arithmetic

    /// Grows a mask by `steps` pixels in city-block distance (scipy binary_dilation with the cross, iterated).
    static func dilate(_ mask: [Bool], width w: Int, by steps: Int) -> [Bool] {
        let n = w * w
        let far = Int32.max / 2
        var d = mask.map { $0 ? Int32(0) : far }
        for row in 0..<w {
            for col in 0..<w {
                let i = row * w + col
                if row > 0 { d[i] = min(d[i], d[i - w] + 1) }
                if col > 0 { d[i] = min(d[i], d[i - 1] + 1) }
            }
        }
        for row in stride(from: w - 1, through: 0, by: -1) {
            for col in stride(from: w - 1, through: 0, by: -1) {
                let i = row * w + col
                if row < w - 1 { d[i] = min(d[i], d[i + w] + 1) }
                if col < w - 1 { d[i] = min(d[i], d[i + 1] + 1) }
            }
        }
        var out = [Bool](repeating: false, count: n)
        for i in 0..<n where d[i] <= Int32(steps) { out[i] = true }
        return out
    }

    /// Gaussian blur, rows then columns, truncated at 4σ, mirrored at the edges (scipy gaussian_filter's default).
    static func gaussian(_ v: [Double], width w: Int, sigma: Double) -> [Double] {
        guard sigma > 0 else { return v }
        let radius = Int(4 * sigma + 0.5)
        var kernel = (-radius...radius).map { exp(-0.5 * Double($0 * $0) / (sigma * sigma)) }
        let s = kernel.reduce(0, +)
        kernel = kernel.map { $0 / s }
        func reflect(_ i: Int) -> Int {
            var i = i
            while i < 0 || i >= w { i = i < 0 ? -i - 1 : 2 * w - 1 - i }
            return i
        }
        // Down the columns (axis 0) first, then along the rows, as scipy does.
        var a = [Double](repeating: 0, count: w * w)
        for row in 0..<w {
            for (k, kv) in kernel.enumerated() {
                let src = reflect(row + k - radius) * w
                let dst = row * w
                for col in 0..<w { a[dst + col] += kv * v[src + col] }
            }
        }
        var b = [Double](repeating: 0, count: w * w)
        for row in 0..<w {
            let base = row * w
            for col in 0..<w {
                var acc = 0.0
                for (k, kv) in kernel.enumerated() { acc += kv * a[base + reflect(col + k - radius)] }
                b[base + col] = acc
            }
        }
        return b
    }
}

/// Sums over square boxes clipped to the tile, from a summed-area table (box of half-width r around a pixel).
struct BoxSums {
    let width: Int
    private let table: [Double]

    init(width w: Int, _ value: (Int) -> Double) {
        width = w
        var t = [Double](repeating: 0, count: (w + 1) * (w + 1))
        for row in 0..<w {
            var acc = 0.0
            for col in 0..<w {
                acc += value(row * w + col)
                t[(row + 1) * (w + 1) + col + 1] = t[row * (w + 1) + col + 1] + acc
            }
        }
        table = t
    }

    func sum(row: Int, col: Int, radius r: Int) -> Double {
        let r0 = max(0, row - r), r1 = min(width, row + r + 1)
        let c0 = max(0, col - r), c1 = min(width, col + r + 1)
        let s = width + 1
        return table[r1 * s + c1] - table[r0 * s + c1] - table[r1 * s + c0] + table[r0 * s + c0]
    }
}

extension TileOrientation {
    /// The nested sub-pixel (x, y) drawn at (row, col): the inverse of `rowCol`.
    public func subPixel(row: Int, col: Int, width: Int = HiPS.tileWidth) -> (x: Int, y: Int) {
        var row = row, col = col
        if flipRows { row = width - 1 - row }
        if flipColumns { col = width - 1 - col }
        return swap ? (row, col) : (col, row)
    }
}
