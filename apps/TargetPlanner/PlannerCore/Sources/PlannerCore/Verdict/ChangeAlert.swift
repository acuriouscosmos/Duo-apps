import Foundation

/// The verdict a change alert compares between forecast updates for one night and rig (audit F12; since the weather-aware
/// runs, Phase C, only GO against NO-GO). Stored by the app after each publish.
public struct VerdictSnapshot: Codable, Sendable, Equatable {
    public var level: VerdictLevel?
    /// The last GO or NO-GO: a night that drops to MARGINAL on its way to NO-GO still turned from GO.
    public var call: VerdictLevel?
    /// When the forecasts it was made from were fetched: with the same ones, a changed verdict is a changed setting.
    public var forecast: Date?
    public var service: Date?

    /// `old`: the snapshot this one replaces.
    public init(level: VerdictLevel?, after old: VerdictSnapshot? = nil, forecast: Date? = nil, service: Date? = nil) {
        self.level = level
        call = level == .go || level == .noGo ? level : old?.call ?? old?.level.flatMap { $0 == .marginal ? nil : $0 }
        self.forecast = forecast
        self.service = service
    }
}

/// One reason to alert before dusk. Jake, 2026-12-22: only when tonight's pick changes, or GO becomes NO-GO or the reverse.
public enum TonightChange: Sendable, Equatable {
    case verdict(from: VerdictLevel, to: VerdictLevel)
    /// Tonight's pick in words, before and now; nil for nothing to shoot.
    case pick(from: String?, to: String?)
}

public enum ChangeAlert {
    /// Changes worth an alert, the verdict first. Nothing on the first look at a night (no old snapshot) or when only a
    /// setting changed; `replaced` is the pick a forecast changed (`TonightPick.Published.replaced`), so it is nil then too.
    /// Each change is stored as it is found, so it is told once.
    public static func changes(from old: VerdictSnapshot?, to new: VerdictSnapshot, replaced: TonightPick? = nil,
                               pick: TonightPick? = nil) -> [TonightChange] {
        var out: [TonightChange] = []
        if let old, old.forecast != new.forecast || old.service != new.service,
           let was = old.call, let now = new.call, was != now { out.append(.verdict(from: was, to: now)) }
        if let replaced, let pick, replaced.words != pick.words { out.append(.pick(from: replaced.words, to: pick.words)) }
        return out
    }

    /// Notification title for the changes (nil for none).
    public static func title(_ changes: [TonightChange], rigName: String) -> String? {
        switch changes.first {
        case .verdict(_, let to): "Tonight on \(rigName) is now \(to.rawValue)"
        case .pick: "Tonight's pick changed"
        case nil: nil
        }
    }

    /// One sentence per change, in order: "Was GO.", "Now IC 443 with D2 (was LDN 1622 with UV/IR cut)."
    public static func lines(_ changes: [TonightChange]) -> [String] {
        changes.map { c in
            switch c {
            case .verdict(let from, _): "Was \(from.rawValue)."
            case .pick(let from, let to): "Now \(to ?? "nothing to shoot") (was \(from ?? "nothing to shoot"))."
            }
        }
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
