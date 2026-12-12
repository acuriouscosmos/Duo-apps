import Foundation

public enum RefreshTrigger: String, Sendable, Codable, CaseIterable {
    case foreground, background, manual
}

/// Credits and calls used on one UTC day (Astrospheric resets credits at 00:00 UTC).
public struct CreditLedger: Sendable, Codable, Equatable {
    public var utcDay: String
    public var creditsUsed: Int
    public var calls: [RefreshTrigger: Int]

    public init(utcDay: String, creditsUsed: Int = 0, calls: [RefreshTrigger: Int] = [:]) {
        self.utcDay = utcDay
        self.creditsUsed = creditsUsed
        self.calls = calls
    }

    public static func utcDay(of date: Date) -> String {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        let c = cal.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year!, c.month!, c.day!)
    }

    /// This ledger if it is for `now`'s UTC day, otherwise a fresh one.
    public func current(at now: Date) -> CreditLedger {
        let day = Self.utcDay(of: now)
        return day == utcDay ? self : CreditLedger(utcDay: day)
    }
}

public enum RefreshDecision: Sendable, Equatable {
    case allowed
    case cacheFresh(age: TimeInterval)
    case dailyCallLimit(RefreshTrigger, Int)
    case creditCeiling(used: Int)

    public var isAllowed: Bool { self == .allowed }

    public var explanation: String {
        switch self {
        case .allowed: "Allowed"
        case .cacheFresh(let age): "Forecast is only \(Int(age / 60)) min old"
        case .dailyCallLimit(let trigger, let n): "Already \(n) \(trigger.rawValue) refreshes today (UTC)"
        case .creditCeiling(let used): "\(used) of 100 credits used today; the app stops at 80"
        }
    }
}

/// Spec, "Credit budget": 5 credits a call, at most 8 calls (40 credits) a day, never past 80.
public struct RefreshPolicy: Sendable {
    public static let creditsPerCall = 5
    public static let creditCeiling = 80

    public var maxCalls: [RefreshTrigger: Int] = [.foreground: 4, .background: 2, .manual: 2]
    public var minCacheAge: [RefreshTrigger: TimeInterval] = [.foreground: 3 * 3600, .background: 3 * 3600, .manual: 3600]

    public init() {}

    public func decide(_ trigger: RefreshTrigger, now: Date, cacheFetchedAt: Date?, ledger: CreditLedger) -> RefreshDecision {
        let today = ledger.current(at: now)
        if today.creditsUsed + Self.creditsPerCall > Self.creditCeiling {
            return .creditCeiling(used: today.creditsUsed)
        }
        let made = today.calls[trigger, default: 0]
        if made >= maxCalls[trigger, default: 0] {
            return .dailyCallLimit(trigger, made)
        }
        if let fetched = cacheFetchedAt {
            let age = now.timeIntervalSince(fetched)
            if age < minCacheAge[trigger, default: 0] { return .cacheFresh(age: age) }
        }
        return .allowed
    }
}
