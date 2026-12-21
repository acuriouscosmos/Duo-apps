import Foundation

/// What a change alert compares between forecast updates for one night and rig (audit F12, package 8). Stored by
/// the app after each publish; the next publish before dusk compares against it.
public struct VerdictSnapshot: Codable, Sendable, Equatable {
    public var level: VerdictLevel?
    /// The best window (clear window) of the verdict.
    public var window: TimeWindow?
    public var rain: RainLevel?
    /// "rain", "snow"… (the NWS's word), for the alert's wording.
    public var rainKind: String?

    public init(level: VerdictLevel?, window: TimeWindow?, rain: RainLevel?, rainKind: String? = nil) {
        self.level = level
        self.window = window
        self.rain = rain
        self.rainKind = rainKind
    }

    public init(_ v: NightVerdict) {
        self.init(level: v.level, window: v.bestWindow, rain: v.rain?.level, rainKind: v.rain?.kind)
    }
}

/// One reason to alert before dusk.
public enum VerdictChange: Sendable, Equatable {
    /// A whole-level move (GO, MARGINAL, NO-GO), as before package 8.
    case level(from: VerdictLevel, to: VerdictLevel)
    /// The best window's start or end moved by `ChangeAlert.windowShift` or more.
    case window(from: TimeWindow, to: TimeWindow)
    /// Rain (or snow) became likely; it wasn't before.
    case rainLikely(kind: String?)
}

public enum ChangeAlert {
    /// Two hours (audit F12).
    public static let windowShift: TimeInterval = 2 * 3600

    /// Changes worth an alert, most important first. Nothing on the first look at a night (no old snapshot).
    public static func changes(from old: VerdictSnapshot?, to new: VerdictSnapshot) -> [VerdictChange] {
        guard let old else { return [] }
        var out: [VerdictChange] = []
        if let was = old.level, let now = new.level, now.differs(from: was) { out.append(.level(from: was, to: now)) }
        if let a = old.window, let b = new.window,
           abs(b.start.timeIntervalSince(a.start)) >= windowShift - 1 || abs(b.end.timeIntervalSince(a.end)) >= windowShift - 1 {
            out.append(.window(from: a, to: b))
        }
        if new.rain == .likely, old.rain != .likely { out.append(.rainLikely(kind: new.rainKind)) }
        return out
    }

    /// Notification title for the changes (nil for none): the level when it moved, else the first other change.
    public static func title(_ changes: [VerdictChange], rigName: String) -> String? {
        guard let first = changes.first else { return nil }
        switch first {
        case .level(_, let to): return "Tonight on \(rigName) is now \(to.rawValue)"
        case .window: return "Tonight's clear window moved"
        case .rainLikely(let kind): return "\(word(kind)) now likely tonight"
        }
    }

    /// One sentence per change, in order: "Was MARGINAL.", "Best window now 1:00 AM to 4:00 AM (was 9:00 PM to
    /// midnight).", "Rain now likely."
    public static func lines(_ changes: [VerdictChange], window: (TimeWindow) -> String) -> [String] {
        changes.map { c in
            switch c {
            case .level(let from, _): "Was \(from.rawValue)."
            case .window(let from, let to): "Best window now \(window(to)) (was \(window(from)))."
            case .rainLikely(let kind): "\(word(kind)) now likely."
            }
        }
    }

    /// "Rain", "Snow", "Thunderstorms"; "Rain or snow" when the NWS names nothing.
    static func word(_ kind: String?) -> String {
        guard let k = kind, !k.isEmpty else { return "Rain or snow" }
        return k.prefix(1).uppercased() + k.dropFirst()
    }
}

/// The app keeps the last verdict per night and rig in its preferences under "verdict.<year>-<month>-<day>.<rig>"
/// (and the same with ".snapshot"). Only tonight's is ever read, so older ones are dropped (code audit C17).
public enum VerdictRecords {
    public static let prefix = "verdict."

    /// The keys among `keys` that are verdict entries for nights more than `keepDays` before `today`. Keys of any
    /// other shape are never returned.
    public static func staleKeys(_ keys: some Sequence<String>, today: Date, timeZone: TimeZone,
                                 keepDays: Int = 7) -> [String] {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = timeZone
        guard let cutoff = cal.date(byAdding: .day, value: -keepDays, to: cal.startOfDay(for: today)) else { return [] }
        return keys.filter { key in
            guard key.hasPrefix(prefix) else { return false }
            // "2026-12-21" is everything up to the next full stop; a rig id may hold full stops of its own.
            let rest = key.dropFirst(prefix.count)
            guard let end = rest.firstIndex(of: "."), end < rest.index(before: rest.endIndex) else { return false }
            let parts = rest[..<end].split(separator: "-", omittingEmptySubsequences: false)
            guard parts.count == 3, let y = Int(parts[0]), let m = Int(parts[1]), let d = Int(parts[2]),
                  y > 2000, (1...12).contains(m), (1...31).contains(d),
                  let night = cal.date(from: DateComponents(year: y, month: m, day: d)) else { return false }
            return night < cutoff
        }
    }
}
