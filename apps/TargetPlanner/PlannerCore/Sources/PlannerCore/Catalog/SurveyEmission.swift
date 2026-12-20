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
    /// 90th percentile of [SII] inside the outline: the filaments of a remnant whose shell fills a small part of its
    /// ellipse (sulfur options A, 2026-12-20). For a radio remnant it is the excess over the ring.
    public let siiP90R: Double?

    public init(source: Source, haR: Double? = nil, oiiiR: Double? = nil, siiR: Double? = nil,
                haSNR: Double? = nil, oiiiSNR: Double? = nil, siiSNR: Double? = nil, haFill: Double? = nil,
                catalogHaR: Double? = nil, haMedianR: Double? = nil, haBackgroundR: Double? = nil,
                oiiiBackgroundR: Double? = nil, siiBackgroundR: Double? = nil, haP90R: Double? = nil,
                oiiiMedianR: Double? = nil, siiMedianR: Double? = nil, siiP90R: Double? = nil) {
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
        self.siiP90R = siiP90R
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

    /// Hα's ceiling where it is too weak for a ratio (S/N under 5): the 3σ limit when it wasn't detected, else the
    /// mean plus 2σ. Sulfur over this ceiling is the least the ratio can be.
    public var haCeilingR: Double? {
        guard source == .nsns, let ha = haR, let snr = haSNR, snr != 0 else { return nil }
        let sigma = abs(ha / snr)
        return snr < Self.minLineSNR || ha <= 0 ? 3 * sigma : ha + 2 * sigma
    }

    /// Sulfur detected by the survey, in rayleighs, whether or not Hα is measured well enough for a ratio
    /// (sulfur options A, 2026-12-20: 31 remnants such as CTB 1 and Cassiopeia A showed sulfur the survey had
    /// measured while their Hα couldn't be separated from the Milky Way's glow). Without a ratio, sulfur above Hα's
    /// ceiling is taken as a star-removal artefact (compact H II regions in M33 and M101, Sh2-186: sulfur 3 to 5
    /// times the Hα limit) and dropped. Whether the survey is trusted for the target at all is `Target`'s call.
    public var siiDetectedR: Double? {
        guard source == .nsns, let sii = siiR, sii > 0, (siiSNR ?? 0) >= Self.minLineSNR else { return nil }
        if siiRatio == nil {
            guard let ceiling = haCeilingR, ceiling > 0, sii * Self.siiCalibration <= ceiling else { return nil }
        }
        return sii * Self.siiCalibration
    }

    /// Hα at least this share over its ring before the ratio uses each line's excess over the ring (the same test
    /// that keeps an emission target out of the reflection nebulae in the catalog build, REFLECTION_EXCESS).
    public static let minHaExcessForRatio = 0.3

    /// Hα stands at least 30% over the ring around the outline. `isExcess`: the survey values are already the
    /// excess over the ring (radio remnants).
    public func haStandsOut(isExcess: Bool) -> Bool {
        guard let ha = haR, let bg = haBackgroundR else { return false }
        if bg <= 0 { return true }
        return (isExcess ? ha : ha - bg) / bg >= Self.minHaExcessForRatio
    }

    /// [SII]/Hα of the object itself: each line's mean less its ring, where the outline ratio exists and Hα stands
    /// at least 30% over the ring (sulfur options A: the outline mean pulls every ratio toward the sight line's,
    /// median 0.20; Western Veil 0.35 becomes 0.60 against a published 0.6). Nil elsewhere.
    public func siiExcessRatio(isExcess: Bool) -> Double? {
        guard siiRatio != nil, haStandsOut(isExcess: isExcess), let ha = haR, let sii = siiR else { return nil }
        if isExcess { return min(max(sii / ha * Self.siiCalibration, 0.01), 3) }
        guard let haBg = haBackgroundR, let siiBg = siiBackgroundR, ha - haBg > 0 else { return nil }
        return min(max((sii - siiBg) / (ha - haBg) * Self.siiCalibration, 0.01), 3)
    }

    /// Sulfur of the object itself in rayleighs: the mean less the ring (already so for a radio remnant).
    public func siiOwnR(isExcess: Bool) -> Double? {
        guard let sii = siiR else { return nil }
        guard !isExcess, let bg = siiBackgroundR else { return sii * Self.siiCalibration }
        return (sii - bg) * Self.siiCalibration
    }

    /// [OIII]/Hα from the survey under the same rule.
    public var oiiiRatio: Double? {
        guard source == .nsns, let ha = haR, ha > 0, (haSNR ?? 0) >= Self.minHaSNRForRatio,
              let oiii = oiiiR, (oiiiSNR ?? 0) >= Self.minLineSNR else { return nil }
        return min(max(oiii / ha, 0.01), 5)
    }
}
