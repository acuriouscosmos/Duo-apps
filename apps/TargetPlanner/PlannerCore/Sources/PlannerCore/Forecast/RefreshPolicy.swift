import Foundation

public enum RefreshTrigger: String, Sendable, Codable, CaseIterable {
    case foreground, background, manual
}

/// Calls and credits on one UTC day, plus the server's latest "credits remaining".
public struct CreditLedger: Sendable, Codable, Equatable {
    public var utcDay: String
    /// Credits booked today: the estimate before each call, corrected to the server's cost after.
    public var creditsUsed: Int
    public var calls: [RefreshTrigger: Int]
    /// APICreditsRemaining from today's last successful call. Kept for the day only: it is unclear
    /// whether v2's allowance is daily or monthly, and a stale low value must not block forever.
    public var creditsRemaining: Int?

    public init(utcDay: String, creditsUsed: Int = 0, calls: [RefreshTrigger: Int] = [:], creditsRemaining: Int? = nil) {
        self.utcDay = utcDay
        self.creditsUsed = creditsUsed
        self.calls = calls
        self.creditsRemaining = creditsRemaining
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
    case creditReserve(remaining: Int)

    public var isAllowed: Bool { self == .allowed }

    public var explanation: String {
        switch self {
        case .allowed: "Allowed"
        case .cacheFresh(let age): "Forecast is only \(Int(age / 60)) min old"
        case .dailyCallLimit(let trigger, let n): "Already \(n) \(trigger.rawValue) refreshes today (UTC)"
        case .creditCeiling(let used): "\(used) credits used today; the app stops at \(RefreshPolicy.dailyCreditCeiling)"
        case .creditReserve(let remaining): "Astrospheric reports \(remaining) credits left; the app keeps \(RefreshPolicy.creditReserve) in reserve"
        }
    }
}

/// Astrospheric v2 credits (third-party notes, Dec 2026): about 130 for a fresh 7-variable forecast,
/// 15 to repeat one within the same model run, 100,000 a month. The call limits (at most 8 a day)
/// keep a month under about 32,000; the daily ceiling and the reserve guard against surprises.
public struct RefreshPolicy: Sendable {
    /// Booked before each call; replaced by the server's APICreditCostOfCall afterwards.
    public static let estimatedCreditsPerCall = 130
    public static let dailyCreditCeiling = 1_300
    /// Don't call when today's reported remaining credits fall below this (5 fresh calls).
    public static let creditReserve = 650

    public var maxCalls: [RefreshTrigger: Int] = [.foreground: 4, .background: 2, .manual: 2]
    public var minCacheAge: [RefreshTrigger: TimeInterval] = [.foreground: 3 * 3600, .background: 3 * 3600, .manual: 3600]

    public init() {}

    public func decide(_ trigger: RefreshTrigger, now: Date, cacheFetchedAt: Date?, ledger: CreditLedger) -> RefreshDecision {
        let today = ledger.current(at: now)
        if today.creditsUsed + Self.estimatedCreditsPerCall > Self.dailyCreditCeiling {
            return .creditCeiling(used: today.creditsUsed)
        }
        if let remaining = today.creditsRemaining, remaining < Self.creditReserve {
            return .creditReserve(remaining: remaining)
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
