import Foundation

// Audit package 3 (2026-12-18): how brightness is shown. F5 line summary and tags, F6 four numbers per line,
// D8 percentiles per line among comparable targets, F7 brightness ladder. Display only: nothing here feeds
// the ranking, and nothing estimates hours (Jake, 2026-12-17).

/// The three emission lines the filters pass.
public enum EmissionLine: String, Sendable, CaseIterable, Hashable {
    case hydrogen, oxygen, sulfur

    /// "Hydrogen-alpha", "Oxygen III", "Sulfur II".
    public var name: String {
        switch self {
        case .hydrogen: "Hydrogen-alpha"
        case .oxygen: "Oxygen III"
        case .sulfur: "Sulfur II"
        }
    }

    /// In running text: "hydrogen-alpha", "oxygen", "sulfur".
    public var shortName: String {
        switch self {
        case .hydrogen: "hydrogen-alpha"
        case .oxygen: "oxygen"
        case .sulfur: "sulfur"
        }
    }
}

/// What a shown value is (audit package 3: every value is marked as measured, limit or estimate).
public enum ValueKind: Sendable, Equatable {
    case measured, published, limit, estimate

    public var label: String {
        switch self {
        case .measured: "measured"
        case .published: "published"
        case .limit: "survey limit"
        case .estimate: "estimate"
        }
    }
}

extension LineIntensities {
    public func value(_ line: EmissionLine) -> Double {
        switch line {
        case .hydrogen: haR
        case .oxygen: oiiiR
        case .sulfur: siiR
        }
    }

    public func kind(_ line: EmissionLine) -> ValueKind {
        let pair: (source: RatioSource, limit: Bool)
        switch line {
        case .hydrogen: pair = (haSource, haIsLimit)
        case .oxygen: pair = (oiiiSource, oiiiIsLimit)
        case .sulfur: pair = (siiSource, siiIsLimit)
        }
        if pair.limit { return .limit }
        return switch pair.source {
        case .survey: .measured
        case .literature: .published
        case .typeDefault: .estimate
        }
    }

    /// The value when it counts for comparisons (measured or published), nil for a limit or an estimate.
    public func countedValue(_ line: EmissionLine) -> Double? {
        switch kind(line) {
        case .measured, .published: return value(line)
        case .limit, .estimate: return nil
        }
    }

    /// A line against Hα, when Hα itself is a value (not a limit) above zero.
    public func ratio(_ line: EmissionLine) -> Double? {
        guard !haIsLimit, haR > 0 else { return nil }
        return value(line) / haR
    }
}

/// How strong Hα is inside the outline (mean, rayleighs). Bands sit near the quartiles of the 1,000 targets the
/// narrowband survey measured (18.7, 53.2 and 117.7 rayleighs on the 2026-12-18 catalog), rounded.
public enum HydrogenStrength: Sendable, Equatable, CaseIterable {
    case strong, moderate, faint, veryFaint

    public static let strongFrom = 200.0
    public static let moderateFrom = 50.0
    public static let faintFrom = 15.0

    public init(rayleighs r: Double) {
        self = r >= Self.strongFrom ? .strong : r >= Self.moderateFrom ? .moderate : r >= Self.faintFrom ? .faint : .veryFaint
    }

    public var label: String {
        switch self {
        case .strong: "strong"
        case .moderate: "moderate"
        case .faint: "faint"
        case .veryFaint: "very faint"
        }
    }
}

/// Tags for targets whose oxygen or sulfur is high against Hα (audit F5). Only measured or published ratios
/// earn a tag: a class default (every remnant's sulfur 0.7) would tag a whole type.
public enum LineTag: String, Sendable, CaseIterable, Hashable, Identifiable {
    case oxygenRich, sulfurRich

    public var id: String { rawValue }

    /// [OIII]/Hα at or above this: about the top fifth of the 578 survey ratios (median 0.08).
    public static let oxygenRichRatio = 0.25
    /// [SII]/Hα at or above this: about the top tenth of the 830 survey ratios (median 0.21); remnants and
    /// shock fronts. Read on `Target.sulfurRatio`: above the surroundings where Hα stands out (sulfur options A,
    /// 2026-12-20).
    public static let sulfurRichRatio = 0.35
    /// The object's own sulfur (above its ring) must reach this many rayleighs for the survey's ratio to earn the
    /// tag, so faint patches with a high ratio don't (sulfur options A; six times the survey's 0.5 R noise floor).
    public static let sulfurRichMinR = 3.0

    public var label: String {
        switch self {
        case .oxygenRich: "Oxygen-rich"
        case .sulfurRich: "Sulfur-rich"
        }
    }
}

extension Target {
    /// Tags from measured or published line ratios. Sulfur reads `sulfurRatio`, which needs no Hα value of the
    /// catalog's own: a remnant whose Hα is under the survey's limit is tagged on the least its ratio can be.
    public var lineTags: Set<LineTag> {
        guard let l = lineIntensities else { return [] }
        var tags: Set<LineTag> = []
        if l.kind(.hydrogen) != .estimate, l.countedValue(.oxygen) != nil, let r = l.ratio(.oxygen), r >= LineTag.oxygenRichRatio {
            tags.insert(.oxygenRich)
        }
        // As before, a target whose Hα is a class guess earns no tag, except a radio remnant: its survey values are
        // its own light above the ring, and its ratio is the least it can be.
        if l.kind(.hydrogen) != .estimate || isRadioRemnant, isSulfurRich { tags.insert(.sulfurRich) }
        return tags
    }

    /// [SII]/Hα at or above 0.35, and for a survey ratio at least 3 rayleighs of the object's own sulfur.
    public var isSulfurRich: Bool {
        guard let r = sulfurRatio, r.value >= LineTag.sulfurRichRatio else { return false }
        return r.basis == .published || (r.ownSulfurR ?? 0) >= LineTag.sulfurRichMinR
    }

    /// One line in words (audit F5, replaces "Suggested filter", B11): "Hydrogen-alpha strong, oxygen 4% of it,
    /// sulfur 26%". Limits read "under", estimates "about"; nil for continuum targets.
    public var lineSummary: String? {
        guard let l = lineIntensities else { return nil }
        // Measured sulfur beside an Hα that is only a limit or a guess reads in rayleighs (sulfur options A).
        let sulfurAlone = surveySulfurR.map { "sulfur " + LineIntensities.value($0, source: .survey, isLimit: false) + " rayleighs" }
        if l.haIsLimit {
            return "The survey didn't detect it: hydrogen-alpha under " + LineIntensities.value(l.haR, source: l.haSource, isLimit: false)
                + " rayleighs" + (sulfurAlone.map { ", " + $0 } ?? "")
        }
        let ha = "Hydrogen-alpha " + HydrogenStrength(rayleighs: l.haR).label + (l.kind(.hydrogen) == .estimate ? " (estimate)" : "")
        guard l.haR > 0 else { return ha }
        func percent(_ pct: Double) -> String { pct >= 1 ? String(format: "%.0f%%", pct) : String(format: "%.1f%%", pct) }
        func share(_ line: EmissionLine) -> String {
            let n = percent(l.value(line) / l.haR * 100)
            return switch l.kind(line) {
            case .limit: "under " + n
            case .estimate: "about " + n
            case .measured, .published: n
            }
        }
        let sulfur: String
        if l.kind(.hydrogen) == .estimate, let sulfurAlone {
            sulfur = sulfurAlone
        } else if let r = sulfurRatio {
            sulfur = switch r.basis {
            case .aboveSurroundings: "sulfur " + percent(r.value * 100) + " above the surroundings"
            case .atLeast: "sulfur at least " + percent(r.value * 100)
            case .outline, .published: "sulfur " + percent(r.value * 100)
            }
        } else {
            sulfur = "sulfur " + share(.sulfur)
        }
        return ha + ", oxygen " + share(.oxygen) + " of it, " + sulfur
    }

    /// Four numbers per line where the narrowband survey measured the target (audit F6, D3, D4): the mean in the
    /// outline, the mean above the ring around it, the median ("typical") and the 90th percentile ("bright
    /// parts", Hα and sulfur). Empty for targets the survey didn't measure. A line the survey didn't detect shows only its limit.
    public var lineStatistics: [LineStatistics] {
        // A radio remnant whose Hα the survey couldn't separate still shows its measured sulfur (sulfur options A).
        guard isSurveyMeasured || (isRadioRemnant && surveySulfurR != nil), let s = survey, s.source == .nsns,
              let l = lineIntensities else { return [] }
        // A radio remnant's survey values are already the excess over the ring.
        let excess = !isRadioRemnant
        func stats(_ line: EmissionLine, mean: Double?, median: Double?, background: Double?, p90: Double?,
                   scale: Double = 1) -> LineStatistics {
            let kind = l.kind(line)
            guard kind == .measured, let mean else {
                return LineStatistics(line: line, kind: kind, outline: l.value(line))
            }
            return LineStatistics(line: line, kind: kind, outline: mean * scale,
                                  aboveSurroundings: excess ? background.map { (mean - $0) * scale } : nil,
                                  typical: median.map { $0 * scale }, brightParts: p90.map { $0 * scale })
        }
        return [
            stats(.hydrogen, mean: s.haR, median: s.haMedianR, background: s.haBackgroundR, p90: s.haP90R),
            stats(.oxygen, mean: s.oiiiR, median: s.oiiiMedianR, background: s.oiiiBackgroundR, p90: nil),
            stats(.sulfur, mean: s.siiR, median: s.siiMedianR, background: s.siiBackgroundR, p90: s.siiP90R,
                  scale: SurveyEmission.siiCalibration),
        ]
    }
}

/// One line's numbers for the target page (audit F6). Rayleighs.
public struct LineStatistics: Sendable, Equatable, Identifiable {
    public let line: EmissionLine
    public let kind: ValueKind
    /// Mean over the outline: the sight line, as the rows and the ranking use it.
    public let outline: Double
    /// Mean minus the ring's median: the object above the Milky Way's glow around it. Negative or zero means the
    /// survey sees nothing above the surroundings.
    public let aboveSurroundings: Double?
    /// Median over the outline.
    public let typical: Double?
    /// 90th percentile over the outline (Hα and sulfur; sulfur options A).
    public let brightParts: Double?

    public var id: EmissionLine { line }

    public init(line: EmissionLine, kind: ValueKind, outline: Double, aboveSurroundings: Double? = nil,
                typical: Double? = nil, brightParts: Double? = nil) {
        self.line = line
        self.kind = kind
        self.outline = outline
        self.aboveSurroundings = aboveSurroundings
        self.typical = typical
        self.brightParts = brightParts
    }

    /// "650", "4.2", "under 3.2", "none" (nothing above the surroundings), "—" (no value).
    public static func text(_ r: Double?, kind: ValueKind = .measured, excess: Bool = false) -> String {
        guard let r, r.isFinite else { return "—" }
        if excess && r <= 0 { return "none" }
        return LineIntensities.value(r, source: kind == .estimate ? .typeDefault : .survey, isLimit: kind == .limit)
    }
}

extension Rig {
    /// The target frames on this rig as a single field or a mosaic of up to twice the long side: the same rule
    /// that hides targets as too small or too large in the ranked list.
    public func frames(_ t: Target) -> Bool {
        Scorer.framing(fill: t.majArcmin / (fovShortDeg * 60), longSideFill: t.majArcmin / (fovLongDeg * 60)) != nil
    }
}

/// A target among a dozen known ones, with Jake's own finished integrations beside them (audit F7; Jake,
/// 2026-12-17: display only, never feeds ranking, filter choice or any estimate).
public struct LadderRung: Sendable, Identifiable {
    public let target: Target
    /// Hα mean in rayleighs on the line ladder; surface brightness on the galaxy ladder.
    public let value: Double
    public let kind: ValueKind
    public let isReference: Bool
    public let isCurrent: Bool
    /// Jake's results for this target, newest first.
    public let results: [IntegrationResult]

    public var id: String { target.id }
}

public enum BrightnessLadder {
    public enum Scale: Sendable { case hydrogen, surfaceBrightness }

    /// Well-known northern line targets from 9 to about 2,000 rayleighs of Hα (2026-12-18 catalog).
    public static let lineReferences = ["M42", "NGC7000", "NGC2237", "NGC6888", "NGC1499", "IC1396", "NGC6992", "IC1805",
                                        "Sh2-132", "IC443", "Sh2-129", "NGC6960", "Sh2-240", "HFG1"]
    /// Well-known galaxies from μV 22.0 to 23.4.
    public static let galaxyReferences = ["M81", "M51", "M33", "M31", "M101", "NGC891"]

    public static func scale(for t: Target) -> Scale? {
        if t.lineIntensities != nil { return .hydrogen }
        if t.kind == .galaxy, t.sbV != nil { return .surfaceBrightness }
        return nil
    }

    /// The ladder for `target`, brightest first: the references, every target with a logged result on the same
    /// scale, and the target itself. Nil when the target has no scale (clusters, dark and reflection nebulae).
    public static func rungs(for target: Target, results: [IntegrationResult],
                             lookup: (String) -> Target?) -> [LadderRung]? {
        guard let scale = scale(for: target) else { return nil }
        let references = Set(scale == .hydrogen ? lineReferences : galaxyReferences)
        let byTarget = Dictionary(grouping: results, by: \.targetID)
        var ids = references.union(byTarget.keys)
        ids.insert(target.id)
        var rungs: [LadderRung] = []
        for id in ids {
            guard let t = id == target.id ? target : lookup(id), Self.scale(for: t) == scale else { continue }
            let value: Double, kind: ValueKind
            switch scale {
            case .hydrogen:
                guard let l = t.lineIntensities else { continue }
                value = l.haR
                kind = l.kind(.hydrogen)
            case .surfaceBrightness:
                guard let mu = t.sbV else { continue }
                value = mu
                kind = t.isBrightnessEstimate ? .estimate : .published
            }
            // A reference shown only with a real value; the target itself and logged targets always.
            if id != target.id, byTarget[id] == nil, kind == .limit || kind == .estimate { continue }
            rungs.append(LadderRung(target: t, value: value, kind: kind, isReference: references.contains(id),
                                    isCurrent: id == target.id,
                                    results: (byTarget[id] ?? []).sorted { $0.date > $1.date }))
        }
        return rungs.sorted { a, b in
            if a.value != b.value { return scale == .hydrogen ? a.value > b.value : a.value < b.value }
            return a.target.id < b.target.id
        }
    }

    /// The rungs just above and below the target (brighter, fainter), for one line on the target page.
    public static func neighbours(in rungs: [LadderRung]) -> (brighter: LadderRung?, fainter: LadderRung?) {
        guard let i = rungs.firstIndex(where: \.isCurrent) else { return (nil, nil) }
        return (i > 0 ? rungs[i - 1] : nil, i + 1 < rungs.count ? rungs[i + 1] : nil)
    }
}
