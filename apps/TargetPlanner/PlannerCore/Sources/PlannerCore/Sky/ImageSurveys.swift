import Foundation

/// The colour surveys drawn under the emission layer (sky map Phase E): a photo (DSS2 or Pan-STARRS colour) and
/// Planck dust, fetched on demand from CDS as JPEG HiPS tiles and kept in the on-demand cache. Properties from
/// Phase A's probe (tools/skymap/out/ONDEMAND.md).
public struct ImageSurvey: Sendable, Equatable {
    public var layer: SkyLayer
    /// Short name for the panel and the credits.
    public var name: String
    /// HiPS roots, first choice first (CDS, then its mirror). Same paths on each.
    public var hosts: [String]
    /// Tile width in pixels (a power of two) and its bits.
    public var tileBits: Int
    /// Orders drawn. Order 0 tiles are too coarse for one mesh; the deepest is the survey's or less.
    public var minOrder: Int
    public var maxOrder: Int
    /// The frame the survey's HEALPix grid lives in.
    public var frame: SkyFrame
    /// Declination below which the survey has no data (Pan-STARRS stops at −30°), so tiles there are not asked for.
    public var southLimit: Double?

    public var tileWidth: Int { 1 << tileBits }
    /// Pixel order in the JPEG tiles: the HiPS convention CDS's tiles share with the emission survey's PNG tiles
    /// (measured in Phase A on the latter; checked for these on the simulator, stars on stars).
    public var orientation: TileOrientation { .pack }

    public static let dss2 = ImageSurvey(
        layer: .dss2, name: "DSS2 colour",
        hosts: ["https://alasky.cds.unistra.fr/DSS/DSSColor", "https://alaskybis.cds.unistra.fr/DSS/DSSColor"],
        tileBits: 9, minOrder: 1, maxOrder: 9, frame: .equatorial, southLimit: nil)

    public static let panSTARRS = ImageSurvey(
        layer: .panSTARRS, name: "Pan-STARRS colour",
        hosts: ["https://alasky.cds.unistra.fr/Pan-STARRS/DR1/color-z-zg-g",
                "https://alaskybis.cds.unistra.fr/Pan-STARRS/DR1/color-z-zg-g"],
        tileBits: 9, minOrder: 1, maxOrder: 11, frame: .equatorial, southLimit: -30)

    /// Planck HFI 353, 545 and 857 GHz in colour: thermal dust. Its 5′ beam is fully sampled at order 2 with
    /// 256-pixel tiles (framework, finding 10), so orders 1–2 only: 240 tiles, a few megabytes for the whole sky.
    public static let planckDust = ImageSurvey(
        layer: .dust, name: "Planck dust",
        hosts: ["https://alasky.cds.unistra.fr/PLANCK/R2/HFI_Color_353_545_857",
                "https://alaskybis.cds.unistra.fr/PLANCK/R2/HFI_Color_353_545_857"],
        tileBits: 8, minOrder: 1, maxOrder: 2, frame: .galactic, southLimit: nil)

    public func url(_ key: TileKey, host: Int = 0) -> URL {
        let base = hosts[min(max(host, 0), hosts.count - 1)]
        return URL(string: base + "/" + HiPS.path(order: key.order, pixel: key.pixel, ext: "jpg"))!
    }

    /// File name in the on-demand cache (shared with the emission survey's order-6 tiles).
    public func cacheName(_ key: TileKey) -> String { "\(layer.rawValue)-o\(key.order)-\(key.pixel).jpg" }

    /// J2000 → the survey's frame, and back.
    public var toSurvey: SkyMatrix { frame.fromJ2000 }
    public var toJ2000: SkyMatrix { frame.toJ2000 }

    /// False for a tile wholly south of the survey's limit (never asked for; its area stays dark).
    public func covers(_ key: TileKey) -> Bool {
        guard let limit = southLimit else { return true }
        let cap = HEALPix.cap(pixel: key.pixel, order: key.order)
        let centre = toJ2000 * cap.centre
        let dec = asin(max(-1, min(1, centre.z))) * AstroMath.r2d
        return dec + cap.radius * AstroMath.r2d >= limit
    }

    /// Every tile of the whole sky at the drawn orders (the dust layer fetches these once, framework).
    public var wholeSky: [TileKey] {
        (minOrder...maxOrder).flatMap { o in
            (0..<(12 * Int64(1) << (2 * o))).map { TileKey(layer, order: o, pixel: $0) }
        }
    }
}

/// The frame a HiPS grid lives in.
public enum SkyFrame: String, Sendable, Codable {
    case equatorial, galactic

    public var toJ2000: SkyMatrix {
        switch self {
        case .equatorial: .identity
        case .galactic: SkyFrames.galacticToJ2000
        }
    }

    public var fromJ2000: SkyMatrix { toJ2000.transposed }
}

/// Layers, Photo: none, or one of the two colour surveys (DSS2 the default when switched on, decision 2).
public enum PhotoLayer: String, Sendable, Codable, CaseIterable {
    case none, dss2, panSTARRS

    public var survey: ImageSurvey? {
        switch self {
        case .none: nil
        case .dss2: .dss2
        case .panSTARRS: .panSTARRS
        }
    }

    public var label: String {
        switch self {
        case .none: "None"
        case .dss2: "DSS2 colour"
        case .panSTARRS: "Pan-STARRS colour"
        }
    }
}

/// How the photo and dust layers draw (framework "Passes"): the photo at its opacity, dust as a tinted glow from
/// the Planck colour's brightness through its own stretch, emission lightening what is below. The shader does the
/// same arithmetic; this is its tested twin.
public enum ImageDisplay {
    public static let defaultPhotoOpacity = 0.8
    public static let defaultDustOpacity = 0.7

    /// Dust stretch on the tile's brightness (0…1): black and white points and a gamma under 1 to lift faint
    /// cirrus (the Polaris Flare) while the galactic plane saturates.
    public struct DustStretch: Sendable, Equatable {
        public var black: Double
        public var white: Double
        public var gamma: Double
    }

    public static let dust = DustStretch(black: 0.06, white: 0.75, gamma: 0.7)
    /// Warm brown, so dust reads apart from hydrogen-alpha red and oxygen blue-green.
    public static let dustTint = SIMD3<Double>(0.85, 0.6, 0.38)
    /// Brightness weights for the Planck colour tile.
    public static let dustWeights = SIMD3<Double>(0.3, 0.5, 0.2)

    /// Dust strength 0…1 for a tile colour.
    public static func dustValue(_ rgb: SIMD3<Double>, stretch s: DustStretch = dust) -> Double {
        let l = (rgb * dustWeights).sum()
        let x = min(1, max(0, (l - s.black) / (s.white - s.black)))
        return pow(x, s.gamma)
    }

    /// The dust pass's premultiplied colour and coverage over what is below.
    public static func dustColour(_ rgb: SIMD3<Double>, opacity: Double) -> (rgb: SIMD3<Double>, alpha: Double) {
        let a = dustValue(rgb) * min(1, max(0, opacity))
        return (dustTint * a, a)
    }
}
