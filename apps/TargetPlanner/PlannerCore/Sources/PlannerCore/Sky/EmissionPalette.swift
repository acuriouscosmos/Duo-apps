import Foundation

/// The map's colour palettes for the three emission lines (palette framework 2026-12-20,
/// https://claude.ai/artifact/1AXubeg3jqwagQSzofidpY). HOO, SHO and "Red, teal, yellow" are fixed matrices: each line
/// that is on adds its colour. Foraxx blends per pixel (the published PixelMath formula), so the shader has a second
/// mode for it; `EmissionMixing.colour` is the CPU twin of both modes.
public enum EmissionPalette: String, Sendable, Codable, CaseIterable, Identifiable {
    case hoo, sho, foraxx, redTealYellow

    public var id: String { rawValue }

    /// HOO, SHO and Foraxx are proper names; the fixed palette is named by its colours.
    public var name: String {
        switch self {
        case .hoo: "HOO"
        case .sho: "SHO"
        case .foraxx: "Foraxx"
        case .redTealYellow: "Red, teal, yellow"
        }
    }

    /// The lines the palette draws. Picking it switches exactly these on (rule 1).
    public var lines: Set<EmissionLine> {
        self == .hoo ? [.hydrogen, .oxygen] : Set(EmissionLine.allCases)
    }

    /// Fixed columns: the colour each line adds when it is on with at least one other line. Foraxx has none
    /// (it blends per pixel); HOO has no sulfur.
    public var fixedColumns: [EmissionLine: SIMD3<Double>] {
        switch self {
        case .hoo: [.hydrogen: SIMD3(1, 0, 0), .oxygen: SIMD3(0, 1, 1)]
        case .sho: [.sulfur: SIMD3(1, 0, 0), .hydrogen: SIMD3(0, 1, 0), .oxygen: SIMD3(0, 0, 1)]
        case .redTealYellow: [.hydrogen: SIMD3(1, 0.1, 0), .oxygen: SIMD3(0, 0.65, 1), .sulfur: SIMD3(0.45, 0.6, 0)]
        case .foraxx: [:]
        }
    }

    /// The three colour dots on the palette's button (hydrogen-alpha, oxygen III, sulfur II), each scaled to full
    /// brightness. HOO's sulfur dot is grey (not drawn); Foraxx's sulfur is the pink it gives where oxygen is bright.
    public var dots: [SIMD3<Double>] {
        func full(_ c: SIMD3<Double>) -> SIMD3<Double> { c / max(c.max(), 1e-9) }
        switch self {
        case .hoo: return [SIMD3(1, 0, 0), SIMD3(0, 1, 1), SIMD3(0.4, 0.4, 0.4)]
        case .foraxx: return [SIMD3(1, 0, 0), SIMD3(0, 1, 1), SIMD3(1, 0.6, 0.75)]
        case .sho, .redTealYellow:
            let c = fixedColumns
            return EmissionLine.allCases.map { full(c[$0] ?? .zero) }
        }
    }

    /// The palette a saved map had before palettes existed: its switches chose SHO when sulfur was on, else HOO.
    public static func derived(sulfurOn: Bool) -> EmissionPalette { sulfurOn ? .sho : .hoo }
}

/// What the shader is told for a palette and the lines that are on.
public struct EmissionMix: Sendable, Equatable {
    /// Matrix mode: the colour each drawn line adds. Empty in Foraxx mode.
    public var columns: [EmissionLine: SIMD3<Double>]
    /// Foraxx mode: hydrogen-alpha and oxygen both on under Foraxx.
    public var foraxx: Bool
    /// Foraxx's three-line form (sulfur on) rather than its two-line form.
    public var foraxxSulfur: Bool

    public init(columns: [EmissionLine: SIMD3<Double>], foraxx: Bool = false, foraxxSulfur: Bool = false) {
        self.columns = columns
        self.foraxx = foraxx
        self.foraxxSulfur = foraxxSulfur
    }

    /// The lines that add colour.
    public var drawn: Set<EmissionLine> {
        foraxx ? (foraxxSulfur ? Set(EmissionLine.allCases) : [.hydrogen, .oxygen]) : Set(columns.keys)
    }
}

public enum EmissionMixing {
    /// The mixing for a palette and the line switches:
    /// - HOO never draws sulfur.
    /// - One line drawn alone keeps its own colour, whatever the palette.
    /// - Foraxx needs hydrogen-alpha and oxygen; without one of them the two lines left use their SHO channels.
    /// - Otherwise the palette's fixed columns for the lines that are on.
    public static func mix(_ palette: EmissionPalette, on: Set<EmissionLine>) -> EmissionMix {
        let used = palette == .hoo ? on.subtracting([.sulfur]) : on
        if used.count == 1, let line = used.first { return EmissionMix(columns: [line: EmissionDisplay.ownColour(line)]) }
        if used.isEmpty { return EmissionMix(columns: [:]) }
        if palette == .foraxx {
            if used.isSuperset(of: [.hydrogen, .oxygen]) {
                return EmissionMix(columns: [:], foraxx: true, foraxxSulfur: used.contains(.sulfur))
            }
            return EmissionMix(columns: EmissionPalette.sho.fixedColumns.filter { used.contains($0.key) })
        }
        return EmissionMix(columns: palette.fixedColumns.filter { used.contains($0.key) })
    }

    /// The published Foraxx formula on stretched values 0…1: p = O^(1 − O), q = (O·H)^(1 − O·H);
    /// red = p·S + (1 − p)·H, green = q·H + (1 − q)·O, blue = O. Two-line form (sulfur off): red = H.
    /// Bases are floored at 1e-6, as in the shader, so 0^1 stays finite.
    public static func foraxx(h: Double, o: Double, s: Double, sulfurOn: Bool) -> SIMD3<Double> {
        func power(_ x: Double) -> Double { pow(max(x, 1e-6), 1 - x) }
        let p = power(o)
        let oh = o * h
        let q = power(oh)
        let red = sulfurOn ? p * s + (1 - p) * h : h
        let green = q * h + (1 - q) * o
        return SIMD3(min(red, 1), min(green, 1), min(o, 1))
    }

    /// CPU twin of `emissionFragment`'s mixing: stretched values per line (0…1, after each line's slider) to red,
    /// green, blue, clamped at 1. A line that is off counts as 0.
    public static func colour(_ palette: EmissionPalette, on: Set<EmissionLine>,
                              values: [EmissionLine: Double]) -> SIMD3<Double> {
        let m = mix(palette, on: on)
        func v(_ line: EmissionLine) -> Double { on.contains(line) ? min(1, max(0, values[line] ?? 0)) : 0 }
        if m.foraxx {
            return foraxx(h: v(.hydrogen), o: v(.oxygen), s: m.foraxxSulfur ? v(.sulfur) : 0, sulfurOn: m.foraxxSulfur)
        }
        var rgb = SIMD3<Double>.zero
        for (line, c) in m.columns { rgb += c * v(line) }
        return SIMD3(min(rgb.x, 1), min(rgb.y, 1), min(rgb.z, 1))
    }

    /// Words for the panel's footer: how the lines that are on are mixed.
    public static func description(_ palette: EmissionPalette, on: Set<EmissionLine>) -> String {
        let used = palette == .hoo ? on.subtracting([.sulfur]) : on
        let hooNote = palette == .hoo && on.contains(.sulfur) ? " Sulfur is not drawn in HOO." : ""
        switch used {
        case []:
            return on.isEmpty ? "Every line is off." : "Sulfur is not drawn in HOO; pick another palette to see it."
        case [.hydrogen]: return "Hydrogen-alpha alone, in red." + hooNote
        case [.oxygen]: return "Oxygen alone, in blue-green." + hooNote
        case [.sulfur]: return "Sulfur alone, in orange."
        default: break
        }
        switch palette {
        case .hoo:
            return "Hydrogen-alpha red, oxygen green and blue (HOO)." + hooNote
        case .sho:
            switch used {
            case [.hydrogen, .oxygen]: return "SHO channels: hydrogen-alpha green, oxygen blue."
            case [.hydrogen, .sulfur]: return "SHO channels: sulfur red, hydrogen-alpha green."
            case [.oxygen, .sulfur]: return "SHO channels: sulfur red, oxygen blue."
            default: return "Sulfur red, hydrogen-alpha green, oxygen blue (SHO). Lower hydrogen-alpha for gold and blue."
            }
        case .foraxx:
            switch used {
            case [.hydrogen, .oxygen]:
                return "Foraxx, two lines: hydrogen-alpha red, oxygen teal, blended by how bright oxygen is."
            case [.hydrogen, .sulfur]:
                return "Foraxx needs hydrogen-alpha and oxygen; these two lines use their SHO channels: sulfur red, hydrogen-alpha green."
            case [.oxygen, .sulfur]:
                return "Foraxx needs hydrogen-alpha and oxygen; these two lines use their SHO channels: sulfur red, oxygen blue."
            default:
                return "Foraxx: hydrogen-alpha red, oxygen teal; sulfur blends into red only where oxygen is bright, as pink to white."
            }
        case .redTealYellow:
            let names: [EmissionLine: String] = [.hydrogen: "hydrogen-alpha red", .oxygen: "oxygen bluish teal",
                                                 .sulfur: "sulfur yellow"]
            let parts = EmissionLine.allCases.filter(used.contains).compactMap { names[$0] }
            let first = parts.joined(separator: ", ")
            let tail = used.isSuperset(of: [.hydrogen, .sulfur]) ? "; hydrogen-alpha with sulfur reads orange to gold." : "."
            return first.prefix(1).uppercased() + String(first.dropFirst()) + tail
        }
    }
}
