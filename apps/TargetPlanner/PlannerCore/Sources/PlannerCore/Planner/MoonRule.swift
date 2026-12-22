import Foundation

/// When a filter may shoot while the Moon is about (run planner, Phase A; Jake's limits, 2026-12-21): always with the
/// Moon below the horizon, and with it up only when it is both weak enough and far enough from the target.
/// Two plain numbers, not a sky brightness model: there are no measurements yet for the UV/IR cut or IR pass.
public struct MoonRule: Codable, Sendable, Hashable {
    /// The lit fraction the Moon must stay under while it is up: 0 = Moon down only, 1 = any phase.
    public var maxLit: Double
    /// Degrees the target must be from the Moon while it is up.
    public var minSeparation: Double

    public init(maxLit: Double, minSeparation: Double) {
        self.maxLit = min(max(maxLit, 0), 1)
        self.minSeparation = min(max(minSeparation, 0), 180)
    }

    enum CodingKeys: String, CodingKey { case maxLit, minSeparation }

    /// Through the clamping init, so a hand-edited file can't hold a rule outside its range.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(maxLit: try c.decode(Double.self, forKey: .maxLit),
                  minSeparation: try c.decode(Double.self, forKey: .minSeparation))
    }

    /// `maxLit` in whole percent, for the Settings stepper: steps of 5 stay exact.
    public var maxLitPercent: Int {
        get { Int((maxLit * 100).rounded()) }
        set { maxLit = Double(min(max(newValue, 0), 100)) / 100 }
    }

    /// The Moon must be below the horizon.
    public var moonDownOnly: Bool { maxLit <= 0 }
    public var anyPhase: Bool { maxLit >= 1 }
    /// Good for bright nights: a Moon three quarters lit may be up. A target whose filters all fall short of this needs
    /// dark sky (the pair a run starts with is one of each).
    public var takesMoonlight: Bool { allowsPhase(0.75) }

    /// `lit`: the Moon's lit fraction; `separation`: degrees between the Moon and the target.
    public func allows(moonUp: Bool, lit: Double, separation: Double) -> Bool {
        guard moonUp else { return true }
        return allowsPhase(lit) && separation >= minSeparation
    }

    /// Whether a Moon this lit may be up at all.
    public func allowsPhase(_ lit: Double) -> Bool { !moonDownOnly && (anyPhase || lit < maxLit) }

    /// "Moon down only", "Any phase, 30 degrees away", "Moon down, or under 35% lit and 60 degrees away".
    public var words: String {
        if moonDownOnly { return "Moon down only" }
        let away = minSeparation > 0 ? String(format: "%.0f degrees away", minSeparation) : nil
        if anyPhase { return ["Any phase", away].compactMap(\.self).joined(separator: ", ") }
        return "Moon down, or " + [String(format: "under %.0f%% lit", maxLit * 100), away].compactMap(\.self).joined(separator: " and ")
    }

    /// Jake's starting numbers (decision card, 2026-12-21, "As drafted"). The L-Quad takes the UV/IR cut's.
    public static func standard(for filter: ImagingFilter) -> MoonRule {
        switch filter {
        case .d1, .d2: MoonRule(maxLit: 1, minSeparation: 30)
        case .uvIRCut, .lQuad: MoonRule(maxLit: 0.35, minSeparation: 60)
        case .irPass: MoonRule(maxLit: 0, minSeparation: 0)
        }
    }
}

/// The Moon rule of every filter. Saved by filter name; a filter missing from the file has its standard rule.
public struct MoonRules: Codable, Sendable, Equatable {
    private var rules: [ImagingFilter: MoonRule]

    /// The standard rules.
    public init() {
        rules = Dictionary(uniqueKeysWithValues: ImagingFilter.allCases.map { ($0, MoonRule.standard(for: $0)) })
    }

    public subscript(filter: ImagingFilter) -> MoonRule {
        get { rules[filter] ?? .standard(for: filter) }
        set { rules[filter] = newValue }
    }

    public var isStandard: Bool { self == MoonRules() }

    /// Filter names this version doesn't know (a later version's) are skipped, as for the wheel.
    public init(from decoder: Decoder) throws {
        self.init()
        for (name, rule) in try decoder.singleValueContainer().decode([String: MoonRule].self) {
            if let f = ImagingFilter(rawValue: name) { rules[f] = rule }
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(Dictionary(uniqueKeysWithValues: rules.map { ($0.key.rawValue, $0.value) }))
    }
}
