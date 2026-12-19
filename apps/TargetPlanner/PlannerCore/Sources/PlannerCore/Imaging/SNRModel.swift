import Foundation

/// The imaging filters (spec, Filters). There is no unfiltered option.
public enum ImagingFilter: String, Codable, Sendable, CaseIterable, Identifiable {
    case lQuad = "L-Quad"
    case d1 = "D1"
    case d2 = "D2"
    /// True broadband (Jake, 2026-12-16: replaces the L-Quad in the wheel).
    case uvIRCut = "UV/IR cut"
    /// 807 to 1000 nm. Plans and logging only: the hour model has no estimate for it.
    case irPass = "IR pass"

    public var id: String { rawValue }
    public var isNarrowband: Bool { self == .d1 || self == .d2 }
    /// The hour model covers it (everything but the IR pass).
    public var hasModel: Bool { self != .irPass }
}

/// Result levels: SNR on one resolution element at a fraction of a reference surface brightness.
public enum ResultLevel: String, Codable, Sendable, CaseIterable {
    case usable, clean, deep

    /// (signal-to-noise, fraction of the reference brightness). Spec levels (outline mean): Usable 5 at the
    /// mean, Clean 10 at 40%, Deep 5 at 10%. Typical-brightness levels (emission targets, Jake 2026-12-17):
    /// Usable 5 and Clean 10 at the typical brightness, Deep 5 at a quarter of it (4 × Clean's hours).
    public func requirement(typical: Bool) -> (snr: Double, fraction: Double) {
        guard typical else { return (snr, brightnessFraction) }
        switch self {
        case .usable: return (5, 1)
        case .clean: return (10, 1)
        case .deep: return (5, 0.25)
        }
    }

    public var snr: Double { self == .clean ? 10 : 5 }
    public var brightnessFraction: Double {
        switch self {
        case .usable: 1
        case .clean: 0.4
        case .deep: 0.1
        }
    }
}

/// What a target emits, as the model needs it. Emission targets give line intensities (rayleighs);
/// continuum targets give a mean V surface brightness.
public struct TargetSignal: Sendable, Equatable {
    public var haR: Double?
    public var oiiiRatio: Double
    public var siiRatio: Double
    public var muV: Double?
    /// `haR` is the typical (median) brightness, so the typical-brightness levels apply.
    public var typical: Bool
    /// Resolution element override (arc-seconds); nil = the size rule.
    public var elementArcsec: Double?

    public init(haR: Double? = nil, oiiiRatio: Double = 0, siiRatio: Double = 0, muV: Double? = nil,
                typical: Bool = false, elementArcsec: Double? = nil) {
        self.haR = haR
        self.oiiiRatio = oiiiRatio
        self.siiRatio = siiRatio
        self.muV = muV
        self.typical = typical
        self.elementArcsec = elementArcsec
    }

    public var isEmission: Bool { haR != nil }
}

/// Stacked-SNR integration-time model (spec, Integration-time estimator). Reproduces the spec's
/// reference table within 0.3% (tests). Hβ, which only the L-Quad passes, is taken as Hα / 2.86
/// (case B); the spec gives no ratio for it.
public enum SNRModel {
    static let photonsV0 = 1.008e4          // photons s⁻¹ cm⁻² nm⁻¹ at V = 0
    static let rayleigh = 1.87e-6           // photons s⁻¹ cm⁻² arcsec⁻² per rayleigh
    static let tau = 0.90                   // optics
    /// Spec default: 0.85 for dither and download overhead × 0.90 for rejected subs. Adjustable in Settings
    /// (Jake, 2026-12-13: he rarely loses frames).
    public static let defaultFramesKept = 0.85 * 0.90

    enum Line { case ha, oiii, sii, hb }

    /// Wavelengths for the per-line moonlight (audit F16).
    static func nm(_ line: Line) -> Double {
        switch line {
        case .ha: MoonLines.hydrogenAlphaNM
        case .oiii: MoonLines.oxygenNM
        case .sii: MoonLines.sulfurNM
        case .hb: MoonLines.hydrogenBetaNM
        }
    }
    static func eta(_ line: Line) -> Double {
        switch line {
        case .ha: 0.167
        case .oiii: 0.436
        case .sii: 0.151
        case .hb: 0.360
        }
    }

    /// (line, bandwidth nm, filter transmission) for the narrowband filters.
    static func bands(_ filter: ImagingFilter) -> [(Line, Double, Double)] {
        switch filter {
        case .d1: [(.ha, 8.5, 0.85), (.oiii, 6.5, 0.85)]
        case .d2: [(.sii, 8.5, 0.85), (.oiii, 6.5, 0.85)]
        case .lQuad, .uvIRCut, .irPass: []
        }
    }

    static let lQuadBandwidth = 170.0
    static let lQuadContinuumEta = 0.23
    static let lQuadLineT = 0.92

    /// Broadband filters: (bandwidth nm, continuum efficiency, line transmission). The UV/IR cut passes
    /// 400 to 700 nm with the L-Quad's mean efficiency.
    static func broadband(_ filter: ImagingFilter) -> (bandwidth: Double, eta: Double, lineT: Double)? {
        switch filter {
        case .lQuad: (lQuadBandwidth, lQuadContinuumEta, lQuadLineT)
        case .uvIRCut: (300, lQuadContinuumEta, 0.95)
        default: nil
        }
    }

    /// Typical (median) over mean Hα inside an outline: the survey's median over 1,113 well-measured targets.
    public static let typicalOverMean = 0.95

    /// Side of the resolution element in arc-seconds.
    public static func elementArcsec(majorArcmin: Double, rig: Rig) -> Double {
        min(max(majorArcmin * 60 / 200, 4 * rig.pixelScale), 30)
    }

    /// Hours to reach `level`, or nil when the filter passes none of the target's light.
    /// `signalTransmission` (≤ 1) applies extra extinction to the target only (transparency).
    /// `moonSkyMu`: the moonlight inside `skyMu` on its own (V mag/arcsec²). With it, D1 and D2 bands see that part
    /// at each line's own strength (`MoonLines`, audit F16); without it every band sees the V-band sky.
    public static func hours(level: ResultLevel, rig: Rig, filter: ImagingFilter, majorArcmin: Double,
                             signal: TargetSignal, skyMu: Double, moonSkyMu: Double? = nil, signalTransmission: Double = 1,
                             framesKept: Double = defaultFramesKept) -> Double? {
        let e = signal.elementArcsec ?? elementArcsec(majorArcmin: majorArcmin, rig: rig)
        let omega = e * e
        let area = rig.areaCm2
        let nPx = pow(e / rig.pixelScale, 2)
        let common = omega * area * tau
        let skyPerNm = photonsV0 * pow(10, -0.4 * skyMu)

        var sky = 0.0
        var s0 = 0.0
        if let b = broadband(filter) {
            sky = skyPerNm * common * b.bandwidth * b.eta
            if let mu = signal.muV {
                s0 += photonsV0 * pow(10, -0.4 * mu) * common * b.bandwidth * b.eta
            }
            if let ha = signal.haR {
                let lines: [(Line, Double)] = [(.ha, ha), (.oiii, ha * signal.oiiiRatio),
                                               (.sii, ha * signal.siiRatio), (.hb, ha / 2.86)]
                for (line, r) in lines where r > 0 {
                    s0 += r * rayleigh * common * b.lineT * eta(line)
                }
            }
        } else {
            let total = pow(10, -0.4 * skyMu), moon = moonSkyMu.map { min(pow(10, -0.4 * $0), total) } ?? 0
            for (line, bw, t) in bands(filter) {
                let perNm = moonSkyMu == nil ? skyPerNm
                    : photonsV0 * (total - moon + moon * MoonLines.factor(nm: nm(line)))
                sky += perNm * common * bw * t * eta(line)
                guard let ha = signal.haR else { continue }
                let r: Double = switch line {
                case .ha: ha
                case .oiii: ha * signal.oiiiRatio
                case .sii: ha * signal.siiRatio
                case .hb: 0
                }
                if r > 0 { s0 += r * rayleigh * common * t * eta(line) }
            }
        }
        let need = level.requirement(typical: signal.typical)
        let s = s0 * need.fraction * signalTransmission
        guard s > 0 else { return nil }
        let noise = s + sky + nPx * rig.darkCurrent + nPx * rig.readNoise * rig.readNoise / rig.subSeconds
        let seconds = need.snr * need.snr * noise / (s * s) / max(framesKept, 0.05)
        return seconds / 3600
    }

    /// How much of the V-band moonlight a filter sees for this target (audit F16): each band's line factor, weighted by
    /// the share of the target's signal in that band (by the band's sky share when the target gives none). 1 for
    /// broadband filters. Plans scale the Moon's light on D1 and D2 blocks by this times the moonlight setting.
    public static func moonFactor(_ filter: ImagingFilter, signal: TargetSignal?) -> Double {
        let b = bands(filter)
        guard !b.isEmpty else { return 1 }
        var wSum = 0.0, fSum = 0.0
        for (line, _, t) in b {
            var w = 0.0
            if let ha = signal?.haR, ha > 0 {
                let r: Double = switch line {
                case .ha: ha
                case .oiii: ha * (signal?.oiiiRatio ?? 0)
                case .sii: ha * (signal?.siiRatio ?? 0)
                case .hb: 0
                }
                w = r * t * eta(line)
            }
            wSum += w
            fSum += w * MoonLines.factor(nm: nm(line))
        }
        if wSum > 0 { return fSum / wSum }
        for (line, bw, t) in b {
            let w = bw * t * eta(line)
            wSum += w
            fSum += w * MoonLines.factor(nm: nm(line))
        }
        return wSum > 0 ? fSum / wSum : 1
    }

    /// Filters the model tries for a target (spec, Scoring: filter choice).
    /// Ties keep this order. `available`: the filters in the wheel (nil: all).
    public static func candidateFilters(emission: Bool, available: Set<ImagingFilter>? = nil) -> [ImagingFilter] {
        let all: [ImagingFilter] = emission ? [.d1, .d2, .uvIRCut, .lQuad] : [.uvIRCut, .lQuad]
        return available.map { a in all.filter { a.contains($0) } } ?? all
    }

    /// The filter with the fewest hours to `level`, and those hours.
    public static func bestFilter(level: ResultLevel, rig: Rig, majorArcmin: Double, signal: TargetSignal,
                                  skyMu: Double, signalTransmission: Double = 1) -> (filter: ImagingFilter, hours: Double)? {
        var best: (ImagingFilter, Double)?
        for f in candidateFilters(emission: signal.isEmission) {
            guard let h = hours(level: level, rig: rig, filter: f, majorArcmin: majorArcmin, signal: signal,
                                skyMu: skyMu, signalTransmission: signalTransmission) else { continue }
            if best == nil || h < best!.1 { best = (f, h) }
        }
        return best.map { (filter: $0.0, hours: $0.1) }
    }
}
