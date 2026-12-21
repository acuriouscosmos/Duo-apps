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

/// Line switches, line sliders and Brightness (framework "Palette"; palettes and their mixing are in
/// EmissionPalette.swift). Each line that is on adds its colour; a line that is off adds nothing.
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
    /// A line slider at the middle: gain one, today's picture.
    public static let defaultLevel = 0.5

    /// Gain for a slider from 0 to 1 (Brightness or a line's own): a quarter at 0, one at the middle, four at 1.
    public static func gain(_ value: Double) -> Double {
        let v = value.isFinite ? value : 0.5
        return pow(4, 2 * (min(1, max(0, v)) - 0.5))
    }

    /// Overall gain times the line's gain: one sixteenth to sixteen.
    public static func totalGain(brightness: Double, level: Double) -> Double {
        gain(brightness) * gain(level)
    }

    /// The overall slider and the line's slider set the black point and gain: white point and softening divide by
    /// the total gain, the black point by its square root (so faint signal lifts without the background flooding).
    public static func stretch(_ line: EmissionLine, brightness: Double, level: Double = defaultLevel) -> Stretch {
        let b = base[line] ?? Stretch(black: 0.5, white: 80, soft: 3)
        let g = totalGain(brightness: brightness, level: level)
        return Stretch(black: b.black / g.squareRoot(), white: b.white / g, soft: b.soft / g)
    }

    /// The line row's caption: its own gain and the faintest level it draws, "×2.0, from 0.35 rayleighs".
    public static func caption(_ line: EmissionLine, brightness: Double, level: Double) -> String {
        let black = stretch(line, brightness: brightness, level: level).black
        let from = black < 1 ? String(format: "%.2f", black) : black < 10 ? String(format: "%.1f", black)
                                                                         : String(format: "%.0f", black)
        return String(format: "×%.1f, from ", gain(level)) + from + " rayleighs"
    }

    /// A line shown alone, whatever the palette.
    public static func ownColour(_ line: EmissionLine) -> SIMD3<Double> {
        switch line {
        case .hydrogen: SIMD3(1, 0.25, 0.2)
        case .oxygen: SIMD3(0.25, 0.9, 1)
        case .sulfur: SIMD3(1, 0.6, 0.2)
        }
    }
}
