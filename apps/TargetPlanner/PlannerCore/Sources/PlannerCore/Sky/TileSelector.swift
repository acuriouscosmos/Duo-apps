import Foundation

/// Which tiles to draw for a view: the order where one survey pixel covers about 1.5 device pixels, and every
/// tile at that order whose bounding cap meets the view's cone, found by descending from the 12 base pixels.
public enum TileSelector {
    /// Survey pixel ÷ device pixel at the screen centre. 1.0 is full detail; 1.5 needs about half the tiles
    /// with no visible loss on a survey whose real resolution is 10″ (framework). Tuned on the Duo in Phase C.
    public static let pixelRule = 1.5
    /// Order 0 tiles are 58° wide, too coarse for one 16 × 16 mesh; the whole sky draws from order 1.
    public static let minimumOrder = 1

    /// The tile order for this view, clamped to what the data has.
    public static func order(for view: ViewState, devicePixelsPerPoint: Double, maxOrder: Int,
                             minOrder: Int = minimumOrder) -> Int {
        let devicePixel = view.degreesPerPoint / devicePixelsPerPoint
        var k = minOrder
        while k < maxOrder, HEALPix.pixelWidth(k + HiPS.tileBits) > pixelRule * devicePixel { k += 1 }
        return max(minOrder, min(maxOrder, k))
    }

    /// Tiles at `order` that may show in `view`, nearest the centre first (the load order).
    public static func visible(_ view: ViewState, order: Int, layer: SkyLayer = .emission,
                               covered: ((TileKey) -> Bool)? = nil) -> [TileKey] {
        let cone = view.cone
        var out: [(TileKey, Double)] = []
        func descend(_ key: TileKey) {
            let cap = HEALPix.cap(pixel: key.pixel, order: key.order)
            guard cap.intersects(cone) else { return }
            if let covered, !covered(key) { return }
            if key.order == order {
                out.append((key, cone.angle(to: cap.centre)))
            } else {
                key.children.forEach(descend)
            }
        }
        for p in 0..<12 { descend(TileKey(layer, order: 0, pixel: Int64(p))) }
        return out.sorted { $0.1 < $1.1 }.map(\.0)
    }

    /// What to draw for `key` while it is not loaded: the deepest loaded ancestor and where `key` sits in its
    /// texture. Nil when no ancestor is loaded either.
    public static func fallback(for key: TileKey, orientation: TileOrientation,
                                isLoaded: (TileKey) -> Bool) -> (tile: TileKey, rect: TextureRect)? {
        var o = key.order - 1
        while o >= 0 {
            let a = key.ancestor(at: o)
            if isLoaded(a) { return (a, HiPS.rect(of: key, in: a, orientation: orientation)) }
            o -= 1
        }
        return nil
    }
}
