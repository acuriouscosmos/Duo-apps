import Foundation

/// A colour channel of the one-shot-colour sensor (ASI2600MC Duo, RGGB).
public enum CFAChannel: String, Sendable, CaseIterable {
    case red, green, blue

    /// Share of the sensor's photosites in this colour.
    public var share: Double { self == .green ? 0.5 : 0.25 }
}

/// Constants measured from Jake's own subs and stacks (integration-time study, 2026-12-19; framework
/// https://claude.ai/artifact/KxLVn6DKrAVYAqp1YsuAjD). FRA400 + 0.72× reducer, ASI2600MC Duo at gain 100, East Providence.
/// Sky: phase 4 all-fields fit (`phase4_sky_fit_leave_one_out.csv`, rows held_out "(none)"), rate in electrons per second
/// per photosite of that colour = L · airmass^a + M · Krisciunas–Schaefer moonlight (nanolamberts, k = 0.20).
/// Throughput: phase 3 (`phase3_throughput_adopted.csv`), electrons per second per photosite per rayleigh, atmosphere at
/// the imaging altitudes included. Stack noise: phase 3/4, equal weights × 0.97 (per channel below).
public enum MeasuredConstants {
    public struct SkyTerms: Sendable, Equatable {
        public let level: Double
        public let airmassPower: Double
        public let moonPerNanolambert: Double
    }

    /// Sky per filter and channel. Only D1 and D2 were fitted (L-Quad: one field; UV/IR cut and IR pass: no data yet).
    public static func sky(_ filter: ImagingFilter, _ channel: CFAChannel) -> SkyTerms? {
        switch (filter, channel) {
        case (.d1, .red): SkyTerms(level: 0.16748, airmassPower: 1.25, moonPerNanolambert: 1.6964e-4)
        case (.d1, .green): SkyTerms(level: 0.30288, airmassPower: 1.35, moonPerNanolambert: 3.6215e-4)
        case (.d1, .blue): SkyTerms(level: 0.17949, airmassPower: 1.35, moonPerNanolambert: 2.1757e-4)
        case (.d2, .red): SkyTerms(level: 0.086503, airmassPower: 1.30, moonPerNanolambert: 1.0399e-4)
        case (.d2, .green): SkyTerms(level: 0.26278, airmassPower: 1.25, moonPerNanolambert: 2.6885e-4)
        case (.d2, .blue): SkyTerms(level: 0.15367, airmassPower: 1.25, moonPerNanolambert: 1.5796e-4)
        default: nil
        }
    }

    /// The channels a line is measured in, with their throughput. Hydrogen-alpha and sulfur use the red pixels, oxygen the
    /// green and blue together, as the depth measure does (the small leaks into other colours are left out on purpose).
    public static func throughput(_ filter: ImagingFilter, _ line: EmissionLine) -> [(CFAChannel, Double)] {
        switch (filter, line) {
        case (.d1, .hydrogen): [(.red, 1.68e-4)]
        case (.d1, .oxygen): [(.green, 1.70e-4), (.blue, 0.95e-4)]
        case (.d2, .sulfur): [(.red, 1.24e-4)]
        case (.d2, .oxygen): [(.green, 1.45e-4), (.blue, 0.80e-4)]
        default: []
        }
    }

    /// Stack noise against the equal-weight sub prediction (phase 3: 27 difference pairs).
    public static func stackFactor(_ channel: CFAChannel) -> Double {
        switch channel {
        case .red: 0.969
        case .green: 0.972
        case .blue: 0.956
        }
    }

    /// Read noise squared, electrons², at gain 100 (photon transfer, phase 4).
    public static let readNoiseSquared = 2.4
    /// Side of the resolution element the depth is measured on: 11 FRA400 pixels.
    public static let elementArcsec = 30.4
    /// The rig and site the constants come from.
    public static let referenceRig = Rig.fra400
    public static let referenceSite = Sites.eastProvidence
    /// Within this distance of the reference site the measured sky is used as is; elsewhere it is scaled by the site's
    /// zenith sky against Bortle 7.
    public static let siteRadiusKm = 50.0
    public static let referenceZenithSky = SkyBrightness.zenith(bortle: 7)
    /// "Nights like yours": the mean measured sky of all Jake's kept FRA400 subs through the filter (Moon, twilight and
    /// haze included) over the moonless model for the same subs. D1: 1,433 subs, Moon up for 59%; D2: 443 subs, 38%.
    public static func yourSkyRatio(_ filter: ImagingFilter, _ channel: CFAChannel) -> Double {
        switch (filter, channel) {
        case (.d1, .red): 1.374
        case (.d1, .green): 1.372
        case (.d1, .blue): 1.376
        case (.d2, .red): 1.302
        case (.d2, .green): 1.183
        case (.d2, .blue): 1.181
        default: 1
        }
    }

    /// Share of those subs taken with the Moon up.
    public static func yourMoonUpShare(_ filter: ImagingFilter) -> Double {
        switch filter {
        case .d1: 0.592
        case .d2: 0.377
        default: 0
        }
    }
}

/// The goal: signal-to-noise per 30 arc-second element at a line's typical brightness, as reached in one of Jake's
/// finished images (Jake, 2026-12-19: NGC 7822, V433 Aurigae and 10 Lacertae are good enough). Each anchor's value is
/// the survey's median hydrogen-alpha over the stack's field divided by the stack's measured depth (phase 3).
public enum IntegrationGoal: String, Codable, Sendable, CaseIterable, Identifiable {
    case ngc7822, v433Aurigae, lacertae10

    public var id: String { rawValue }

    public var signalToNoise: Double {
        switch self {
        case .ngc7822: 14.80 / 2.729
        case .v433Aurigae: 10.91 / 1.626
        case .lacertae10: 17.28 / 1.601
        }
    }

    public var name: String {
        switch self {
        case .ngc7822: "NGC 7822"
        case .v433Aurigae: "V433 Aurigae"
        case .lacertae10: "10 Lacertae"
        }
    }

    /// The anchor stack, for the footer and Settings.
    public var detail: String {
        switch self {
        case .ngc7822: "D1, 13 hours 20 minutes, hydrogen-alpha 14.8 rayleighs over a depth of 2.7"
        case .v433Aurigae: "D1, 41 hours 10 minutes, hydrogen-alpha 10.9 rayleighs over a depth of 1.6"
        case .lacertae10: "D1, 39 hours 40 minutes of separate subs, hydrogen-alpha 17.3 rayleighs over a depth of 1.6"
        }
    }

    /// Lighter, middle and deeper among the three.
    public var strength: String {
        switch self {
        case .ngc7822: "lightest"
        case .v433Aurigae: "middle"
        case .lacertae10: "deepest"
        }
    }

    public static let defaultGoal = IntegrationGoal.v433Aurigae

    /// The brightest anchor field's median hydrogen-alpha (10 Lacertae). The three images say nothing about how much
    /// shallower a brighter target may be, so above this the goal holds the depth it gives at this brightness instead of
    /// shrinking further (a 600-rayleigh target would otherwise get minutes).
    public static let brightnessCeiling = 17.28
}

/// Which sky an hour figure assumes.
public enum HourSky: String, Sendable, CaseIterable {
    /// Moon down, astronomical darkness.
    case moonDown
    /// The mean sky of Jake's own subs through the filter, Moon and twilight included.
    case likeYours

    public var label: String {
        switch self {
        case .moonDown: "Moon down"
        case .likeYours: "Nights like yours"
        }
    }
}

/// Hours to the goal for one line through one filter, as a range.
public struct HourRange: Sendable, Equatable {
    public let filter: ImagingFilter
    public let line: EmissionLine
    public let sky: HourSky
    /// The model's figure; `low` and `high` bracket it by how well held-out stacks were predicted.
    public let hours: Double
    public let low: Double
    public let high: Double
    /// Not settled by the validation: oxygen and sulfur (two fields each).
    public let provisional: Bool
    /// The line's brightness is the survey's upper limit, so these hours are a floor.
    public let atLeast: Bool

    /// "12 to 25 hours", "at least 40 hours", "more than 300 hours".
    public var text: String {
        if low > IntegrationHours.cap { return "more than \(Int(IntegrationHours.cap)) hours" }
        if atLeast { return "at least " + IntegrationHours.format(low) + " hours" }
        let hi = high > IntegrationHours.cap ? "over \(Int(IntegrationHours.cap))" : IntegrationHours.format(high)
        return IntegrationHours.format(low) + " to " + hi + " hours"
    }

    /// Hours still to go after `logged`, as a range; nil once the top of the range is reached.
    public func remaining(after logged: Double) -> (low: Double, high: Double)? {
        guard logged > 0, logged < high else { return nil }
        return (max(low - logged, 0), high - logged)
    }
}

/// One line of the target page: a line through a filter, both skies, and what qualifies it.
public struct LineHours: Sendable, Equatable, Identifiable {
    public let filter: ImagingFilter
    public let line: EmissionLine
    public let brightness: Double
    public let ranges: [HourRange]
    public let notes: [String]

    public var id: String { filter.rawValue + line.rawValue }
    public var provisional: Bool { ranges.first?.provisional ?? false }
}

/// Recommended integration as ranges from the measured constants (Phase 5; Jake, 2026-12-19: "Yes, hours as ranges").
public enum IntegrationHours {
    /// Above this the figure says only "more than".
    public static let cap = 300.0

    /// How far a figure can be off, as true ÷ predicted (phase 4: predicted ÷ true 0.7 to 1.4 with the Moon down for most
    /// subs, 0.6 to 1.6 with it up for most). Oxygen and sulfur: 0.5 to 2, provisional.
    public static func spread(sky: HourSky, provisional: Bool) -> (low: Double, high: Double) {
        if provisional { return (0.5, 2.0) }
        return sky == .moonDown ? (1 / 1.4, 1 / 0.7) : (1 / 1.6, 1 / 0.6)
    }

    /// "1.5", "12", "45": a tenth under 3 hours, whole hours to 30, then fives.
    public static func format(_ h: Double) -> String {
        if h < 3 { return String(format: "%.1f", max(h, 0.1)) }
        if h < 30 { return String(format: "%.0f", h.rounded()) }
        return String(format: "%.0f", (h / 5).rounded() * 5)
    }

    /// The lines a filter is measured for.
    public static func lines(_ filter: ImagingFilter) -> [EmissionLine] {
        switch filter {
        case .d1: [.hydrogen, .oxygen]
        case .d2: [.sulfur, .oxygen]
        default: []
        }
    }

    /// Photons per pixel on `rig` against the FRA400 (aperture area × pixel solid angle), same optics efficiency assumed.
    static func pixelFactor(_ rig: Rig) -> Double {
        let ref = MeasuredConstants.referenceRig
        return rig.areaCm2 * rig.pixelScale * rig.pixelScale / (ref.areaCm2 * ref.pixelScale * ref.pixelScale)
    }

    /// The measured sky holds at Jake's site; elsewhere it is scaled by the site's zenith sky against Bortle 7.
    public static func siteFactor(_ site: Site) -> Double {
        let ref = MeasuredConstants.referenceSite
        if distanceKm(site.observer.latitude, site.observer.longitude, ref.latitude, ref.longitude) <= MeasuredConstants.siteRadiusKm {
            return 1
        }
        return pow(10, -0.4 * (site.zenithSky - MeasuredConstants.referenceZenithSky))
    }

    static func distanceKm(_ lat1: Double, _ lon1: Double, _ lat2: Double, _ lon2: Double) -> Double {
        let dLat = (lat2 - lat1) * .pi / 180, dLon = (lon2 - lon1) * .pi / 180
        let a = pow(sin(dLat / 2), 2) + cos(lat1 * .pi / 180) * cos(lat2 * .pi / 180) * pow(sin(dLon / 2), 2)
        return 6371 * 2 * asin(min(1, a.squareRoot()))
    }

    /// Mean airmass^power over a night's imaging: hour angles within 4 hours of transit where the target clears the
    /// horizon profile, in 15-minute steps (airmass 1/sin(altitude), as the fit). Nil if it never clears the horizon.
    public static func meanAirmassPower(_ power: Double, declination dec: Double, site: Site) -> Double? {
        let lat = site.observer.latitude
        var sum = 0.0, n = 0
        for step in -16...16 {
            let h = Double(step) * 3.75
            let sinAlt = AstroMath.sind(lat) * AstroMath.sind(dec) + AstroMath.cosd(lat) * AstroMath.cosd(dec) * AstroMath.cosd(h)
            let alt = AstroMath.asind(min(max(sinAlt, -1), 1))
            guard alt > 5 else { continue }
            let az = AstroMath.norm360(AstroMath.atan2d(AstroMath.sind(h) * AstroMath.cosd(dec),
                                                        AstroMath.cosd(h) * AstroMath.sind(lat) * AstroMath.cosd(dec)
                                                            - AstroMath.sind(dec) * AstroMath.cosd(lat)) + 180)
            guard alt >= site.horizon.altitude(atAzimuth: az) else { continue }
            sum += pow(1 / AstroMath.sind(alt), power)
            n += 1
        }
        return n > 0 ? sum / Double(n) : nil
    }

    /// Hours are given only for the rig the constants were measured on; the RC6 needs its own stacks measured first.
    public static func isMeasured(_ rig: Rig) -> Bool { rig.id == MeasuredConstants.referenceRig.id }

    /// Signal-to-noise per element after one hour of integration (kept subs) for a line of `brightness` rayleighs.
    /// Each channel: noise = factor · √((sky·t + read² + signal·t) / (photosites · subs)) / t; channels add in quadrature.
    /// Sky: the moonless model × `sky`'s ratio, plus `moonNanolamberts` of Krisciunas–Schaefer moonlight if given.
    public static func snrPerHour(filter: ImagingFilter, line: EmissionLine, brightness: Double, rig: Rig, site: Site,
                                  declination: Double, sky skyKind: HourSky = .moonDown,
                                  moonNanolamberts: Double = 0) -> Double? {
        let channels = MeasuredConstants.throughput(filter, line)
        guard brightness > 0, !channels.isEmpty else { return nil }
        let k = pixelFactor(rig), siteK = siteFactor(site)
        let t = max(rig.subSeconds, 1)
        let subs = 3600 / t
        let pixels = pow(MeasuredConstants.elementArcsec / rig.pixelScale, 2)
        var snr2 = 0.0
        for (channel, perRayleigh) in channels {
            guard let terms = MeasuredConstants.sky(filter, channel),
                  let xa = meanAirmassPower(terms.airmassPower, declination: declination, site: site) else { return nil }
            let ratio = skyKind == .likeYours ? MeasuredConstants.yourSkyRatio(filter, channel) : 1
            let sky = (terms.level * xa * siteK * ratio + terms.moonPerNanolambert * moonNanolamberts) * k
            let signal = perRayleigh * brightness * k
            let n = pixels * channel.share
            let noise = MeasuredConstants.stackFactor(channel)
                * ((sky * t + MeasuredConstants.readNoiseSquared + signal * t) / (n * subs)).squareRoot() / t
            snr2 += pow(signal / noise, 2)
        }
        return snr2.squareRoot()
    }

    /// Hours of kept subs to reach `goal` on a line of `brightness` rayleighs, before the range is applied. Brighter than
    /// the ceiling, the goal is the depth it asks at the ceiling (signal-to-noise scaled up with the brightness).
    public static func hours(filter: ImagingFilter, line: EmissionLine, brightness: Double, rig: Rig, site: Site,
                             declination: Double, sky: HourSky, goal: IntegrationGoal) -> Double? {
        guard let s1 = snrPerHour(filter: filter, line: line, brightness: brightness, rig: rig, site: site,
                                  declination: declination, sky: sky), s1 > 0 else { return nil }
        let wanted = goal.signalToNoise * max(brightness / IntegrationGoal.brightnessCeiling, 1)
        return pow(wanted / s1, 2)
    }

    /// Typical brightness of each line (rayleighs), whether it is a survey limit, and whether it is an estimate.
    static func brightness(_ t: Target, _ line: EmissionLine) -> (value: Double, limit: Bool, estimate: Bool)? {
        guard let ha = t.typicalHaR, let l = t.lineIntensities else { return nil }
        let haEstimate = l.haSource != .survey
        switch line {
        case .hydrogen:
            return (ha, l.haIsLimit, haEstimate)
        case .oxygen:
            let r = OIIIRatio.resolve(t)
            return (ha * r.ratio, r.isLimit || l.haIsLimit, haEstimate || r.source == .typeDefault)
        case .sulfur:
            let r = SIIRatio.resolve(t)
            return (ha * r.ratio, r.isLimit || l.haIsLimit, haEstimate || r.source != .survey)
        }
    }

    /// Ranges for every measured line of a target through the filters given (D1 and D2 only).
    public static func lineHours(for t: Target, rig: Rig, site: Site, filters: [ImagingFilter],
                                 goal: IntegrationGoal) -> [LineHours] {
        var out: [LineHours] = []
        guard isMeasured(rig) else { return out }
        for f in filters {
            for line in lines(f) {
                guard let b = brightness(t, line), b.value > 0 else { continue }
                let provisional = line != .hydrogen
                var ranges: [HourRange] = []
                for sky in HourSky.allCases {
                    guard let h = hours(filter: f, line: line, brightness: b.value, rig: rig, site: site,
                                        declination: t.decDeg, sky: sky, goal: goal) else { continue }
                    let s = spread(sky: sky, provisional: provisional)
                    ranges.append(HourRange(filter: f, line: line, sky: sky, hours: h, low: h * s.low, high: h * s.high,
                                            provisional: provisional, atLeast: b.limit))
                }
                guard !ranges.isEmpty else { continue }
                var notes: [String] = []
                if b.limit { notes.append("The survey didn't detect \(line.shortName) here, so its brightness is an upper limit and the hours a floor.") }
                else if b.estimate { notes.append("The \(line.shortName) brightness is an estimate, not a survey measurement.") }
                if !b.limit, b.value < (line == .hydrogen ? 2 : 1) {
                    notes.append("Near the survey's noise floor, so the brightness itself is uncertain.")
                }
                out.append(LineHours(filter: f, line: line, brightness: b.value, ranges: ranges, notes: notes))
            }
        }
        return out
    }
}
