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
public struct EstimateOptions: Sendable, Equatable {
    /// Fraction of the time on target that ends up in the stack (spec 0.85 × 0.90).
    public var framesKept: Double
    /// Rigs with mosaics turned on (spec, Rigs: Mosaics off by default). Their oversized targets are
    /// scored on the suggested mosaic's fill, with hours for every panel.
    public var mosaicRigIDs: Set<String>
    /// Filters in the wheel; estimates and the ranking use only these (nil: all).
    public var filters: Set<ImagingFilter>?
    /// Hα level of the faint structure a finished image should show (rayleighs; Settings).
    public var faintStructureR: Double

    public init(framesKept: Double = SNRModel.defaultFramesKept, mosaicRigIDs: Set<String> = [],
                filters: Set<ImagingFilter>? = nil, faintStructureR: Double = SNRModel.defaultFaintStructureR) {
        self.faintStructureR = faintStructureR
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

    /// The model's input (Jake, 2026-12-17): emission targets at their typical brightness, capped at the
    /// faint-structure level, with the SII ratio resolved (survey, published, then by class).
    public func signal(options: EstimateOptions) -> TargetSignal {
        guard let typical = typicalHaR else { return signal }
        let floor = max(options.faintStructureR, 1)
        return TargetSignal(haR: min(typical, floor), oiiiRatio: oiiiRatio ?? 0, siiRatio: SIIRatio.resolve(self).ratio,
                            typical: true, elementArcsec: typical > floor ? SNRModel.frameElementArcsec : nil)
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
