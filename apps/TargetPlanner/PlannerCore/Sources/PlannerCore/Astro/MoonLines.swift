import Foundation

/// Moonlight by emission line (audit F16, package 8). Scattered moonlight is sunlight scattered by the air: mostly
/// Rayleigh scattering (λ⁻⁴) with some aerosol (Mie, about λ⁻¹·³), so it is much bluer than the light-polluted sky
/// the model otherwise assumes. Per nanometre and relative to V (550 nm): oxygen III at 500.7 nm gets about 1.41 times
/// the V-band moonlight, hydrogen-alpha at 656.3 nm about 0.53 and sulfur II at 671.6 nm about 0.49, so oxygen is hit
/// about 2.7 times harder than hydrogen-alpha (the audit's "two to three times").
///
/// The Rayleigh share is Krisciunas and Schaefer's (1991) two terms at 60° from the Moon, the separation the model is
/// typically used at: 10^5.36 (1.06 + cos² 60°) against 10^(6.15 − 60/40), about 0.87. The Sun's photon flux per nm is
/// within 5% from 500 to 672 nm (ASTM E-490), so it is taken as flat. The light-polluted part of the sky is unchanged.
public enum MoonLines {
    public static let rayleighShare = 0.87
    public static let referenceNM = 550.0

    /// Moonlight per nm at `nm` relative to V.
    public static func factor(nm: Double) -> Double {
        let r = referenceNM / nm
        return rayleighShare * pow(r, 4) + (1 - rayleighShare) * pow(r, 1.3)
    }

    public static let hydrogenAlphaNM = 656.3, oxygenNM = 500.7, sulfurNM = 671.6, hydrogenBetaNM = 486.1

    /// The three lines as the app names them, with their wavelengths.
    public static let lines: [(name: String, nm: Double)] = [
        ("oxygen", oxygenNM), ("hydrogen-alpha", hydrogenAlphaNM), ("sulfur", sulfurNM),
    ]
}

/// How hard tonight's Moon hits each line through D1 and D2 (audit F16): "Moon tonight: oxygen hit hard,
/// hydrogen-alpha and sulfur mild".
public struct MoonLineEffect: Sendable, Equatable {
    public enum Strength: Int, Sendable, Comparable {
        case none, mild, moderate, hard

        public static func < (a: Strength, b: Strength) -> Bool { a.rawValue < b.rawValue }

        public var words: String {
            switch self {
            case .none: "untouched"
            case .mild: "mild"
            case .moderate: "moderate"
            case .hard: "hit hard"
            }
        }
    }

    /// Per line (as `MoonLines.lines`): moonlight added through D1 and D2 against the light-polluted sky, averaged
    /// over the dark window at a reference point 60° from the Moon and 50° up (0 while the Moon is down).
    public var ratios: [(name: String, ratio: Double)]

    public static func == (a: MoonLineEffect, b: MoonLineEffect) -> Bool {
        a.ratios.map(\.name) == b.ratios.map(\.name) && a.ratios.map(\.ratio) == b.ratios.map(\.ratio)
    }

    /// Added sky under 15% of the light-polluted sky is mild, under 60% moderate, more is hard.
    public static func strength(_ ratio: Double) -> Strength {
        if ratio < 0.005 { return .none }
        if ratio < 0.15 { return .mild }
        if ratio < 0.6 { return .moderate }
        return .hard
    }

    /// "Moon tonight: oxygen hit hard, hydrogen-alpha and sulfur mild"; "Moon down all night" when it never adds light.
    public var summary: String { "Moon tonight: " + words }

    /// "oxygen hit hard, hydrogen-alpha and sulfur mild"; "down while it is dark".
    public var words: String {
        if ratios.allSatisfy({ Self.strength($0.ratio) == .none }) { return "down while it is dark" }
        var groups: [(Strength, [String])] = []
        for (name, r) in ratios {
            let s = Self.strength(r)
            if let i = groups.firstIndex(where: { $0.0 == s }) { groups[i].1.append(name) } else { groups.append((s, [name])) }
        }
        groups.sort { $0.0 > $1.0 }
        func join(_ names: [String]) -> String {
            names.count <= 1 ? names.joined() : names.dropLast().joined(separator: ", ") + " and " + names.last!
        }
        return groups.map { "\(join($0.1)) \($0.0.words)" }.joined(separator: ", ")
    }
}

extension NightContext {
    /// Tonight's moon effect per line (audit F16). `scale` is the "Moonlight through D1 and D2" setting.
    public func moonLineEffect(scale: Double) -> MoonLineEffect {
        let prep = StepPrep(self)
        let altitude = 50.0
        let x = HorizonMath.airmass(apparentAltitude: altitude)
        let lp = prep.zenithFlux * x.squareRoot()
        var mean = 0.0
        for i in steps.indices { mean += prep.moonFlux(step: i, separation: 60, targetAltitude: altitude) }
        mean /= Double(max(steps.count, 1))
        let s = min(max(scale, 0), 1)
        return MoonLineEffect(ratios: MoonLines.lines.map { ($0.name, s * MoonLines.factor(nm: $0.nm) * mean / lp) })
    }
}
