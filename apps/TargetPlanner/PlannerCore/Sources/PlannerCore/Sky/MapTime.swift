import Foundation

/// How dark the sky is at a time of tonight, from the Sun's altitude crossings in `NightTimes`.
public enum SkyLight: Int, Sendable, Comparable, CaseIterable {
    /// Sun above −0.833° (sunset and sunrise).
    case day
    /// Sun from the horizon to 12° below (civil and nautical twilight).
    case twilight
    /// Sun 12° to 18° below.
    case astronomicalTwilight
    /// Sun more than 18° below.
    case dark

    public static func < (a: SkyLight, b: SkyLight) -> Bool { a.rawValue < b.rawValue }

    public var label: String {
        switch self {
        case .day: "Daylight"
        case .twilight: "Twilight"
        case .astronomicalTwilight: "Astronomical twilight"
        case .dark: "Astronomical darkness"
        }
    }
}

/// The map's time across tonight (sky map Phase G): the default it opens at, the scrubber's span and tonight's light.
/// Jake's rule (2026-12-18): "the default time should be when astronomical darkness starts if the current time is
/// before then, otherwise the map should open to the current time, with the option to scrub forward or backward".
public struct MapTimeline: Sendable, Equatable {
    public let now: Date
    public let night: NightTimes?
    /// Where the map opens: `SkyViewpoint.mapTime`.
    public let defaultTime: Date
    /// The scrubber's span: sunset to sunrise of tonight, widened to hold the default.
    public let range: ClosedRange<Date>

    /// Scrubber steps (minutes): the slider snaps to `snapMinutes`; the buttons step `stepMinutes`.
    public static let snapMinutes = 5.0
    public static let stepMinutes = 15.0

    public init(now: Date, night: NightTimes?) {
        self.now = now
        self.night = night
        let d = SkyViewpoint.mapTime(now: now, night: night)
        defaultTime = d
        // Tonight's ends, falling back through the twilights; twelve hours about the default without any (polar).
        let start = night.flatMap { $0.sunset ?? $0.nauticalDusk ?? $0.astronomicalDusk }
        let end = night.flatMap { $0.sunrise ?? $0.nauticalDawn ?? $0.astronomicalDawn }
        var lower = start ?? d.addingTimeInterval(-6 * 3_600)
        var upper = end ?? d.addingTimeInterval(6 * 3_600)
        if upper <= lower { upper = lower.addingTimeInterval(12 * 3_600) }
        lower = min(lower, d)
        upper = max(upper, d)
        range = lower...upper
    }

    /// The time the map shows: a scrubbed time while it lies in tonight's span, otherwise the default.
    public func resolve(_ scrubbed: Date?) -> Date {
        guard let s = scrubbed, range.contains(s) else { return defaultTime }
        return s
    }

    /// `date` moved by `minutes` and snapped to the step, kept in the span.
    public func stepped(_ date: Date, minutes: Double) -> Date {
        clamp(Self.snap(date.addingTimeInterval(minutes * 60), minutes: abs(minutes)))
    }

    /// A slider position (0…1 across the span) as a time snapped to `snapMinutes`.
    public func time(at fraction: Double) -> Date {
        let f = min(1, max(0, fraction.isFinite ? fraction : 0))
        return clamp(Self.snap(range.lowerBound.addingTimeInterval(f * span), minutes: Self.snapMinutes))
    }

    /// Where `date` sits across the span, 0…1.
    public func fraction(of date: Date) -> Double {
        guard span > 0 else { return 0 }
        return min(1, max(0, date.timeIntervalSince(range.lowerBound) / span))
    }

    public var span: TimeInterval { range.upperBound.timeIntervalSince(range.lowerBound) }

    private func clamp(_ d: Date) -> Date { min(max(d, range.lowerBound), range.upperBound) }

    /// To whole `minutes` of the clock (UTC minutes; every time zone in use is a whole number of 15 minutes off).
    static func snap(_ d: Date, minutes: Double) -> Date {
        guard minutes > 0 else { return d }
        let s = minutes * 60
        return Date(timeIntervalSince1970: (d.timeIntervalSince1970 / s).rounded() * s)
    }

    /// How dark it is at `date` (from tonight's crossings; daylight outside sunset to sunrise, and without crossings).
    public func light(at date: Date) -> SkyLight {
        guard let n = night else { return .day }
        func inside(_ a: Date?, _ b: Date?) -> Bool {
            guard let a, let b else { return false }
            return date >= a && date < b
        }
        if inside(n.astronomicalDusk, n.astronomicalDawn) { return .dark }
        if inside(n.nauticalDusk, n.nauticalDawn) { return .astronomicalTwilight }
        if inside(n.sunset, n.sunrise) { return .twilight }
        return .day
    }

    /// Tonight's light along the span, as runs (start, end, light) in time order, for the scrubber's backdrop.
    public var bands: [(start: Date, end: Date, light: SkyLight)] {
        let edges = ([night?.sunset, night?.nauticalDusk, night?.astronomicalDusk, night?.astronomicalDawn,
                      night?.nauticalDawn, night?.sunrise].compactMap { $0 } + [range.lowerBound, range.upperBound])
            .filter { range.contains($0) }
        let sorted = Array(Set(edges)).sorted()
        var out: [(start: Date, end: Date, light: SkyLight)] = []
        for (a, b) in zip(sorted, sorted.dropFirst()) where b > a {
            let l = light(at: a.addingTimeInterval(b.timeIntervalSince(a) / 2))
            if let last = out.last, last.light == l {
                out[out.count - 1].end = b
            } else {
                out.append((a, b, l))
            }
        }
        return out
    }
}
