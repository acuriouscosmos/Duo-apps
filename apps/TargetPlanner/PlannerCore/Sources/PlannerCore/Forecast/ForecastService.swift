import Foundation

/// Credit-guarded refresh: policy check (no network if refused) → fetch → decode → cache → ledger.
public actor ForecastService {
    public let client: ForecastClient
    public let cache: ForecastCache
    public var policy: RefreshPolicy
    private let keyProvider: @Sendable () -> String?
    private let clock: @Sendable () -> Date

    public init(client: ForecastClient, cache: ForecastCache, policy: RefreshPolicy = RefreshPolicy(),
                keyProvider: @escaping @Sendable () -> String?, clock: @escaping @Sendable () -> Date = { Date() }) {
        self.client = client
        self.cache = cache
        self.policy = policy
        self.keyProvider = keyProvider
        self.clock = clock
    }

    public func ledger() -> CreditLedger { cache.ledger(at: clock()) }

    public func cached() -> ForecastCache.Entry? { cache.load() }

    /// A cached forecast for another site counts as no cache (audit B15).
    func cacheFetchedAt(for site: Observer?) -> Date? {
        guard let entry = cache.load() else { return nil }
        if let site, !entry.isFor(site) { return nil }
        return entry.fetchedAt
    }

    public func decision(for trigger: RefreshTrigger, site: Observer? = nil) -> RefreshDecision {
        let now = clock()
        return policy.decide(trigger, now: now, cacheFetchedAt: cacheFetchedAt(for: site), ledger: cache.ledger(at: now))
    }

    /// A new key gets fresh call limits for today (earlier failures were likely the old key's).
    /// Booked credits are kept, so the daily credit ceiling still holds.
    public func keyReplaced() {
        var ledger = cache.ledger(at: clock())
        ledger.calls = [:]
        try? cache.saveLedger(ledger)
    }

    @discardableResult
    public func refresh(_ trigger: RefreshTrigger, site: Observer) async throws(ForecastError) -> ForecastCache.Entry {
        let now = clock()
        var ledger = cache.ledger(at: now)
        let decision = policy.decide(trigger, now: now, cacheFetchedAt: cacheFetchedAt(for: site), ledger: ledger)
        guard decision.isAllowed else { throw .refused(decision) }
        guard let key = keyProvider(), !key.isEmpty else { throw .noAPIKey }

        // Count the call before it goes out: a failed call may still have cost credits.
        ledger.calls[trigger, default: 0] += 1
        ledger.creditsUsed += RefreshPolicy.estimatedCreditsPerCall
        try? cache.saveLedger(ledger)

        let raw: Data
        do {
            raw = try await client.fetchRaw(observer: site, apiKey: key)
        } catch {
            // A refused key or request (400/401/403) returns no forecast, so it doesn't use up a
            // call: the user can fix the key and retry. Its credits stay booked, and the
            // daily credit ceiling still bounds retries.
            switch error {
            case .unauthorized, .badRequest, .rateLimited:
                ledger.calls[trigger, default: 1] -= 1
                try? cache.saveLedger(ledger)
            case .notSent:
                // Code audit C1: the request never left the phone, so neither the call nor its credits count.
                // (Opening the app four times with no signal used to block refreshes until midnight UTC.)
                ledger.calls[trigger, default: 1] -= 1
                ledger.creditsUsed = max(ledger.creditsUsed - RefreshPolicy.estimatedCreditsPerCall, 0)
                try? cache.saveLedger(ledger)
            default: break
            }
            throw error
        }
        do {
            let entry = try cache.store(raw: raw, fetchedAt: clock(), site: site)
            // The server's numbers replace the estimate.
            if let cost = entry.forecast.creditCost {
                ledger.creditsUsed += cost - RefreshPolicy.estimatedCreditsPerCall
            }
            if let remaining = entry.forecast.creditsRemaining { ledger.creditsRemaining = remaining }
            try? cache.saveLedger(ledger)
            return entry
        } catch {
            throw .decoding("\(error)")
        }
    }

}

/// Sites the app knows. Phase 1 has one fixed default; the site editor arrives in Phase 2.
public enum Sites {
    public static let eastProvidence = Observer(latitude: 41.81, longitude: -71.37, elevation: 15)
}
