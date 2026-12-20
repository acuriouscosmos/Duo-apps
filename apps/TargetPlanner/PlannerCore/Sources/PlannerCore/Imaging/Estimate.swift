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

    /// The ratio, its source, and whether it is the survey's upper limit. Where the survey looked and didn't
    /// detect sulfur, a published or class ratio is capped at the survey's 3σ limit (audit B6: 108 larger
    /// targets showed more than 1.5 times that ceiling); the capped value counts as the survey's ("under").
    /// Measured sulfur counts in rayleighs in its own right (sulfur options A, 2026-12-20): where Hα is too weak for
    /// the survey's ratio, the ratio here is sulfur over the catalog's Hα, so rows, sorts and the model all see the
    /// measured sulfur.
    public static func resolve(_ t: Target) -> (ratio: Double, source: RatioSource, isLimit: Bool) {
        if let s = t.survey?.siiRatio { return (s, .survey, false) }
        if let sii = t.surveySulfurR, let ha = t.haR, ha > 0 { return (min(max(sii / ha, 0.01), 3), .survey, false) }
        let fallback: (ratio: Double, source: RatioSource) = SIILiterature.value(for: t).map { ($0.ratio, .literature) }
            ?? (typeDefault(t), .typeDefault)
        if let limit = t.survey?.siiLimit, let ha = t.haR, ha > 0, fallback.ratio * ha > limit {
            return (limit / ha, .survey, true)
        }
        return (fallback.ratio, fallback.source, false)
    }
}

/// [SII]/Hα as the target page shows it and the Sulfur-rich tag reads it (sulfur options A, 2026-12-20).
public struct SulfurRatio: Sendable, Equatable {
    public enum Basis: Sendable, Equatable {
        /// Each line's mean less its ring: Hα stands at least 30% over its surroundings.
        case aboveSurroundings
        /// Outline means, sight line included (Hα too close to its surroundings to take the ring off).
        case outline
        /// Sulfur over Hα's ceiling: Hα too weak for a ratio, so this is the least it can be.
        case atLeast
        /// A published value.
        case published
    }

    public let value: Double
    public let basis: Basis
    /// The outline-mean ratio beside an above-surroundings one, for the target page.
    public let outlineValue: Double?
    /// The object's own sulfur (above its ring) in rayleighs; nil for a published value.
    public let ownSulfurR: Double?

    public init(value: Double, basis: Basis, outlineValue: Double? = nil, ownSulfurR: Double? = nil) {
        self.value = value
        self.basis = basis
        self.outlineValue = outlineValue
        self.ownSulfurR = ownSulfurR
    }

    /// "0.60 above the surroundings (0.35 over the outline)", "at least 0.82", "0.15 published".
    public var text: String {
        let v = String(format: "%.2f", value)
        switch basis {
        case .aboveSurroundings:
            return v + " above the surroundings" + (outlineValue.map { String(format: " (%.2f over the outline)", $0) } ?? "")
        case .outline: return v + " over the outline"
        case .atLeast: return "at least " + v
        case .published: return v + " (published)"
        }
    }
}

extension Target {
    /// Survey sulfur in rayleighs that counts for this target: always where the survey's own ratio exists, and
    /// otherwise where the survey is trusted for the target (it set Hα, or it is a radio remnant measured above
    /// its ring) and the sulfur passes `SurveyEmission.siiDetectedR`'s check. Planetary nebulae under 1′ keep their
    /// catalog values (NSNS star removal eats compact objects), so their lone sulfur doesn't count.
    public var surveySulfurR: Double? {
        guard let s = survey, let sii = s.siiDetectedR else { return nil }
        if s.siiRatio != nil || isSurveyMeasured || isRadioRemnant { return sii }
        return nil
    }

    /// Peak sulfur (the outline's brightest tenth) in rayleighs, where the survey measured the target's sulfur.
    public var sulfurPeakR: Double? {
        guard let s = survey, s.source == .nsns, lineIntensities?.kind(.sulfur) == .measured, let p90 = s.siiP90R
        else { return nil }
        return p90 * SurveyEmission.siiCalibration
    }

    /// [SII]/Hα for display and the Sulfur-rich tag: the survey's (above the surroundings where Hα stands out,
    /// else over the outline, else at least sulfur over Hα's ceiling), then a published value. Nil for a class
    /// estimate or where the survey only set a limit.
    public var sulfurRatio: SulfurRatio? {
        if let s = survey, surveySulfurR != nil {
            let excess = isRadioRemnant
            let own = s.siiOwnR(isExcess: excess)
            if let outline = s.siiRatio {
                if let above = s.siiExcessRatio(isExcess: excess) {
                    return SulfurRatio(value: above, basis: .aboveSurroundings, outlineValue: excess ? nil : outline,
                                       ownSulfurR: own)
                }
                return SulfurRatio(value: outline, basis: .outline, ownSulfurR: own)
            }
            if let sii = s.siiDetectedR, let ceiling = s.haCeilingR, ceiling > 0 {
                return SulfurRatio(value: min(sii / ceiling, 3), basis: .atLeast, ownSulfurR: own)
            }
            return nil
        }
        let resolved = SIIRatio.resolve(self)
        guard resolved.source == .literature, !resolved.isLimit else { return nil }
        return SulfurRatio(value: resolved.ratio, basis: .published)
    }
}

/// Hα, OIII and SII in rayleighs with their sources (see `Target.lineIntensities`). A value can be the survey's
/// upper limit where it looked and didn't detect the line (audit B6, B7, B18).
public struct LineIntensities: Sendable, Equatable {
    public var haR: Double
    public var oiiiR: Double
    public var siiR: Double
    public var haSource: RatioSource
    public var oiiiSource: RatioSource
    public var siiSource: RatioSource
    public var haIsLimit: Bool
    public var oiiiIsLimit: Bool
    public var siiIsLimit: Bool

    public init(haR: Double, oiiiR: Double, siiR: Double, haSource: RatioSource, oiiiSource: RatioSource,
                siiSource: RatioSource, haIsLimit: Bool = false, oiiiIsLimit: Bool = false, siiIsLimit: Bool = false) {
        self.haR = haR
        self.oiiiR = oiiiR
        self.siiR = siiR
        self.haSource = haSource
        self.oiiiSource = oiiiSource
        self.siiSource = siiSource
        self.haIsLimit = haIsLimit
        self.oiiiIsLimit = oiiiIsLimit
        self.siiIsLimit = siiIsLimit
    }

    /// One value as shown: plain when measured or published, "under X" for a survey limit, "about X" for an
    /// estimate by type (audit B7).
    public static func value(_ r: Double, source: RatioSource, isLimit: Bool) -> String {
        let n = r >= 10 ? String(format: "%.0f", r) : String(format: "%.1f", r)
        if isLimit { return "under " + n }
        return source == .typeDefault ? "about " + n : n
    }

    /// "Hydrogen-alpha 650 · oxygen under 3.2 · sulfur about 60 rayleighs" (Targets rows).
    public var rowText: String {
        "Hydrogen-alpha " + Self.value(haR, source: haSource, isLimit: haIsLimit)
            + " · oxygen " + Self.value(oiiiR, source: oiiiSource, isLimit: oiiiIsLimit)
            + " · sulfur " + Self.value(siiR, source: siiSource, isLimit: siiIsLimit) + " rayleighs"
    }
}

/// Everything besides the sky that changes the ranking: overhead, mosaics, filters in the wheel, moonlight
/// through the narrowband filters.
public struct EstimateOptions: Sendable, Equatable {
    /// Fraction of the time on target that ends up in the stack (spec 0.85 × 0.90).
    public var framesKept: Double
    /// Rigs with mosaics turned on (spec, Rigs: Mosaics off by default). Their oversized targets are
    /// scored on the suggested mosaic's fill, with hours for every panel.
    public var mosaicRigIDs: Set<String>
    /// Filters in the wheel; estimates and the ranking use only these (nil: all).
    public var filters: Set<ImagingFilter>?
    /// Share of moonlight that counts through D1 and D2 (Settings; plans and the Targets list, audit B8).
    public var narrowbandMoonlight: Double

    public init(framesKept: Double = SNRModel.defaultFramesKept, mosaicRigIDs: Set<String> = [],
                filters: Set<ImagingFilter>? = nil, narrowbandMoonlight: Double = Scorer.narrowbandMoonlight) {
        self.filters = filters
        self.framesKept = framesKept
        self.mosaicRigIDs = mosaicRigIDs
        self.narrowbandMoonlight = narrowbandMoonlight
    }
}

/// [OIII]/Hα as shown and ranked: the catalog's ratio (the survey's where it measured both lines), capped at
/// the survey's 3σ limit where it didn't detect oxygen. The catalog build already caps targets whose Hα S/N
/// is 5 or more; this applies the same ceiling to the rest.
public enum OIIIRatio {
    public static func resolve(_ t: Target) -> (ratio: Double, source: RatioSource, isLimit: Bool) {
        let ratio = t.oiiiRatio ?? 0
        if t.survey?.oiiiRatio != nil { return (ratio, .survey, false) }
        if let limit = t.survey?.oiiiLimit, let ha = t.haR, ha > 0, ratio * ha >= limit * 0.99 {
            return (min(ratio, limit / ha), .survey, true)
        }
        return (ratio, .typeDefault, false)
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
        return TargetSignal(haR: typical, oiiiRatio: OIIIRatio.resolve(self).ratio, siiRatio: SIIRatio.resolve(self).ratio,
                            typical: true)
    }

    /// Line intensities as the catalog and survey give them, for display: Hα (outline mean), OIII and SII
    /// from their ratios, and where each came from. Nil for continuum targets.
    public var lineIntensities: LineIntensities? {
        guard let ha = haR else { return nil }
        let sii = SIIRatio.resolve(self), oiii = OIIIRatio.resolve(self)
        return LineIntensities(haR: ha, oiiiR: ha * oiii.ratio, siiR: ha * sii.ratio,
                               haSource: isSurveyMeasured ? .survey : (isBrightnessEstimate ? .typeDefault : .literature),
                               oiiiSource: oiii.source, siiSource: sii.source,
                               haIsLimit: haIsUpperLimit, oiiiIsLimit: oiii.isLimit, siiIsLimit: sii.isLimit)
    }

    /// Hα is the survey's 3σ upper limit: the survey looked and didn't detect it (audit B18; 78 targets).
    public var haIsUpperLimit: Bool { isSurveyMeasured && survey?.haLimit != nil }

    /// Brightness the ranking should trust less: a type default, or only an upper limit.
    public var isBrightnessUncertain: Bool { isBrightnessEstimate || haIsUpperLimit }

    /// One short phrase for a target's brightness: "hydrogen-alpha 650 rayleighs (survey)",
    /// "surface brightness 22.1 (estimate)".
    public var brightnessPhrase: String? {
        if let l = lineIntensities {
            if l.haIsLimit { return String(format: "hydrogen-alpha under %.0f rayleighs (survey)", l.haR) }
            return String(format: "hydrogen-alpha %.0f rayleighs", l.haR) + " (\(l.haSource.shortLabel))"
        }
        if isRankedOnDust, let d = dust {
            return "\(d.density.label.lowercased()), visual extinction about " + DustMeasure.magnitudes(d.extinction)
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
    /// `narrowbandSkyMu`: the sky D1 and D2 see (less moonlight); nil = `skyMu` for every filter.
    /// `narrowbandMoonMu`: the moonlight inside `narrowbandSkyMu` alone, so D1 and D2 see it per line (audit F16).
    public static func hoursByFilter(level: ResultLevel, rig: Rig, target: Target, skyMu: Double,
                                     narrowbandSkyMu: Double? = nil, narrowbandMoonMu: Double? = nil,
                                     signalTransmission: Double = 1, options: EstimateOptions) -> [ImagingFilter: Double] {
        let signal = target.signal(options: options)
        var out: [ImagingFilter: Double] = [:]
        for f in candidateFilters(emission: signal.isEmission, available: options.filters) {
            let sky = f.isNarrowband ? (narrowbandSkyMu ?? skyMu) : skyMu
            if let h = hours(level: level, rig: rig, filter: f, majorArcmin: target.majArcmin, signal: signal,
                             skyMu: sky, moonSkyMu: f.isNarrowband ? narrowbandMoonMu : nil,
                             signalTransmission: signalTransmission, framesKept: options.framesKept) {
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
    /// continuum targets of its kind by surface brightness (lower is brighter). Nil without a value. The whole
    /// catalog; the target page uses `BrightnessIndex(targets:rig:)` (audit D8).
    public func brightnessPercentile(of t: Target) -> Double? {
        brightnessIndex.percentile(of: t)
    }
}

/// Sorted brightness values, built once per catalog or per rig (audit B20: the percentile was recomputed over
/// every target on each redraw). Only values that are measured or published count: survey upper limits (audit
/// B18) and type defaults (audit D8) are left out and get no percentile. Each line has its own list (D8).
public struct BrightnessIndex: Sendable {
    let lines: [EmissionLine: [Double]]
    let sbByKind: [TargetKind: [Double]]
    /// Measured dark nebulae by ranking extinction (audit D5).
    let darkExtinction: [Double]

    /// `include`: which targets count, e.g. those that frame on the active rig (`init(targets:rig:)`).
    public init(_ targets: [Target], include: (Target) -> Bool = { _ in true }) {
        var lines: [EmissionLine: [Double]] = [:]
        var sb: [TargetKind: [Double]] = [:]
        var dark: [Double] = []
        for t in targets where include(t) {
            if t.isRankedOnDust, let d = t.dust {
                dark.append(d.rankingExtinction)
            } else if let l = t.lineIntensities {
                for line in EmissionLine.allCases {
                    if let v = l.countedValue(line) { lines[line, default: []].append(v) }
                }
            } else if let mu = t.sbV, !t.isBrightnessEstimate {
                sb[t.kind, default: []].append(mu)
            }
        }
        self.lines = lines.mapValues { $0.sorted() }
        sbByKind = sb.mapValues { $0.sorted() }
        darkExtinction = dark.sorted()
    }

    /// Only targets that frame on `rig` (audit D8: an arc-second planetary and a 20° loop aren't comparable).
    public init(targets: [Target], rig: Rig) {
        self.init(targets) { rig.frames($0) }
    }

    /// Number of sorted values strictly below `x`.
    static func countBelow(_ x: Double, in a: [Double]) -> Int {
        var lo = 0, hi = a.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if a[mid] < x { lo = mid + 1 } else { hi = mid }
        }
        return lo
    }

    /// Hα for line targets, surface brightness among the same kind for the rest.
    public func percentile(of t: Target) -> Double? {
        if t.haR != nil { return percentile(of: t, line: .hydrogen) }
        if t.isRankedOnDust, let d = t.dust {
            guard darkExtinction.count > 1 else { return nil }
            return Double(Self.countBelow(d.rankingExtinction, in: darkExtinction)) / Double(darkExtinction.count)
        }
        guard let mu = t.sbV, !t.isBrightnessEstimate, let all = sbByKind[t.kind], all.count > 1 else { return nil }
        // Fainter (larger) surface brightness counts: all minus those at or below mu.
        let atOrBelow = Self.countBelow(mu.nextUp, in: all)
        return Double(all.count - atOrBelow) / Double(all.count)
    }

    /// Share of counted values of `line` below the target's; nil when its own value is a limit or an estimate.
    public func percentile(of t: Target, line: EmissionLine) -> Double? {
        guard let v = t.lineIntensities?.countedValue(line), v.isFinite,
              let all = lines[line], all.count > 1 else { return nil }
        return Double(Self.countBelow(v, in: all)) / Double(all.count)
    }

    /// How many measured dark nebulae the dust percentile is taken over.
    public var darkCount: Int { darkExtinction.count }

    /// How many targets a line's percentile is taken over.
    public func count(_ line: EmissionLine) -> Int { lines[line]?.count ?? 0 }
}
