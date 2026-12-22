import Foundation

/// Per-target status (spec, Settings model: History). Shortlist (feature audit FS3) marks a target wanted next; it
/// changes nothing in the ranking. In progress raises the score a little; Done and Skip hide the target.
public enum TargetFlag: String, Codable, Sendable, CaseIterable {
    case shortlist, inProgress, done, skip

    public var label: String {
        switch self {
        case .shortlist: "Shortlist"
        case .inProgress: "In progress"
        case .done: "Done"
        case .skip: "Skip"
        }
    }
}

/// Why a target is left out of the ranked list ("show hidden" brings these back).
public enum HiddenReason: String, Sendable {
    case notUp, shortWindow, tooSmall, tooLarge, done, skip
    /// "From now" (audit F1): not above the horizon for what is left of the night.
    case notUpRestOfNight

    public var label: String {
        switch self {
        case .notUp: "Not above your horizon tonight"
        case .notUpRestOfNight: "Not above your horizon for the rest of tonight"
        case .shortWindow: "Shorter than your minimum window"
        case .tooSmall: "Too small for this rig"
        case .tooLarge: "Too large for this rig, even as a mosaic"
        case .done: "Marked done"
        case .skip: "Marked skip"
        }
    }
}

/// What one target does over one night, independent of the rig. Built once per (site, night) and
/// reused for every rig, so switching rigs re-ranks without redoing the positions.
public struct TrackSummary: Sendable {
    public let targetIndex: Int
    /// U: Σ 5 min × altitude weight × cloud weight.
    public let usableMinutes: Double
    /// The same without clouds (time above the profile).
    public let upMinutes: Double
    /// Weighted mean sky at the target along the usable track (flux mean), V mag/arcsec².
    public let skyMu: Double?
    /// The same without the moon.
    public let skyMuNoMoon: Double?
    /// Weighted mean of the transparency extinction on the target signal (1 = none).
    public let transmission: Double
    /// Weighted mean Astrospheric seeing (1–5) where the forecast gives one.
    public let seeing: Double?
    /// Weighted mean Moon–target separation while the Moon is up, degrees.
    public let moonSeparation: Double?
    /// Highest apparent altitude in the dark window.
    public let maxAltitude: Double
    /// Meridian transit nearest the middle of the night.
    public let transit: Date?
    /// Summed from a start time, not the whole dark window ("From now", audit F1).
    public var partial: Bool = false

    /// Mean sky with only `moonScale` of the Moon's added light (both means are flux means over the same
    /// weights, so this is exact). D1 and D2 use `narrowbandMoonlight` of it, like plans (audit B8).
    public func skyMu(moonScale: Double) -> Double? {
        guard let withMoon = skyMu, let noMoon = skyMuNoMoon else { return skyMu }
        let fm = pow(10, -0.4 * withMoon), fn = pow(10, -0.4 * noMoon)
        return -2.5 * log10(fn + min(max(moonScale, 0), 1) * max(fm - fn, 0))
    }

    /// The Moon's added light alone at `moonScale` (V mag/arcsec²); nil when it adds none (audit F16).
    public func moonMu(moonScale: Double) -> Double? {
        guard let withMoon = skyMu, let noMoon = skyMuNoMoon else { return nil }
        let added = min(max(moonScale, 0), 1) * max(pow(10, -0.4 * withMoon) - pow(10, -0.4 * noMoon), 0)
        return added > 0 ? -2.5 * log10(added) : nil
    }
}

/// One row of the ranked list for the active rig.
public struct ScoredTarget: Sendable, Identifiable {
    public var id: String { target.id }
    public let target: Target
    public let track: TrackSummary
    public let score: Double
    public let t: Double
    public let f: Double
    public let c: Double
    public let s: Double
    public let h: Double
    public let fill: Double
    public let mosaic: Bool
    public let filter: ImagingFilter?
    /// The model's hours to "Clean" with `filter` under tonight's mean sky. Ranking only (brightness factor,
    /// filter choice, ties); the app doesn't show it (Jake, 2026-12-17).
    public let cleanHours: Double?
    /// The model's hours with every filter that passes the target's light (ranking only, like `cleanHours`).
    public let cleanByFilter: [ImagingFilter: Double]
    /// The suggested mosaic this row is scored on (mosaics on for the rig and the target needs one).
    public var mosaicSpec: MosaicSpec? = nil
    public let hidden: HiddenReason?
    public let reason: String

    public var usableHours: Double { track.usableMinutes / 60 }
}

/// Spec, Scoring for the ranked list: Score = 100 · T^0.35 · F^0.25 · C^0.30 · S^0.10 · (1 + H).
public enum Scorer {
    public static let cloudTransparency = 27.0
    /// C is scaled by this when the target's brightness is a type default rather than a catalog value
    /// (most dark nebulae, faint LBN, Abell PNe), so guesses don't crowd out measured targets.
    public static let estimatePenalty = 0.5
    /// Share of the Moon's added sky brightness that counts against a D1 or D2 block when planning (Jake,
    /// 2026-12-16: the dual-band filters cut moonglow well). Adjustable in Settings.
    public static let narrowbandMoonlight = 0.25
    static let weights = (t: 0.35, f: 0.25, c: 0.30, s: 0.10)

    /// Cloud weight from cloud cover %: 1 at ≤ 10, 0 at ≥ 60, linear between.
    public static func cloudWeight(_ cc: Double) -> Double {
        min(max((60 - cc) / 50, 0), 1)
    }

    /// Altitude weight: 0 at or below the profile, 1 from 10° above it.
    public static func altitudeWeight(altitude: Double, limit: Double) -> Double {
        min(max((altitude - limit) / 10, 0), 1)
    }

    public static func timeFactor(usableMinutes: Double) -> Double { min(usableMinutes / 240, 1) }

    /// F and the mosaic tag; nil when the target is hidden for size.
    public static func framing(fill: Double, longSideFill: Double) -> (f: Double, mosaic: Bool)? {
        if fill < 0.04 { return nil }
        if fill <= 0.30 { return (pow(fill / 0.30, 0.6), false) }
        if fill <= 0.85 { return (1, false) }
        if longSideFill <= 1 { return (0.8, false) }
        if longSideFill <= 2 { return (0.35, true) }
        return nil
    }

    /// C from hours to Clean: 1 at ≤ 2 h, 0 at ≥ 150 h, linear in log10(h).
    public static func brightnessFactor(cleanHours h: Double) -> Double {
        if h <= 2 { return 1 }
        if h >= 150 { return 0 }
        return 1 - (log10(h) - log10(2.0)) / (log10(150.0) - log10(2.0))
    }

    /// S from mean seeing (0 → 0.4, 5 → 1).
    public static func seeingFactor(_ seeing: Double) -> Double { 0.4 + 0.12 * min(max(seeing, 0), 5) }

    /// Rigs where seeing limits small targets. The spec names the RC6 (0.83″/px); any rig finer than
    /// 1.5″/px counts, so an edited or added long-focus rig behaves the same.
    public static func isSeeingLimited(_ rig: Rig) -> Bool { rig.pixelScale < 1.5 }

    public static func score(t: Double, f: Double, c: Double, s: Double, h: Double) -> Double {
        min(100, 100 * pow(t, weights.t) * pow(f, weights.f) * pow(c, weights.c) * pow(s, weights.s) * (1 + h))
    }

    /// Scores one target for a rig.
    /// `estimatePenalty` scales C for targets with a default brightness (1 = rank them as the spec does).
    public static func score(_ target: Target, track: TrackSummary, rig: Rig, flag: TargetFlag?,
                             moonIllumination: Double, minimumWindowMinutes: Double = 60,
                             estimatePenalty: Double = Scorer.estimatePenalty,
                             options: EstimateOptions = EstimateOptions()) -> ScoredTarget {
        let shortSide = rig.fovShortDeg * 60
        let longSide = rig.fovLongDeg * 60
        let fill = target.majArcmin / shortSide
        var framed = framing(fill: fill, longSideFill: target.majArcmin / longSide)
        // Spec, Phase 5: with mosaics on, a target larger than the field is scored on its mosaic's fill.
        var mosaicSpec: MosaicSpec?
        if options.mosaicRigIDs.contains(rig.id), target.majArcmin > longSide,
           let spec = Mosaic.suggest(for: target, rig: rig), spec.panels > 1 {
            let m = Mosaic.fill(spec, rig: rig, target: target)
            framed = (framing(fill: m.fill, longSideFill: m.longSideFill)?.f ?? 0.35, true)
            mosaicSpec = spec
        }

        let t = timeFactor(usableMinutes: track.usableMinutes)
        let f = framed?.f ?? 0

        var filter: ImagingFilter?
        var clean: Double?
        var rankHours: Double?
        var byFilter: [ImagingFilter: Double] = [:]
        if let sky = track.skyMu {
            // D1 and D2 see only part of the moonlight, as in plans (audit B8, Jake 2026-12-17).
            byFilter = SNRModel.hoursByFilter(level: .clean, rig: rig, target: target, skyMu: sky,
                                              narrowbandSkyMu: track.skyMu(moonScale: options.narrowbandMoonlight),
                                              narrowbandMoonMu: track.moonMu(moonScale: options.narrowbandMoonlight),
                                              signalTransmission: track.transmission, options: options)
            if let mosaicSpec { byFilter = byFilter.mapValues { $0 * Double(mosaicSpec.panels) } }
            // Fewest hours wins; ties keep the order D1, D2, UV/IR cut, L-Quad. Only filters in the wheel.
            for f in SNRModel.candidateFilters(emission: target.haR != nil, available: options.filters) {
                if let h = byFilter[f], clean == nil || h < clean! { filter = f; clean = h }
            }
            rankHours = clean
        }
        var c: Double
        if target.kind.isCluster {
            c = 0.9
        } else if let rankHours {
            c = brightnessFactor(cleanHours: rankHours)
        } else {
            c = 0
        }
        // Type defaults and survey upper limits (audit B18: a limit is not a measurement) rank lower alike.
        if target.isBrightnessUncertain { c *= estimatePenalty }
        let s: Double = (isSeeingLimited(rig) && target.majArcmin < 10 && track.seeing != nil)
            ? seeingFactor(track.seeing!) : 1
        let h = flag == .inProgress ? 0.15 : 0

        var hidden: HiddenReason?
        if flag == .done { hidden = .done }
        else if flag == .skip { hidden = .skip }
        else if track.upMinutes <= 0 { hidden = track.partial ? .notUpRestOfNight : .notUp }
        else if framed == nil { hidden = fill < 0.04 ? .tooSmall : .tooLarge }
        else if track.upMinutes < minimumWindowMinutes { hidden = .shortWindow }

        let value = score(t: t, f: f, c: c, s: s, h: h)
        let reason = reasonLine(target: target, track: track, t: t, f: f, c: c, s: s, fill: fill,
                                estimatePenalty: estimatePenalty, narrowbandMoonlight: options.narrowbandMoonlight,
                                mosaic: framed?.mosaic ?? false, filter: filter, cleanHours: clean,
                                moonIllumination: moonIllumination, hidden: hidden)
        var row = ScoredTarget(target: target, track: track, score: value, t: t, f: f, c: c, s: s, h: h, fill: fill,
                               mosaic: framed?.mosaic ?? false, filter: filter, cleanHours: clean,
                               cleanByFilter: byFilter, hidden: hidden, reason: reason)
        row.mosaicSpec = mosaicSpec
        return row
    }

    /// One line from the weakest factor (spec, Row display).
    static func reasonLine(target: Target, track: TrackSummary, t: Double, f: Double, c: Double, s: Double,
                           fill: Double, estimatePenalty: Double, narrowbandMoonlight: Double = 1, mosaic: Bool,
                           filter: ImagingFilter?, cleanHours: Double?,
                           moonIllumination: Double, hidden: HiddenReason?) -> String {
        if let hidden { return hidden.label }
        let hours = String(format: "%.1f hours", track.usableMinutes / 60)
        let moonUp = track.moonSeparation != nil
        // The Moon as the chosen filter sees it (audit B8): D1 and D2 count only part of it.
        let skyForFilter = filter?.isNarrowband == true ? track.skyMu(moonScale: narrowbandMoonlight) : track.skyMu
        let moonMatters = moonUp && (track.skyMuNoMoon ?? 0) - (skyForFilter ?? 0) > 0.25
        let moon = moonMatters
            ? String(format: "Moon %.0f%% at %.0f° away", moonIllumination * 100, track.moonSeparation ?? 0) : nil

        let parts: [(String, Double)] = [("T", pow(t, weights.t)), ("F", pow(f, weights.f)),
                                         // Clusters have a fixed C; it never explains their rank.
                                         ("C", target.kind.isCluster ? 1 : pow(c, weights.c)),
                                         ("S", pow(s, weights.s))]
        let weakest = parts.min { $0.1 < $1.1 }!
        // No filter named (audit B11: the model's pick carried no information for emission targets).
        if weakest.1 >= 0.97 { return "Up \(hours) in a good window" }
        switch weakest.0 {
        case "T":
            if track.usableMinutes < track.upMinutes * 0.6 { return "Clouds cut it to \(hours) usable" }
            return "Above your horizon for only \(hours)"
        case "F":
            if mosaic { return "Larger than the field; mosaic" }
            if fill > 0.85 { return "Tight fit in the field" }
            return String(format: "Small in this field (%.0f%% fill)", fill * 100)
        case "C":
            if let moon {
                return filter?.isNarrowband == true ? "\(moon); narrowband only" : moon
            }
            if target.isBrightnessEstimate && estimatePenalty < 1 {
                return "Brightness is a type default, not measured; ranked lower"
            }
            if target.haIsUpperLimit && estimatePenalty < 1 {
                return "Survey didn't detect it, so brightness is only an upper limit; ranked lower"
            }
            if let phrase = target.brightnessPhrase {
                return "Faint for this sky: \(phrase)"
            }
            return "Too faint for this sky"
        default:
            return String(format: "Seeing %.1f of 5 for a small target", track.seeing ?? 0)
        }
    }

    public static func formatHours(_ h: Double) -> String {
        if h < 0.5 { return "under half an hour" }
        if h > 150 { return "over 150 hours" }
        return h < 10 ? String(format: "%.1f hours", h) : String(format: "%.0f hours", h)
    }
}

/// The rig-independent part of the ranking for one (site, night): a TrackSummary per target.
public struct NightTracks: Sendable {
    public let context: NightContext
    public let targets: [Target]
    public let summaries: [TrackSummary]
    /// First step counted: 0 for the whole night, later with "From now" (audit F1). Equal to the number of steps
    /// once the dark window is over.
    public let startStep: Int

    /// `from`: count only steps from this time on ("From now", audit F1); nil or a time before dusk = the whole night.
    public init(context: NightContext, targets: [Target], from: Date? = nil) {
        self.context = context
        self.targets = targets
        let start = from.map { context.stepIndex(atOrAfter: $0) } ?? 0
        startStep = start
        let prep = StepPrep(context)
        // Each target's track is independent of the others: worked out on every core, in the same order (C14).
        summaries = Parallel.map(targets.count) { prep.summary(for: targets[$0], index: $0, from: start) }
    }

    /// Whether only part of the night counts.
    public var isPartial: Bool { startStep > 0 }

    /// Ranked rows for a rig; hidden rows are left out unless `includeHidden`.
    public func ranked(rig: Rig, flags: [String: TargetFlag] = [:], minimumWindowMinutes: Double = 60,
                       includeHidden: Bool = false, estimatePenalty: Double = Scorer.estimatePenalty,
                       options: EstimateOptions = EstimateOptions()) -> [ScoredTarget] {
        var rows: [ScoredTarget] = []
        rows.reserveCapacity(includeHidden ? targets.count : 2_000)
        for (i, target) in targets.enumerated() {
            let flag = flags[target.id]
            let track = summaries[i]
            if !includeHidden && (track.upMinutes <= 0 || flag == .done || flag == .skip) { continue }
            let row = Scorer.score(target, track: track, rig: rig, flag: flag,
                                   moonIllumination: context.moonIllumination,
                                   minimumWindowMinutes: minimumWindowMinutes, estimatePenalty: estimatePenalty,
                                   options: options)
            if row.hidden == nil || includeHidden { rows.append(row) }
        }
        // Many targets reach 100 on a wide field; among equal scores, fewer hours to Clean first.
        rows.sort { a, b in
            let sa = (a.score * 10).rounded(), sb = (b.score * 10).rounded()
            if sa != sb { return sa > sb }
            return (a.cleanHours ?? .infinity) < (b.cleanHours ?? .infinity)
        }
        return rows
    }

    public func scored(_ target: Target, rig: Rig, flag: TargetFlag?, minimumWindowMinutes: Double = 60,
                       estimatePenalty: Double = Scorer.estimatePenalty,
                       options: EstimateOptions = EstimateOptions()) -> ScoredTarget? {
        guard let i = targets.firstIndex(where: { $0.id == target.id }) else { return nil }
        return Scorer.score(target, track: summaries[i], rig: rig, flag: flag,
                            moonIllumination: context.moonIllumination, minimumWindowMinutes: minimumWindowMinutes,
                            estimatePenalty: estimatePenalty, options: options)
    }
}

/// A point on a target's altitude curve (target detail).
public struct CurvePoint: Sendable {
    public let date: Date
    public let altitude: Double
    public let azimuth: Double
    public let horizon: Double
    public let moonAltitude: Double
    public let moonSeparation: Double
}

extension NightTracks {
    /// Altitude, azimuth, horizon limit and Moon for every dark step.
    public static func curve(for target: Target, in context: NightContext) -> [CurvePoint] {
        let prep = StepPrep(context)
        let p = prep.apparentPlace(target)
        let sd = AstroMath.sind(p.dec), cd = AstroMath.cosd(p.dec)
        return context.steps.indices.map { i in
            let hz = prep.horizontal(sd: sd, cd: cd, ra: p.ra, step: i)
            let alt = hz.alt + HorizonMath.refraction(trueAltitude: hz.alt)
            let sep = AstroMath.acosd(sd * prep.sinMoonDec[i] + cd * prep.cosMoonDec[i]
                                      * AstroMath.cosd(p.ra - context.moonRA[i]))
            return CurvePoint(date: context.steps[i], altitude: alt, azimuth: hz.az,
                              horizon: context.site.horizon.altitude(atAzimuth: hz.az),
                              moonAltitude: context.moonAlt[i], moonSeparation: sep)
        }
    }
}

/// Per-step values shared by every target, worked out once per night.
struct StepPrep {
    let context: NightContext
    let sinLat: Double
    let cosLat: Double
    let sinMoonDec: [Double]
    let cosMoonDec: [Double]
    /// Moon illuminance × extinction toward the Moon (Krisciunas–Schaefer), 0 when the Moon is down.
    let moonFactor: [Double]
    /// Extinction coefficient per step: 0.20 plus the transparency adjustment.
    let k: [Double]
    let zenithFlux: Double
    let midTime: AstroTime
    let midLST: Double
    let midDate: Date

    init(_ c: NightContext) {
        context = c
        let lat = c.site.observer.latitude
        sinLat = AstroMath.sind(lat)
        cosLat = AstroMath.cosd(lat)
        sinMoonDec = c.moonDec.map { AstroMath.sind($0) }
        cosMoonDec = c.moonDec.map { AstroMath.cosd($0) }
        let a = abs(c.moonPhaseAngle)
        let illuminance = pow(10, -0.4 * (3.84 + 0.026 * a + 4e-9 * pow(a, 4)))
        var k: [Double] = []
        var factor: [Double] = []
        for i in c.steps.indices {
            let ki = 0.20 + 0.01 * max(c.transparency[i] ?? 0, 0)
            k.append(ki)
            let moonAlt = c.moonAlt[i]
            factor.append(moonAlt > 0
                          ? illuminance * pow(10, -0.4 * ki * Self.ksAirmass(altitude: moonAlt)) : 0)
        }
        self.k = k
        moonFactor = factor
        zenithFlux = pow(10, -0.4 * c.site.zenithSky)
        midDate = c.steps.isEmpty ? c.times.sunset ?? Date() : c.steps[c.steps.count / 2]
        midTime = AstroTime(midDate)
        midLST = AstroMath.norm360(midTime.gmst + c.site.observer.longitude)
    }

    /// Krisciunas–Schaefer airmass, X(Z) = (1 − 0.96 sin²Z)^−0.5 with Z = 90° − altitude.
    static func ksAirmass(altitude: Double) -> Double {
        let c = AstroMath.cosd(altitude)
        return 1 / (1 - 0.96 * c * c).squareRoot()
    }

    /// Moonlight at the target as a flux (10^(−0.4 μ)), same as SkyBrightness.moonlight.
    func moonFlux(step i: Int, separation rho: Double, targetAltitude: Double) -> Double {
        let f = moonFactor[i]
        guard f > 0, targetAltitude > 0 else { return 0 }
        let r = max(rho, 0.1)
        let cr = AstroMath.cosd(r)
        let scattering = pow(10, 5.36) * (1.06 + cr * cr) + pow(10, 6.15 - r / 40)
        let nL = scattering * f * (1 - pow(10, -0.4 * k[i] * Self.ksAirmass(altitude: targetAltitude)))
        guard nL > 0 else { return 0 }
        let mu = (20.7233 - log(nL / 34.08)) / 0.92104
        return pow(10, -0.4 * mu)
    }

    func apparentPlace(_ t: Target) -> Equatorial {
        Precession.fromJ2000(Equatorial(ra: t.raDeg, dec: t.decDeg), to: midTime)
    }

    /// Geometric altitude and azimuth at a step (no refraction).
    func horizontal(sd: Double, cd: Double, ra: Double, step i: Int) -> Horizontal {
        let h = context.lst[i] - ra
        let ch = AstroMath.cosd(h), sh = AstroMath.sind(h)
        let alt = AstroMath.asind(sinLat * sd + cosLat * cd * ch)
        let az = AstroMath.norm360(AstroMath.atan2d(sh * cd, ch * sinLat * cd - sd * cosLat) + 180)
        return Horizontal(alt: alt, az: az)
    }

    func summary(for target: Target, index: Int, from: Int = 0) -> TrackSummary {
        let c = context
        let p = apparentPlace(target)
        let sd = AstroMath.sind(p.dec), cd = AstroMath.cosd(p.dec)
        let horizon = c.site.horizon
        let floor = horizon.minimum - 1      // refraction never adds a full degree above the horizon

        var up = 0.0, usable = 0.0
        var sumW = 0.0, sumSky = 0.0, sumSkyNoMoon = 0.0, sumTrans = 0.0
        var sumSeeW = 0.0, sumSee = 0.0, sumSepW = 0.0, sumSep = 0.0
        var maxAlt = -90.0
        for i in min(max(from, 0), c.steps.count)..<c.steps.count {
            let h = c.lst[i] - p.ra
            let ch = AstroMath.cosd(h)
            let trueAlt = AstroMath.asind(sinLat * sd + cosLat * cd * ch)
            if trueAlt > maxAlt { maxAlt = trueAlt }
            guard trueAlt > floor else { continue }
            let alt = trueAlt + HorizonMath.refraction(trueAltitude: trueAlt)
            let sh = AstroMath.sind(h)
            let az = AstroMath.norm360(AstroMath.atan2d(sh * cd, ch * sinLat * cd - sd * cosLat) + 180)
            let wAlt = Scorer.altitudeWeight(altitude: alt, limit: horizon.altitude(atAzimuth: az))
            guard wAlt > 0 else { continue }
            up += NightContext.stepMinutes * wAlt
            let w = wAlt * c.cloudWeight[i]
            guard w > 0 else { continue }
            usable += NightContext.stepMinutes * w

            let x = HorizonMath.airmass(apparentAltitude: alt)
            let lp = zenithFlux * x.squareRoot()          // zenith − 1.25 log10 X
            var moon = 0.0
            if moonFactor[i] > 0 {
                let sep = AstroMath.acosd(sd * sinMoonDec[i] + cd * cosMoonDec[i] * AstroMath.cosd(p.ra - c.moonRA[i]))
                moon = moonFlux(step: i, separation: sep, targetAltitude: alt)
                sumSep += w * sep
                sumSepW += w
            }
            sumW += w
            sumSky += w * (lp + moon)
            sumSkyNoMoon += w * lp
            let transparency = max(c.transparency[i] ?? 0, 0)
            sumTrans += w * pow(10, -0.4 * 0.01 * transparency * x)
            if let s = c.seeing[i] {
                sumSee += w * s
                sumSeeW += w
            }
        }

        let maxApparent = maxAlt + HorizonMath.refraction(trueAltitude: maxAlt)
        // Transit nearest mid-night: hour angle 0, sidereal rate 360.9856°/day.
        let dh = (p.ra - midLST + 540).truncatingRemainder(dividingBy: 360) - 180
        let transit = c.steps.isEmpty ? nil : midDate.addingTimeInterval(dh / 360.98564736629 * 86_400)
        return TrackSummary(
            targetIndex: index, usableMinutes: usable, upMinutes: up,
            skyMu: sumW > 0 ? -2.5 * log10(sumSky / sumW) : nil,
            skyMuNoMoon: sumW > 0 ? -2.5 * log10(sumSkyNoMoon / sumW) : nil,
            transmission: sumW > 0 ? sumTrans / sumW : 1,
            seeing: sumSeeW > 0 ? sumSee / sumSeeW : nil,
            moonSeparation: sumSepW > 0 ? sumSep / sumSepW : nil,
            maxAltitude: maxApparent, transit: transit, partial: from > 0)
    }
}

extension NightTracks {
    /// Planner inputs for some targets on this night (spec, Plan my night): per step, the altitude
    /// weight × cloud weight, and that × the sky factor (moonless zenith flux / flux at the target, ≤ 1).
    /// `filters` (same order as `targets`, may be shorter): a D1 or D2 entry counts only `narrowbandMoonlight`
    /// of the moonlight, times the filter's per-line moon factor for the target (audit F16: an oxygen-rich target in
    /// D1 feels the Moon more than a hydrogen-alpha one); other filters (or none) count all of it.
    /// `clearCloud`: plans use only steps the verdict calls clear (cloud at or below this %, transparency below
    /// cloud level), so a plan never starts before "Clear from …" (Jake, 2026-12-17). Steps past the forecast stay usable.
    /// `moonRules`: steps a filter's rule forbids are worth nothing and are not usable (run planner, Phase B; every
    /// plan obeys the rules, Jake 2026-12-21). nil = no rule, for a night's conditions rather than a plan.
    public static func planTracks(for targets: [Target], filters: [ImagingFilter?] = [], in c: NightContext,
                                  narrowbandMoonlight: Double = Scorer.narrowbandMoonlight,
                                  clearCloud: Double? = nil, moonRules: MoonRules? = nil) -> [PlanTrack] {
        let prep = StepPrep(c)
        return targets.enumerated().map { i, t in
            let filter = i < filters.count ? filters[i] : nil
            let scale = filter?.isNarrowband == true
                ? min(max(narrowbandMoonlight, 0), 1) * SNRModel.moonFactor(filter!, signal: t.signal(options: EstimateOptions())) : 1
            return prep.planTrack(for: t, moonScale: scale, clearCloud: clearCloud,
                                  rule: filter.flatMap { f in moonRules.map { $0[f] } })
        }
    }
}

extension StepPrep {
    func planTrack(for target: Target, moonScale: Double = 1, clearCloud: Double? = nil, rule: MoonRule? = nil) -> PlanTrack {
        let c = context
        let p = apparentPlace(target)
        let sd = AstroMath.sind(p.dec), cd = AstroMath.cosd(p.dec)
        var value: [Double] = [], usable: [Double] = [], alts: [Double] = [], seps: [Double?] = [], ups: [Double] = []
        var anyMoon: [Double] = []
        for i in c.steps.indices {
            let hz = horizontal(sd: sd, cd: cd, ra: p.ra, step: i)
            let alt = hz.alt + HorizonMath.refraction(trueAltitude: hz.alt)
            alts.append(alt)
            let sep: Double? = moonFactor[i] > 0
                ? AstroMath.acosd(sd * sinMoonDec[i] + cd * cosMoonDec[i] * AstroMath.cosd(p.ra - c.moonRA[i])) : nil
            seps.append(sep)
            let wAlt = alt > 0 ? Scorer.altitudeWeight(altitude: alt, limit: c.site.horizon.altitude(atAzimuth: hz.az)) : 0
            ups.append(wAlt)
            let notClear = clearCloud.map { limit in (c.cloudCover[i].map { $0 > limit } ?? false) } ?? false
            let clear = notClear ? 0 : wAlt * c.cloudWeight[i]
            anyMoon.append(clear)
            let allowed = rule?.allows(moonUp: sep != nil, lit: c.moonIllumination, separation: sep ?? 180) ?? true
            let w = allowed ? clear : 0
            usable.append(w)
            guard w > 0 else { value.append(0); continue }
            let x = HorizonMath.airmass(apparentAltitude: alt)
            let moon = sep.map { moonFlux(step: i, separation: $0, targetAltitude: alt) } ?? 0
            let sky = zenithFlux * x.squareRoot() + moonScale * moon
            value.append(w * min(1, zenithFlux / sky))
        }
        // Transit: hour angle 0 inside the night.
        let dh = (p.ra - midLST + 540).truncatingRemainder(dividingBy: 360) - 180
        let transit = midDate.addingTimeInterval(dh / 360.98564736629 * 86_400)
        var transitStep: Int?
        if let first = c.steps.first {
            let s = Int((transit.timeIntervalSince(first) / (NightContext.stepMinutes * 60)).rounded())
            if s > 0, s < c.steps.count { transitStep = s }
        }
        return PlanTrack(targetID: target.id, value: value, usable: usable, altitude: alts, moonSeparation: seps,
                         transitStep: transitStep, up: ups, usableAnyMoon: anyMoon)
    }
}
