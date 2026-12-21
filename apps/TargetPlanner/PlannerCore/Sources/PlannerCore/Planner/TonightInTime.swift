import Foundation

// Audit package 4 (2026-12-18): tonight in time. F1 "From now", F3 outlook, F4 Moon times; F8's plan details are
// in Plan.swift (EntryTiming, HorizonWindow).

extension NightContext {
    /// Index of the first step that starts at or after `date`: 0 before dusk, `steps.count` after dawn. Rank and
    /// re-time from it for "From now" (audit F1), so no block starts before `date`.
    public func stepIndex(atOrAfter date: Date) -> Int {
        var lo = 0, hi = steps.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if steps[mid] < date { lo = mid + 1 } else { hi = mid }
        }
        return lo
    }

    /// Stretches of the dark window with the Moon below the horizon (audit F4).
    public var moonlessWindows: [TimeWindow] {
        var out: [TimeWindow] = []
        var start: Int?
        let step = Self.stepMinutes * 60
        for i in steps.indices {
            if moonAlt[i] < 0 {
                if start == nil { start = i }
            } else if let s = start {
                out.append(TimeWindow(start: steps[s], end: steps[i]))
                start = nil
            }
        }
        if let s = start, let last = steps.last { out.append(TimeWindow(start: steps[s], end: last.addingTimeInterval(step))) }
        return out
    }
}

/// Moonrise and moonset over one night, sunset to sunrise (audit F4).
public struct MoonNight: Sendable, Equatable {
    public var rise: Date?
    public var set: Date?
    /// Above the horizon at sunset.
    public var upAtSunset: Bool
    /// The dark window's moonless stretches.
    public var moonless: [TimeWindow]
    /// The whole dark window, for "moonless all night".
    public var dark: TimeWindow?

    public init(rise: Date?, set: Date?, upAtSunset: Bool, moonless: [TimeWindow], dark: TimeWindow?) {
        self.rise = rise
        self.set = set
        self.upAtSunset = upAtSunset
        self.moonless = moonless
        self.dark = dark
    }

    /// Altitude of the Moon's upper limb on the horizon: refraction is already in the apparent altitude, so the
    /// centre sits one semi-diameter (about 0.26°) below.
    public static let horizonAltitude = -0.26

    /// Apparent topocentric altitude of the Moon's centre.
    public static func altitude(at date: Date, observer: Observer) -> Double {
        let time = AstroTime(date)
        let lst = AstroMath.norm360(time.gmst + observer.longitude)
        let moon = Moon.position(time)
        let geo = HorizonMath.horizontal(moon.equatorial, lst: lst, latitude: observer.latitude).alt
        let topo = HorizonMath.moonTopocentricAltitude(geocentric: geo, distanceKm: moon.distanceKm)
        return topo + HorizonMath.refraction(trueAltitude: topo)
    }

    /// First rise and first set between sunset and sunrise (10-minute scan, refined to under a second).
    public init(context c: NightContext) {
        let observer = c.site.observer
        let from = c.times.sunset ?? c.darkStart ?? c.steps.first ?? .now
        let to = c.times.sunrise ?? c.darkEnd ?? from.addingTimeInterval(12 * 3600)
        func f(_ d: Date) -> Double { Self.altitude(at: d, observer: observer) - Self.horizonAltitude }
        var rise: Date?, set: Date?
        var t = from
        var previous = f(t)
        let upAtSunset = previous > 0
        while t < to, rise == nil || set == nil {
            let next = min(t.addingTimeInterval(600), to)
            let current = f(next)
            if (previous < 0) != (current < 0) {
                var lo = t, hi = next
                for _ in 0..<20 {
                    let mid = lo.addingTimeInterval(hi.timeIntervalSince(lo) / 2)
                    if (f(mid) < 0) == (previous < 0) { lo = mid } else { hi = mid }
                }
                let when = lo.addingTimeInterval(hi.timeIntervalSince(lo) / 2)
                if previous < 0 { if rise == nil { rise = when } } else if set == nil { set = when }
            }
            previous = current
            t = next
        }
        let dark: TimeWindow? = {
            guard let s = c.darkStart, let e = c.darkEnd, e > s else { return nil }
            return TimeWindow(start: s, end: e)
        }()
        self.init(rise: rise, set: set, upAtSunset: upAtSunset, moonless: c.moonlessWindows, dark: dark)
    }

    /// "Moonrise 1:12 AM", "Up at sunset, sets 11:40 PM", "Down all night", "Up all night".
    public func summary(time: (Date) -> String) -> String {
        switch (rise, set) {
        case (nil, nil): return upAtSunset ? "Up all night" : "Down all night"
        case (let r?, nil): return "Rises \(time(r))"
        case (nil, let s?): return "Up at sunset, sets \(time(s))"
        case (let r?, let s?):
            return r < s ? "Rises \(time(r)), sets \(time(s))" : "Up at sunset, sets \(time(s)), rises again \(time(r))"
        }
    }

    /// "Moonless dark: 6:40 PM to 11:20 PM", "Moonless dark all night", "No moonless dark".
    public func moonlessSummary(time: (Date) -> String) -> String {
        guard !moonless.isEmpty else { return "No moonless dark" }
        if moonless.count == 1, let dark, moonless[0] == dark { return "Moonless dark all night" }
        return moonless.map { "\(time($0.start)) to \(time($0.end))" }.joined(separator: ", ")
    }
}

/// One night of the outlook strip on Tonight (audit F3): the widget feed already holds tonight and the two
/// following nights the forecast reaches.
public struct OutlookNight: Sendable, Equatable, Identifiable {
    public var night: Date
    public var level: VerdictLevel?
    /// "Clear from 11:00 PM", "No clear spells after dark"; nil without a forecast.
    public var clear: String?
    public var goodHours: Double
    public var rain: String?
    public var moonIllumination: Double

    public var id: Date { night }
}

extension WidgetFeed {
    /// Tonight and the following nights for one rig, in order.
    public func outlook(rigID: String, time: (Date) -> String) -> [OutlookNight] {
        ([self] + (nextNights ?? [])).compactMap { f in
            guard let v = f.rigs.first(where: { $0.rigID == rigID })?.verdict, let night = f.sunset ?? f.darkStart else { return nil }
            return OutlookNight(night: night, level: v.level, clear: VerdictText.clear(v.clear, time: time),
                                goodHours: v.goodHours, rain: v.rain.map { VerdictText.rain($0, time: time) },
                                moonIllumination: f.moonIllumination)
        }
    }
}

extension MoonNight {
    /// When the Moon is above the horizon between sunset and sunrise, for the darkness strip (aesthetics audit E1).
    public func upWindows(sunset: Date, sunrise: Date) -> [TimeWindow] {
        guard sunrise > sunset else { return [] }
        func inNight(_ d: Date?) -> Date? { d.flatMap { $0 > sunset && $0 < sunrise ? $0 : nil } }
        let rise = inNight(rise), set = inNight(set)
        var out: [TimeWindow] = []
        if upAtSunset {
            out.append(TimeWindow(start: sunset, end: set ?? sunrise))
            // It set and rose again before sunrise (rare, near the poles of the month).
            if let set, let rise, rise > set { out.append(TimeWindow(start: rise, end: sunrise)) }
        } else if let rise {
            out.append(TimeWindow(start: rise, end: set.flatMap { $0 > rise ? $0 : nil } ?? sunrise))
        }
        return out
    }
}
