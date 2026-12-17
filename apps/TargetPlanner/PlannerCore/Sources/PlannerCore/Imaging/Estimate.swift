import Foundation

/// Where a target's SII/Hα ratio came from (spec, Target brightness inputs: first match wins).
public enum RatioSource: String, Codable, Sendable {
    case survey, literature, typeDefault

    public var label: String {
        switch self {
        case .survey: "the Northern Sky Narrowband Survey"
        case .literature: "published value"
        case .typeDefault: "estimate for this type"
        }
    }

    /// For brackets after a value: "survey", "published", "estimate".
    public var shortLabel: String {
        switch self {
        case .survey: "survey"
        case .literature: "published"
        case .typeDefault: "estimate"
        }
    }
}

/// SII/Hα ratios: the survey measurement (when both lines are measured well enough), then a published value,
/// then a value by class (Jake, 2026-12-17: survey before literature; own measurements removed the same day).
public enum SIIRatio {
    /// Wolf-Rayet shells (class default 0.3).
    static let wolfRayetShells: Set<String> = ["NGC6888", "NGC2359", "Sh2-308", "NGC3199", "NGC6164"]

    /// By class: bright HII (Sharpless 3, LBN 1–2, i.e. Hα ≥ 300 R) 0.1, faint or diffuse HII 0.25,
    /// Wolf-Rayet shells 0.3, supernova remnants 0.7, planetary nebulae 0.1.
    public static func typeDefault(_ t: Target) -> Double {
        if wolfRayetShells.contains(t.id) || t.aliases.contains(where: wolfRayetShells.contains) { return 0.3 }
        switch t.kind {
        case .snr: return 0.7
        case .pn: return 0.1
        default: return (t.haR ?? 0) >= 300 ? 0.1 : 0.25
        }
    }

    /// The ratio and its source.
    public static func resolve(_ t: Target) -> (ratio: Double, source: RatioSource) {
        if let s = t.survey?.siiRatio { return (s, .survey) }
        if let lit = SIILiterature.value(for: t) { return (lit.ratio, .literature) }
        return (typeDefault(t), .typeDefault)
    }
}

/// Everything besides the sky that changes an estimate: overhead, mosaics, filters in the wheel.
/// Hα, OIII and SII in rayleighs with their sources (see `Target.lineIntensities`).
public struct LineIntensities: Sendable, Equatable {
    public var haR: Double
    public var oiiiR: Double
    public var siiR: Double
    public var haSource: RatioSource
    public var oiiiSource: RatioSource
    public var siiSource: RatioSource
}

public struct EstimateOptions: Sendable, Equatable {
    /// Fraction of the time on target that ends up in the stack (spec 0.85 × 0.90).
    public var framesKept: Double
    /// Rigs with mosaics turned on (spec, Rigs: Mosaics off by default). Their oversized targets are
    /// scored on the suggested mosaic's fill, with hours for every panel.
    public var mosaicRigIDs: Set<String>
    /// Filters in the wheel; estimates and the ranking use only these (nil: all).
    public var filters: Set<ImagingFilter>?

    public init(framesKept: Double = SNRModel.defaultFramesKept, mosaicRigIDs: Set<String> = [],
                filters: Set<ImagingFilter>? = nil) {
        self.filters = filters
        self.framesKept = framesKept
        self.mosaicRigIDs = mosaicRigIDs
    }
}

extension Target {
    /// Typical Hα inside the outline: the survey's median where it measured the target, else the mean
    /// (survey or catalog) scaled by the survey's typical median-to-mean ratio.
    public var typicalHaR: Double? {
        guard let ha = haR else { return nil }
        if isSurveyMeasured, let s = survey, s.source == .nsns, (s.haSNR ?? 0) >= SurveyEmission.minLineSNR,
           let median = s.haMedianR, median > 0 {
            return median
        }
        return ha * SNRModel.typicalOverMean
    }

    /// The model's input: emission targets at their typical brightness, with the SII ratio resolved (survey,
    /// published, then by class). The model only ranks targets against tonight's sky and picks a filter; the
    /// app shows no hour estimates (Jake, 2026-12-17: relative intensities are enough).
    public func signal(options: EstimateOptions) -> TargetSignal {
        guard let typical = typicalHaR else { return signal }
        return TargetSignal(haR: typical, oiiiRatio: oiiiRatio ?? 0, siiRatio: SIIRatio.resolve(self).ratio,
                            typical: true)
    }

    /// Line intensities as the catalog and survey give them, for display: Hα (outline mean), OIII and SII
    /// from their ratios, and where each came from. Nil for continuum targets.
    public var lineIntensities: LineIntensities? {
        guard let ha = haR else { return nil }
        let sii = SIIRatio.resolve(self)
        let surveyOIII = survey?.oiiiRatio != nil
        return LineIntensities(haR: ha, oiiiR: ha * (oiiiRatio ?? 0), siiR: ha * sii.ratio,
                               haSource: isSurveyMeasured ? .survey : (isBrightnessEstimate ? .typeDefault : .literature),
                               oiiiSource: surveyOIII ? .survey : .typeDefault, siiSource: sii.source)
    }

    /// One short phrase for a target's brightness: "hydrogen-alpha 650 rayleighs (survey)",
    /// "surface brightness 22.1 (estimate)".
    public var brightnessPhrase: String? {
        if let l = lineIntensities {
            return String(format: "hydrogen-alpha %.0f rayleighs", l.haR) + " (\(l.haSource.shortLabel))"
        }
        if let mu = sbV {
            return String(format: "surface brightness %.1f", mu) + (isBrightnessEstimate ? " (estimate)" : "")
        }
        return nil
    }

    /// Kinds whose rows list hours for every filter (spec, Row display).
    public var showsFilterHours: Bool { haR != nil && (kind == .emission || kind == .snr || kind == .pn || kind == .clusterNebula) }
}

extension SNRModel {
    /// Hours for every filter that passes the target's light, at one level, with the options applied.
    public static func hoursByFilter(level: ResultLevel, rig: Rig, target: Target, skyMu: Double,
                                     signalTransmission: Double = 1, options: EstimateOptions) -> [ImagingFilter: Double] {
        let signal = target.signal(options: options)
        var out: [ImagingFilter: Double] = [:]
        for f in candidateFilters(emission: signal.isEmission, available: options.filters) {
            if let h = hours(level: level, rig: rig, filter: f, majorArcmin: target.majArcmin, signal: signal,
                             skyMu: skyMu, signalTransmission: signalTransmission, framesKept: options.framesKept) {
                out[f] = h
            }
        }
        return out
    }

    /// Display order: D1, D2, UV/IR cut, IR pass, L-Quad.
    public static let displayOrder: [ImagingFilter] = [.d1, .d2, .uvIRCut, .irPass, .lQuad]
}

extension Catalog {
    /// Share of comparable targets that `t` outshines: emission kinds by Hα (outline mean), galaxies and other
    /// continuum targets of its kind by surface brightness (lower is brighter). Nil without a value.
    public func brightnessPercentile(of t: Target) -> Double? {
        if let ha = t.haR {
            let all = targets.compactMap { $0.lineIntensities?.haR }
            guard all.count > 1 else { return nil }
            return Double(all.filter { $0 < ha }.count) / Double(all.count)
        }
        guard let mu = t.sbV else { return nil }
        let all = targets.filter { $0.kind == t.kind }.compactMap(\.sbV)
        guard all.count > 1 else { return nil }
        return Double(all.filter { $0 > mu }.count) / Double(all.count)
    }
}
