import Foundation

/// Order-6 emission tiles straight from the survey (Phase C): the survey's own 8-bit PNG tiles, one per line,
/// in the same pixel orientation as the packs (ENCODING.md "Format facts").
public enum SurveyTiles {
    /// The only order fetched on demand; orders 0–5 come from packs.
    public static let order = 6
    /// GAVO first, simg.de as the fallback (tools/skymap/build_packs.py HOSTS).
    public static let hosts = ["https://dc.g-vo.org/nsns/q/{name}/hips", "https://www.simg.de/nebulae3/dr0_2/{name}"]

    /// The survey's 8-bit tile set for a line: halpha8, oiii8, sii8.
    public static func name(_ line: EmissionLine) -> String { line.packKey + "8" }

    public static func url(_ line: EmissionLine, pixel: Int64, host: Int = 0) -> URL {
        let base = hosts[min(max(host, 0), hosts.count - 1)].replacingOccurrences(of: "{name}", with: name(line))
        return URL(string: base + "/" + HiPS.path(order: order, pixel: pixel, ext: "png"))!
    }

    /// File name in the cache folder.
    public static func cacheName(_ line: EmissionLine, pixel: Int64) -> String {
        "nsns-o\(order)-\(line.packKey)-\(pixel).png"
    }
}

/// Rayleighs per code of the survey's 8-bit tiles (Phase A measured them against the FITS tiles; bundled as
/// sky-survey-lut.json). Survey codes are mapped onto the pack curve once per line, so the shader treats survey
/// tiles and pack tiles alike.
public struct SurveyLUT: Sendable, Equatable, Decodable {
    public var rayleigh: [String: [Double]]

    public init(rayleigh: [String: [Double]]) {
        self.rayleigh = rayleigh
    }

    /// Survey code → pack code for one line (256 entries). Code 0 holds faint real data in the survey's tiles
    /// (the table was measured on finite pixels only), so it maps through the table like any other code.
    public func remap(_ line: EmissionLine, to curve: EmissionCurve) -> [UInt8] {
        guard let table = rayleigh[line.packKey], table.count == 256 else { return Array(repeating: 0, count: 256) }
        return table.map { curve.code(rayleighs: $0, line) }
    }
}

/// Line switches, palette and Brightness (framework "Palette"): the palette is a matrix, not a mode. Each line
/// that is on adds its colour; a line that is off adds nothing.
public enum EmissionDisplay {
    public struct Stretch: Sendable, Equatable {
        public var black: Double
        public var white: Double
        public var soft: Double
    }

    /// Display stretch in rayleighs at the middle of the Brightness slider (tuned on the base pack in Phase B).
    public static let base: [EmissionLine: Stretch] = [
        .hydrogen: Stretch(black: 2, white: 800, soft: 8),
        .oxygen: Stretch(black: 0.5, white: 80, soft: 3),
        .sulfur: Stretch(black: 0.5, white: 80, soft: 3),
    ]

    public static let defaultBrightness = 0.5

    /// Gain for a Brightness from 0 to 1: a quarter at 0, one at the middle, four at 1.
    public static func gain(_ brightness: Double) -> Double {
        pow(4, 2 * (min(1, max(0, brightness)) - 0.5))
    }

    /// One slider sets the black point and gain for all lines: white point and softening divide by the gain,
    /// the black point by its square root (so faint signal lifts without the background flooding).
    public static func stretch(_ line: EmissionLine, brightness: Double) -> Stretch {
        let b = base[line] ?? Stretch(black: 0.5, white: 80, soft: 3)
        let g = gain(brightness)
        return Stretch(black: b.black / g.squareRoot(), white: b.white / g, soft: b.soft / g)
    }

    /// The colour each line adds (red, green, blue), for the lines that are on.
    /// Hydrogen-alpha and oxygen: HOO (hydrogen-alpha red, oxygen green and blue). All three: SHO (sulfur red,
    /// hydrogen-alpha green, oxygen blue). Sulfur with one other: sulfur red, the other as in SHO for
    /// hydrogen-alpha (green) or as in HOO for oxygen (green and blue). One line: that line in its own colour.
    public static func palette(_ on: Set<EmissionLine>) -> [EmissionLine: SIMD3<Double>] {
        switch on {
        case [.hydrogen, .oxygen]:
            [.hydrogen: SIMD3(1, 0, 0), .oxygen: SIMD3(0, 1, 1)]
        case [.hydrogen, .oxygen, .sulfur]:
            [.sulfur: SIMD3(1, 0, 0), .hydrogen: SIMD3(0, 1, 0), .oxygen: SIMD3(0, 0, 1)]
        case [.hydrogen, .sulfur]:
            [.sulfur: SIMD3(1, 0, 0), .hydrogen: SIMD3(0, 1, 0)]
        case [.oxygen, .sulfur]:
            [.sulfur: SIMD3(1, 0, 0), .oxygen: SIMD3(0, 1, 1)]
        default:
            on.count == 1 ? [on.first!: ownColour(on.first!)] : [:]
        }
    }

    /// A line shown alone.
    public static func ownColour(_ line: EmissionLine) -> SIMD3<Double> {
        switch line {
        case .hydrogen: SIMD3(1, 0.25, 0.2)
        case .oxygen: SIMD3(0.25, 0.9, 1)
        case .sulfur: SIMD3(1, 0.6, 0.2)
        }
    }

    /// Words for the panel: what colour each line shows in.
    public static func paletteDescription(_ on: Set<EmissionLine>) -> String {
        switch on {
        case [.hydrogen, .oxygen]: "Hydrogen-alpha red, oxygen green and blue (HOO)."
        case [.hydrogen, .oxygen, .sulfur]: "Sulfur red, hydrogen-alpha green, oxygen blue (SHO)."
        case [.hydrogen, .sulfur]: "Sulfur red, hydrogen-alpha green."
        case [.oxygen, .sulfur]: "Sulfur red, oxygen green and blue."
        case [.hydrogen]: "Hydrogen-alpha alone, in red."
        case [.oxygen]: "Oxygen alone, in blue-green."
        case [.sulfur]: "Sulfur alone, in orange."
        default: "Every line is off."
        }
    }
}
