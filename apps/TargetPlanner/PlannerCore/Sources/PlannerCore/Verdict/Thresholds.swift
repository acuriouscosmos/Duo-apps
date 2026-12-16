import Foundation

/// Go/no-go, dew and wind thresholds (spec, Go/no-go section). All editable in Settings.
public struct Thresholds: Codable, Sendable, Equatable {
    public var goodCloud = 20.0            // % at or below
    public var fairCloud = 40.0
    public var goodTransparency = 15.0     // index at or below
    public var fairTransparency = 22.0
    public var goRunMinutes = 120.0        // Good run for GO
    public var marginalRunMinutes = 60.0   // Good-or-Fair run for MARGINAL
    public var dewWatch = 5.0              // dew-point depression, °C, at or below
    public var dewWarning = 3.0
    /// Dew warnings on the card, widgets and notifications. Off by default (Jake, 2026-12-16: heaters always on).
    public var dewWarnings = false
    /// Wind, m/s (sustained): wide-field rigs and long-focus rigs (finer than 1.5″/px).
    public var wideWindCaution = 6.7
    public var wideWindNoGo = 9.0
    public var longWindCaution = 4.5
    public var longWindNoGo = 7.0

    public init() {}

    enum CodingKeys: String, CodingKey {
        case goodCloud, fairCloud, goodTransparency, fairTransparency, goRunMinutes, marginalRunMinutes,
             dewWatch, dewWarning, dewWarnings, wideWindCaution, wideWindNoGo, longWindCaution, longWindNoGo
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        var t = Thresholds()
        func v(_ key: CodingKeys, _ path: WritableKeyPath<Thresholds, Double>) throws {
            if let x = try c.decodeIfPresent(Double.self, forKey: key) { t[keyPath: path] = x }
        }
        try v(.goodCloud, \.goodCloud)
        try v(.fairCloud, \.fairCloud)
        try v(.goodTransparency, \.goodTransparency)
        try v(.fairTransparency, \.fairTransparency)
        try v(.goRunMinutes, \.goRunMinutes)
        try v(.marginalRunMinutes, \.marginalRunMinutes)
        try v(.dewWatch, \.dewWatch)
        try v(.dewWarning, \.dewWarning)
        if let x = try c.decodeIfPresent(Bool.self, forKey: .dewWarnings) { t.dewWarnings = x }
        try v(.wideWindCaution, \.wideWindCaution)
        try v(.wideWindNoGo, \.wideWindNoGo)
        try v(.longWindCaution, \.longWindCaution)
        try v(.longWindNoGo, \.longWindNoGo)
        self = t
    }

    /// The spec's per-rig wind limits: FRA400 (2.77″/px) 6.7 / 9 m/s, RC6 (0.83″/px) 4.5 / 7 m/s.
    public func wind(for rig: Rig) -> (caution: Double, noGo: Double) {
        Scorer.isSeeingLimited(rig) ? (longWindCaution, longWindNoGo) : (wideWindCaution, wideWindNoGo)
    }
}
