import Foundation

/// How a tile's 512 × 512 pixel array relates to the nested sub-index (hips.tile_rc in tools/skydata/hips.py):
/// the sub-pixel (x, y) lands at (row, col) = (x, y), or (y, x) when `swap`, then columns and rows may flip.
/// Packs and the survey's 8-bit PNG tiles share one orientation: swap, no flips (Phase A, ENCODING.md).
public struct TileOrientation: Sendable, Equatable, Codable {
    public var swap: Bool
    public var flipColumns: Bool
    public var flipRows: Bool

    public init(swap: Bool, flipColumns: Bool, flipRows: Bool) {
        self.swap = swap
        self.flipColumns = flipColumns
        self.flipRows = flipRows
    }

    /// From the manifest's `tile_orientation` triple.
    public init?(_ triple: [Bool]) {
        guard triple.count == 3 else { return nil }
        self.init(swap: triple[0], flipColumns: triple[1], flipRows: triple[2])
    }

    public static let pack = TileOrientation(swap: true, flipColumns: false, flipRows: false)

    public func rowCol(x: Int, y: Int, width: Int = HiPS.tileWidth) -> (row: Int, col: Int) {
        var (col, row) = swap ? (y, x) : (x, y)
        if flipColumns { col = width - 1 - col }
        if flipRows { row = width - 1 - row }
        return (row, col)
    }

    /// Texture coordinate (u across columns, v down rows, both 0...1) of tile-local position (x, y) in 0...1.
    public func texture(x: Double, y: Double) -> SIMD2<Double> {
        var (u, v) = swap ? (y, x) : (x, y)
        if flipColumns { u = 1 - u }
        if flipRows { v = 1 - v }
        return SIMD2(u, v)
    }
}

/// Map layers: the emission packs and survey, and the colour surveys under them (Phase E, ImageSurvey).
public enum SkyLayer: String, Sendable, Codable, CaseIterable {
    case emission
    case dss2, panSTARRS, dust, akari, nsnsColour
}

/// One HiPS tile: `pixel` is the HEALPix nested pixel at `order` (the tile's sub-pixels are at order + 9).
public struct TileKey: Hashable, Sendable, Comparable, CustomStringConvertible {
    public var layer: SkyLayer
    public var order: Int
    public var pixel: Int64

    public init(_ layer: SkyLayer = .emission, order: Int, pixel: Int64) {
        self.layer = layer
        self.order = order
        self.pixel = pixel
    }

    public var parent: TileKey? { order > 0 ? TileKey(layer, order: order - 1, pixel: pixel >> 2) : nil }

    public var children: [TileKey] { HEALPix.children(pixel).map { TileKey(layer, order: order + 1, pixel: $0) } }

    /// The ancestor at a lower order (self at the same order).
    public func ancestor(at o: Int) -> TileKey {
        precondition(o <= order)
        return TileKey(layer, order: o, pixel: pixel >> (2 * (order - o)))
    }

    public var description: String { "\(order)/\(pixel)" }

    public static func < (a: TileKey, b: TileKey) -> Bool { (a.order, a.pixel) < (b.order, b.pixel) }
}

/// Where a tile's own texture coordinates land in an ancestor's texture: uv_ancestor = (offset + uv) × scale.
public struct TextureRect: Sendable, Equatable {
    public var offset: SIMD2<Double>
    public var scale: Double

    public static let whole = TextureRect(offset: .zero, scale: 1)

    public func apply(_ uv: SIMD2<Double>) -> SIMD2<Double> { (offset + uv) * scale }
}

public enum HiPS {
    public static let tileWidth = 512
    public static let tileBits = 9

    /// The tile, and the sub-pixel (x, y) inside it, holding a direction.
    public static func locate(_ v: SkyVector, order: Int, layer: SkyLayer = .emission) -> (tile: TileKey, x: Int, y: Int) {
        let p = HEALPix.pixel(of: v, order: order + tileBits)
        let inner = p & Int64(tileWidth * tileWidth - 1)
        let (x, y) = HEALPix.deinterleave(inner)
        return (TileKey(layer, order: order, pixel: p >> (2 * tileBits)), Int(x), Int(y))
    }

    /// Survey path for a tile: Norder3/Dir0/Npix123.png.
    public static func path(order: Int, pixel: Int64, ext: String) -> String {
        "Norder\(order)/Dir\((pixel / 10_000) * 10_000)/Npix\(pixel).\(ext)"
    }

    /// Where `key` sits inside `ancestor`'s texture, for drawing a parent while the tile itself loads.
    public static func rect(of key: TileKey, in ancestor: TileKey, orientation: TileOrientation) -> TextureRect {
        let d = key.order - ancestor.order
        guard d > 0 else { return .whole }
        let n = Int64(1) << d
        let (cx, cy) = HEALPix.deinterleave(key.pixel & (n * n - 1))
        // Tile-local x, y in the ancestor = (c + local) / n; orientation swaps and flips each axis.
        var (cu, cv) = orientation.swap ? (cy, cx) : (cx, cy)
        if orientation.flipColumns { cu = n - 1 - cu }
        if orientation.flipRows { cv = n - 1 - cv }
        return TextureRect(offset: SIMD2(Double(cu), Double(cv)), scale: 1 / Double(n))
    }
}
