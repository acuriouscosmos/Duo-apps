import Foundation

/// Line brightness measured inside a target's outline from an all-sky survey (sky map plan, Phase 1).
/// Built in CI by tools/skydata/measure.py from the Northern Sky Narrowband Survey DR0.2 (north of
/// about −16°), or from the Finkbeiner (2003) Hα map (6′ beam, Hα only) elsewhere. Rayleighs.
public struct SurveyEmission: Sendable, Hashable {
    public enum Source: String, Sendable {
        case nsns, finkbeiner

        public var label: String {
            switch self {
            case .nsns: "Northern Sky Narrowband Survey"
            case .finkbeiner: "Finkbeiner hydrogen-alpha map"
            }
        }
    }

    public let source: Source
    public let haR: Double?
    public let oiiiR: Double?
    public let siiR: Double?
    public let haSNR: Double?
    public let oiiiSNR: Double?
    public let siiSNR: Double?
    /// Share of the outline above 5 R in Hα.
    public let haFill: Double?
    /// The catalog's own Hα before the survey replaced it (class value, derived or type default).
    public let catalogHaR: Double?
    /// Median Hα inside the outline: the target's typical brightness, which the hour model uses (Jake,
    /// 2026-12-17). For a radio remnant it is the excess over the ring around the outline.
    public let haMedianR: Double?
    /// Median of each line in the ring around the outline (audit D2): the sight line's own emission.
    public let haBackgroundR: Double?
    public let oiiiBackgroundR: Double?
    public let siiBackgroundR: Double?
    /// 90th percentile of Hα inside the outline: the bright parts.
    public let haP90R: Double?
    public let oiiiMedianR: Double?
    public let siiMedianR: Double?

    public init(source: Source, haR: Double? = nil, oiiiR: Double? = nil, siiR: Double? = nil,
                haSNR: Double? = nil, oiiiSNR: Double? = nil, siiSNR: Double? = nil, haFill: Double? = nil,
                catalogHaR: Double? = nil, haMedianR: Double? = nil, haBackgroundR: Double? = nil,
                oiiiBackgroundR: Double? = nil, siiBackgroundR: Double? = nil, haP90R: Double? = nil,
                oiiiMedianR: Double? = nil, siiMedianR: Double? = nil) {
        self.source = source
        self.haR = haR
        self.oiiiR = oiiiR
        self.siiR = siiR
        self.haSNR = haSNR
        self.oiiiSNR = oiiiSNR
        self.siiSNR = siiSNR
        self.haFill = haFill
        self.catalogHaR = catalogHaR
        self.haMedianR = haMedianR
        self.haBackgroundR = haBackgroundR
        self.oiiiBackgroundR = oiiiBackgroundR
        self.siiBackgroundR = siiBackgroundR
        self.haP90R = haP90R
        self.oiiiMedianR = oiiiMedianR
        self.siiMedianR = siiMedianR
    }

    /// Hα above the ring around the outline, when the survey measured both.
    public var haExcessR: Double? {
        guard let ha = haR, let bg = haBackgroundR else { return nil }
        return ha - bg
    }

    /// NSNS [SII] is calibrated only to about ±30% (stars, not WHAM). One global factor, set from
    /// the survey-versus-literature comparison in tools/skydata/out/MEASURE.md.
    public static let siiCalibration = 1.0

    /// Minimum signal-to-noise for a line to count as measured.
    public static let minLineSNR = 3.0
    /// Hα must be this well measured before a ratio against it means anything.
    public static let minHaSNRForRatio = 5.0

    /// The survey's 3σ upper limit for a line it looked at but didn't detect (S/N under 3); nil when the line
    /// was detected or not measured.
    public static func upperLimit(_ value: Double?, snr: Double?) -> Double? {
        guard let value, let snr, snr != 0, value != 0 else { return nil }
        guard snr < minLineSNR || value <= 0 else { return nil }
        return 3 * abs(value / snr)
    }

    /// Upper limits from the narrowband survey (Finkbeiner gives Hα only, and no noise).
    public var haLimit: Double? { source == .nsns ? Self.upperLimit(haR, snr: haSNR) : nil }
    public var oiiiLimit: Double? { source == .nsns ? Self.upperLimit(oiiiR, snr: oiiiSNR) : nil }
    public var siiLimit: Double? { source == .nsns ? Self.upperLimit(siiR, snr: siiSNR) : nil }

    /// [SII]/Hα from the survey, when both lines are measured well enough (Jake, 2026-12-17: survey
    /// first, literature only where the survey's signal is too weak).
    public var siiRatio: Double? {
        guard source == .nsns, let ha = haR, ha > 0, (haSNR ?? 0) >= Self.minHaSNRForRatio,
              let sii = siiR, (siiSNR ?? 0) >= Self.minLineSNR else { return nil }
        return min(max(sii / ha * Self.siiCalibration, 0.01), 3)
    }

    /// [OIII]/Hα from the survey under the same rule.
    public var oiiiRatio: Double? {
        guard source == .nsns, let ha = haR, ha > 0, (haSNR ?? 0) >= Self.minHaSNRForRatio,
              let oiii = oiiiR, (oiiiSNR ?? 0) >= Self.minLineSNR else { return nil }
        return min(max(oiii / ha, 0.01), 5)
    }
}
