import Foundation

/// How long the sky allows a target over the coming nights (run planner, Phase A): dark time with the target above
/// the horizon profile and a filter's Moon rule met, as if the mount shot nothing else and every night were clear.
/// Never a statement of how many hours a target needs (Jake dropped those estimates, 2026-12-20).

/// One target on the season sky's 10-minute grid, before any rule: where it is up, and how far the Moon is.
/// The sky must have been built with its Moon (`moon: true`). Worked out once per target; each filter's `SkyHours` is then a pass over it.
public struct SkyTrack: Sendable {
    public struct Night: Sendable {
        /// Above the horizon profile at each dark step.
        public let up: [Bool]
        /// Degrees from the Moon at each dark step (0 where the target is not up: nothing reads it there).
        public let separation: [Float]
    }

    public let sky: SeasonSky
    public let nights: [Night]
    /// Place of date for the sky's span.
    let place: Equatorial

    /// `count`: the first nights of `sky` to cover (all of them when it holds fewer).
    public init(ra: Double, dec: Double, sky: SeasonSky, nights count: Int) {
        self.sky = sky
        let p = sky.place(ra: ra, dec: dec)
        place = p
        let sd = AstroMath.sind(p.dec), cd = AstroMath.cosd(p.dec)
        nights = sky.nights.prefix(max(count, 0)).map { n in
            let up = n.lst.map { sky.isUp(p, sd: sd, cd: cd, lst: $0) }
            let separation = up.indices.map { i -> Float in
                guard up[i], i < n.moonRA.count else { return 0 }
                let md = Double(n.moonDec[i])
                return Float(AstroMath.acosd(sd * AstroMath.sind(md)
                                             + cd * AstroMath.cosd(md) * AstroMath.cosd(p.ra - Double(n.moonRA[i]))))
            }
            return Night(up: up, separation: separation)
        }
    }

    public init(target: Target, sky: SeasonSky, nights: Int) {
        self.init(ra: target.raDeg, dec: target.decDeg, sky: sky, nights: nights)
    }

    /// The night the season ends, this one or the next to come: the first of a week of nights with under
    /// `SeasonSky.usableHours` above the horizon profile. nil when that doesn't happen within the nights covered.
    var seasonEnd: Int? {
        let short = nights.map { SeasonSky.hours($0.up) < SeasonSky.usableHours - 1e-9 }
        guard let start = short.firstIndex(of: false) else { return nil }
        return short.indices.dropFirst(start).first { k in k + 7 <= short.count && !short[k..<k + 7].contains(false) }
    }

    /// The steps of night `k` a rule lets this target be shot in.
    public func allowed(_ rule: MoonRule, night k: Int) -> [Bool] {
        let n = nights[k], s = sky.nights[k]
        return n.up.indices.map { i in
            n.up[i] && rule.allows(moonUp: i < s.moonUp.count && s.moonUp[i], lit: s.moonIllumination, separation: Double(n.separation[i]))
        }
    }
}

/// A target's allowed time with one Moon rule over the coming nights.
public struct SkyHours: Sendable, Equatable {
    public struct Night: Sendable, Equatable {
        /// Local noon of the date whose evening starts the night.
        public let night: Date
        /// Allowed steps of the dark window (`SeasonSky.stepMinutes` each, from the night's `darkStart`).
        public let allowed: [Bool]
        /// Above the horizon profile, whatever the Moon does.
        public let up: [Bool]

        public var hours: Double { SeasonSky.hours(allowed) }
        public var upHours: Double { SeasonSky.hours(up) }
        /// Runs of allowed steps, in order.
        public var runs: [Range<Int>] { SeasonSky.runs(allowed) }
    }

    /// The rule asked about; the first of several.
    public let rule: MoonRule
    public let nights: [Night]
    /// "Sky allows at most": the allowed hours of every night together.
    public let total: Double
    /// Dark hours up over the same nights, whatever the Moon does.
    public let upTotal: Double

    public init(track: SkyTrack, rule: MoonRule) { self.init(track: track, rules: [rule]) }

    /// Several filters on one target: a step counts once, when any of their rules allows it.
    public init(track: SkyTrack, rules: [MoonRule]) {
        rule = rules[0]
        nights = track.nights.indices.map { k in
            Night(night: track.sky.nights[k].noon, allowed: Self.anyOf(rules.map { track.allowed($0, night: k) }), up: track.nights[k].up)
        }
        total = nights.reduce(0) { $0 + $1.hours }
        upTotal = nights.reduce(0) { $0 + $1.upHours }
    }

    static func anyOf(_ lanes: [[Bool]]) -> [Bool] {
        guard var out = lanes.first else { return [] }
        for lane in lanes.dropFirst() { for i in out.indices where lane[i] { out[i] = true } }
        return out
    }

    /// Nights with any allowed time.
    public var nightsWithTime: Int { nights.count { $0.hours > 0 } }
}

/// Why a night gives a target no time with a rule.
public enum SkyLimit: Sendable, Equatable {
    /// Never above the horizon profile while it is dark.
    case notUp
    /// The Moon is up whenever the target is, and the rule wants it down.
    case moonUp
    /// The Moon is up whenever the target is, and more lit than the rule allows.
    case moonTooLit
    /// The Moon is up whenever the target is, and too near it: the most degrees between them that night.
    case moonTooNear(degrees: Double)

    public var words: String {
        switch self {
        case .notUp: "Not above your horizon while it is dark"
        case .moonUp: "The Moon is up whenever the target is"
        case .moonTooLit: "The Moon is too bright and up whenever the target is"
        case .moonTooNear(let d): String(format: "Too near the Moon: %.0f degrees at most", d)
        }
    }
}

extension SkyTrack {
    /// Why night `k` has no allowed step with a rule; nil when it has one.
    public func limit(_ rule: MoonRule, night k: Int) -> SkyLimit? {
        let n = nights[k]
        guard n.up.contains(true) else { return .notUp }
        guard !allowed(rule, night: k).contains(true) else { return nil }
        if rule.moonDownOnly { return .moonUp }
        if !rule.allowsPhase(sky.nights[k].moonIllumination) { return .moonTooLit }
        return .moonTooNear(degrees: Double(n.up.indices.filter { n.up[$0] }.map { n.separation[$0] }.max() ?? 0))
    }
}

extension SeasonSky.Night {
    /// Hours after local noon at the start of dark step `i`: the calendar's vertical axis.
    public func hoursAfterNoon(step i: Int) -> Double { (time(step: i) ?? noon).timeIntervalSince(noon) / 3600 }
}

extension SeasonSky {
    static func hours(_ steps: [Bool]) -> Double { Double(steps.count { $0 }) * stepMinutes / 60 }

    /// The runs of true steps, in order.
    public static func runs(_ steps: [Bool]) -> [Range<Int>] {
        var out: [Range<Int>] = []
        var start: Int?
        for (i, on) in steps.enumerated() {
            if on, start == nil { start = i }
            if !on, let s = start { out.append(s..<i); start = nil }
        }
        if let s = start { out.append(s..<steps.count) }
        return out
    }
}
