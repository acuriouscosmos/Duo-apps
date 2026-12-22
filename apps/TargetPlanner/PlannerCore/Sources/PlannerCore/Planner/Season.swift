import Foundation

/// The dark part of many nights on a coarse grid, shared by every target's season (audit F2, package 6).
/// Per night: the local sidereal time of each 10-minute step whose middle is in the dark window (the Sun below the
/// darkness limit), and whether the Moon is up then. Built once per site, darkness limit and first night.
public struct SeasonSky: Sendable {
    public static let stepMinutes = 10.0
    /// A target is in season on a night with at least this many dark hours above the horizon profile.
    public static let usableHours = 2.0

    public struct Night: Sendable {
        /// Local noon of the date whose evening starts the night.
        public let noon: Date
        /// When the first dark step starts; nil on a night without one. Steps follow each other without gaps.
        public let darkStart: Date?
        /// Local sidereal time (degrees) at the middle of each dark step.
        let lst: [Double]
        /// The Moon is up (apparent topocentric altitude above 0°) at each dark step; empty when not computed.
        public let moonUp: [Bool]
        /// The Moon's apparent place of date (degrees, geocentric as in `NightContext`) at each dark step; empty when
        /// not computed.
        let moonRA: [Float]
        let moonDec: [Float]
        /// Lit fraction at the middle of the dark window (local midnight when there is none).
        public let moonIllumination: Double

        public var darkHours: Double { Double(lst.count) * SeasonSky.stepMinutes / 60 }
        /// Dark hours with the Moon below the horizon (0 when the Moon was not computed).
        public var moonDownHours: Double { SeasonSky.hours(moonUp.map { !$0 }) }

        /// The clock time at the start of dark step `i` (the end of the window for `i` = the number of steps).
        public func time(step i: Int) -> Date? {
            darkStart?.addingTimeInterval(Double(i) * SeasonSky.stepMinutes * 60)
        }
    }

    public let site: Site
    public let limit: DarknessLimit
    public let nights: [Night]
    /// Targets are precessed once, to the middle of the span (a year moves a position by under 1′).
    let midTime: AstroTime
    let sinLat: Double
    let cosLat: Double
    /// Below this true altitude nothing clears the profile: refraction never adds a full degree above the horizon.
    let horizonFloor: Double

    /// `firstNight`: any time on the local date whose evening starts the first night. `moon`: also work out when
    /// the Moon is up (the season strip needs it; the list's "season ending" tag does not).
    public init(site: Site, limit: DarknessLimit, firstNight: Date, nights count: Int = 365, moon: Bool = true) {
        self.site = site
        self.limit = limit
        horizonFloor = site.horizon.minimum - 1
        let obs = site.observer
        sinLat = AstroMath.sind(obs.latitude)
        cosLat = AstroMath.cosd(obs.latitude)
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = site.timeZone
        let firstDay = cal.startOfDay(for: firstNight)
        let sunLimit = limit == .astronomical ? Twilight.astronomicalAltitude : Twilight.nauticalAltitude
        let step = Self.stepMinutes * 60
        let perNight = Int(24 * 60 / Self.stepMinutes)
        let sinLat = sinLat, cosLat = cosLat

        var out: [Night] = []
        out.reserveCapacity(max(count, 0))
        for k in 0..<max(count, 0) {
            guard let day = cal.date(byAdding: .day, value: k, to: firstDay),
                  let noon = cal.date(bySettingHour: 12, minute: 0, second: 0, of: day) else { continue }
            var lst: [Double] = [], up: [Bool] = [], moonRA: [Float] = [], moonDec: [Float] = []
            var darkMid: Date?
            for i in 0..<perNight {
                let t = noon.addingTimeInterval((Double(i) + 0.5) * step)
                let time = AstroTime(t)
                let l = AstroMath.norm360(time.gmst + obs.longitude)
                let sun = Sun.position(time).equatorial
                let sunAlt = AstroMath.asind(sinLat * AstroMath.sind(sun.dec)
                                             + cosLat * AstroMath.cosd(sun.dec) * AstroMath.cosd(l - sun.ra))
                guard sunAlt < sunLimit else { continue }
                lst.append(l)
                if darkMid == nil { darkMid = t }
                if moon {
                    let m = Moon.position(time)
                    let geo = HorizonMath.horizontal(m.equatorial, lst: l, latitude: obs.latitude).alt
                    let topo = HorizonMath.moonTopocentricAltitude(geocentric: geo, distanceKm: m.distanceKm)
                    up.append(topo + HorizonMath.refraction(trueAltitude: topo) > 0)
                    moonRA.append(Float(m.equatorial.ra))
                    moonDec.append(Float(m.equatorial.dec))
                }
            }
            // Middle of the dark window: first dark step plus half its length (steps are contiguous at night).
            let mid = darkMid.map { $0.addingTimeInterval(Double(lst.count) * step / 2) } ?? noon.addingTimeInterval(43_200)
            let illum = moon ? Moon.illumination(AstroTime(mid)).fraction : 0
            out.append(Night(noon: noon, darkStart: darkMid?.addingTimeInterval(-step / 2), lst: lst, moonUp: up,
                             moonRA: moonRA, moonDec: moonDec, moonIllumination: illum))
        }
        nights = out
        let span = (out.first?.noon ?? firstDay, out.last?.noon ?? firstDay)
        midTime = AstroTime(span.0.addingTimeInterval(span.1.timeIntervalSince(span.0) / 2))
    }

    /// A target's place of date for this span.
    func place(ra: Double, dec: Double) -> Equatorial {
        Precession.fromJ2000(Equatorial(ra: ra, dec: dec), to: midTime)
    }

    /// Whether a place of date is above the horizon profile at a local sidereal time (degrees).
    func isUp(_ p: Equatorial, sd: Double, cd: Double, lst: Double) -> Bool {
        let h = lst - p.ra
        let ch = AstroMath.cosd(h)
        let trueAlt = AstroMath.asind(sinLat * sd + cosLat * cd * ch)
        guard trueAlt > horizonFloor else { return false }
        let alt = trueAlt + HorizonMath.refraction(trueAltitude: trueAlt)
        let az = AstroMath.norm360(AstroMath.atan2d(AstroMath.sind(h) * cd, ch * sinLat * cd - sd * cosLat) + 180)
        return alt > site.horizon.altitude(atAzimuth: az)
    }

    /// Dark hours above the horizon profile on night `k`, and how many of them have the Moon down.
    func hours(_ p: Equatorial, sd: Double, cd: Double, night k: Int) -> (up: Double, moonless: Double) {
        let n = nights[k]
        var up = 0, moonless = 0
        for (i, l) in n.lst.enumerated() where isUp(p, sd: sd, cd: cd, lst: l) {
            up += 1
            if i < n.moonUp.count, !n.moonUp[i] { moonless += 1 }
        }
        let perStep = Self.stepMinutes / 60
        return (Double(up) * perStep, Double(moonless) * perStep)
    }

    /// Dark hours above the horizon profile on night `k` for a J2000 position.
    public func upHours(ra: Double, dec: Double, night k: Int) -> Double {
        let p = place(ra: ra, dec: dec)
        return hours(p, sd: AstroMath.sind(p.dec), cd: AstroMath.cosd(p.dec), night: k).up
    }

    /// The first night after the first one on which the target falls below `SeasonSky.usableHours`, when that
    /// happens within `within` nights (the list's "season ending" tag). nil when it is not in season on the first
    /// night or stays in season through `within`. Hours change slowly from night to night, so the ends are checked
    /// first and the crossing found by halving: about seven nights worked out instead of a month. It doesn't smooth
    /// short runs like `Season.status`; a season ending is a steady decline, so the two agree there (tested).
    public func seasonEnd(ra: Double, dec: Double, within: Int = 30) -> Date? {
        let last = min(within, nights.count - 1)
        guard last > 0 else { return nil }
        let p = place(ra: ra, dec: dec)
        let sd = AstroMath.sind(p.dec), cd = AstroMath.cosd(p.dec)
        func ok(_ k: Int) -> Bool { hours(p, sd: sd, cd: cd, night: k).up >= Self.usableHours - 1e-9 }
        guard ok(0), !ok(last) else { return nil }
        var lo = 0, hi = last          // ok(lo), !ok(hi)
        while hi - lo > 1 {
            let mid = (lo + hi) / 2
            if ok(mid) { lo = mid } else { hi = mid }
        }
        return nights[hi].noon
    }
}

/// One night of a target's season.
public struct SeasonNight: Sendable, Equatable {
    /// Local noon of the date whose evening starts the night.
    public let night: Date
    /// The dark window's length.
    public let darkHours: Double
    /// Dark hours with the target above the horizon profile.
    public let upHours: Double
    /// Of those, hours with the Moon below the horizon.
    public let moonlessHours: Double
    public let moonIllumination: Double

    public var inSeason: Bool { upHours >= SeasonSky.usableHours - 1e-9 }
}

/// When a target is well placed through the year (audit F2): dark hours above the horizon profile per night, the
/// Moon, the best weeks, and the night it drops below two such hours. Clouds are not part of it.
public struct Season: Sendable, Equatable {
    public enum Status: Sendable, Equatable {
        /// Two or more dark hours on every night of the span.
        case allYear
        /// Never two dark hours in the span.
        case never
        /// In season on the first night; `ends` is the first night below two hours.
        case inSeason(ends: Date)
        /// Out of season on the first night; in season from `starts` until `ends` (nil past the span).
        case later(starts: Date, ends: Date?)
    }

    public let nights: [SeasonNight]
    public let status: Status
    /// Up to two 7-night runs inside the current or next season with the most moonless hours, best first, at least
    /// two weeks apart. Ranges index `nights`.
    public let bestWeeks: [Range<Int>]

    public static let weekLength = 7

    public init(target: Target, sky: SeasonSky) {
        self.init(ra: target.raDeg, dec: target.decDeg, sky: sky)
    }

    /// For a J2000 position.
    public init(ra: Double, dec: Double, sky: SeasonSky) {
        let p = sky.place(ra: ra, dec: dec)
        let sd = AstroMath.sind(p.dec), cd = AstroMath.cosd(p.dec)
        let nights = sky.nights.indices.map { k -> SeasonNight in
            let h = sky.hours(p, sd: sd, cd: cd, night: k)
            let n = sky.nights[k]
            return SeasonNight(night: n.noon, darkHours: n.darkHours, upHours: h.up, moonlessHours: h.moonless,
                               moonIllumination: n.moonIllumination)
        }
        self.init(nights: nights)
    }

    /// From nights already worked out (tests).
    public init(nights: [SeasonNight]) {
        self.nights = nights
        let (status, stretch) = Self.status(nights)
        self.status = status
        bestWeeks = stretch.map { Self.bestWeeks(nights, in: $0) } ?? []
    }

    /// Runs shorter than this inside the span don't count as a season or a gap: a target rising in the morning can sit
    /// right at two hours for a few nights and cross back and forth (seen: NGC 6888 in late March).
    public static let shortestRun = 7

    /// In season per night, with short runs between longer ones flipped: first short seasons, then short gaps. Runs
    /// touching either end of the span are kept, since what lies beyond them is unknown.
    static func smoothedInSeason(_ nights: [SeasonNight]) -> [Bool] {
        var flags = nights.map(\.inSeason)
        for value in [true, false] {
            var i = 0
            while i < flags.count {
                var j = i
                while j < flags.count && flags[j] == flags[i] { j += 1 }
                if flags[i] == value, i > 0, j < flags.count, j - i < shortestRun {
                    for k in i..<j { flags[k] = !value }
                }
                i = j
            }
        }
        return flags
    }

    /// The status and the stretch of nights (current or next season) the best weeks are picked from.
    static func status(_ nights: [SeasonNight]) -> (Status, Range<Int>?) {
        guard !nights.isEmpty else { return (.never, nil) }
        let on = smoothedInSeason(nights)
        if on[0] {
            guard let end = on.indices.dropFirst().first(where: { !on[$0] }) else {
                return (.allYear, 0..<nights.count)
            }
            return (.inSeason(ends: nights[end].night), 0..<end)
        }
        guard let start = on.indices.first(where: { on[$0] }) else { return (.never, nil) }
        let end = on.indices[start...].first { !on[$0] }
        return (.later(starts: nights[start].night, ends: end.map { nights[$0].night }), start..<(end ?? nights.count))
    }

    /// The 7-night runs with the most moonless hours inside `stretch`, best first, starts at least 14 nights apart.
    static func bestWeeks(_ nights: [SeasonNight], in stretch: Range<Int>) -> [Range<Int>] {
        let w = weekLength
        guard stretch.count > w else {
            return stretch.isEmpty || nights[stretch].allSatisfy({ $0.moonlessHours <= 0 }) ? [] : [stretch]
        }
        var sums: [(start: Int, hours: Double)] = []
        var running = nights[stretch.lowerBound..<(stretch.lowerBound + w)].reduce(0) { $0 + $1.moonlessHours }
        sums.append((stretch.lowerBound, running))
        for s in (stretch.lowerBound + 1)...(stretch.upperBound - w) {
            running += nights[s + w - 1].moonlessHours - nights[s - 1].moonlessHours
            sums.append((s, running))
        }
        // Best first; on a tie the earlier run.
        let ranked = sums.sorted { $0.hours != $1.hours ? $0.hours > $1.hours : $0.start < $1.start }
        var picked: [Int] = []
        for c in ranked where picked.count < 2 && c.hours > 0 {
            if picked.allSatisfy({ abs($0 - c.start) >= 2 * w }) { picked.append(c.start) }
        }
        return picked.map { $0..<($0 + w) }
    }

    /// Total moonless hours in a run of nights.
    public func moonlessHours(_ r: Range<Int>) -> Double { nights[r].reduce(0) { $0 + $1.moonlessHours } }

    /// The night the target leaves its current or next season, if inside the span.
    public var ends: Date? {
        switch status {
        case .inSeason(let e): e
        case .later(_, let e): e
        case .allYear, .never: nil
        }
    }
}
