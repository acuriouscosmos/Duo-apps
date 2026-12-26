import Foundation

/// Sun-altitude crossings that bound one night.
public struct NightTimes: Sendable, Equatable {
    public var sunset: Date?
    public var nauticalDusk: Date?
    public var astronomicalDusk: Date?
    public var astronomicalDawn: Date?
    public var nauticalDawn: Date?
    public var sunrise: Date?

    /// When the night is over and "tonight" moves on to the coming one: the end of the dark window at `limit`, or
    /// sunrise on a night that never gets that dark. The widgets use the same rule (`WidgetFeed.end`).
    public func end(limit: DarknessLimit) -> Date? {
        (limit == .astronomical ? astronomicalDawn : nauticalDawn) ?? sunrise
    }
}

public enum Twilight {
    public static let sunriseAltitude = -0.833   // refraction + semidiameter, geometric centre
    public static let nauticalAltitude = -12.0
    public static let astronomicalAltitude = -18.0

    /// Geometric altitude of the Sun's centre.
    public static func sunAltitude(at date: Date, observer: Observer) -> Double {
        let time = AstroTime(date)
        return HorizonMath.horizontal(Sun.position(time).equatorial, time: time, observer: observer).alt
    }

    public enum Direction: Sendable { case rising, setting }

    /// Times the Sun crosses `altitude` between `start` and `end`: scanned on a 5-minute grid,
    /// then refined by bisection to under a second.
    public static func crossings(of altitude: Double, from start: Date, to end: Date, observer: Observer,
                                 step: TimeInterval = 300) -> [(date: Date, direction: Direction)] {
        var result: [(date: Date, direction: Direction)] = []
        var t = start
        var previous = sunAltitude(at: t, observer: observer) - altitude
        while t < end {
            let next = min(t.addingTimeInterval(step), end)
            let current = sunAltitude(at: next, observer: observer) - altitude
            if (previous < 0) != (current < 0) {
                var lo = t, hi = next
                for _ in 0..<20 {
                    let mid = lo.addingTimeInterval(hi.timeIntervalSince(lo) / 2)
                    let v = sunAltitude(at: mid, observer: observer) - altitude
                    if (v < 0) == (previous < 0) { lo = mid } else { hi = mid }
                }
                result.append((lo.addingTimeInterval(hi.timeIntervalSince(lo) / 2), previous < 0 ? .rising : .setting))
            }
            previous = current
            t = next
        }
        return result
    }

    /// The night that starts on the local afternoon of `day`: crossings searched from local noon
    /// of `day` to local noon of the next day, in `timeZone`.
    public static func night(of day: Date, observer: Observer, timeZone: TimeZone) -> NightTimes {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = timeZone
        let noon = cal.date(bySettingHour: 12, minute: 0, second: 0, of: cal.startOfDay(for: day)) ?? day
        let end = noon.addingTimeInterval(86_400)
        func first(_ alt: Double, _ dir: Direction) -> Date? {
            crossings(of: alt, from: noon, to: end, observer: observer).first { $0.direction == dir }?.date
        }
        return NightTimes(sunset: first(sunriseAltitude, .setting),
                          nauticalDusk: first(nauticalAltitude, .setting),
                          astronomicalDusk: first(astronomicalAltitude, .setting),
                          astronomicalDawn: first(astronomicalAltitude, .rising),
                          nauticalDawn: first(nauticalAltitude, .rising),
                          sunrise: first(sunriseAltitude, .rising))
    }
}
