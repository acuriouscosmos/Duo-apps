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

    public func decision(for trigger: RefreshTrigger) -> RefreshDecision {
        let now = clock()
        return policy.decide(trigger, now: now, cacheFetchedAt: cache.load()?.fetchedAt, ledger: cache.ledger(at: now))
    }

    @discardableResult
    public func refresh(_ trigger: RefreshTrigger, site: Observer) async throws(ForecastError) -> ForecastCache.Entry {
        let now = clock()
        var ledger = cache.ledger(at: now)
        let decision = policy.decide(trigger, now: now, cacheFetchedAt: cache.load()?.fetchedAt, ledger: ledger)
        guard decision.isAllowed else { throw .refused(decision) }
        guard let key = keyProvider(), !key.isEmpty else { throw .noAPIKey }

        // Count the call before it goes out: a failed call may still have cost credits.
        ledger.calls[trigger, default: 0] += 1
        ledger.creditsUsed += RefreshPolicy.creditsPerCall
        try? cache.saveLedger(ledger)

        let raw = try await client.fetchRaw(observer: site, apiKey: key)
        do {
            let entry = try cache.store(raw: raw, fetchedAt: clock())
            if let reported = entry.forecast.creditsUsedToday {
                ledger.creditsUsed = reported      // the server's count wins
                try? cache.saveLedger(ledger)
            }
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
