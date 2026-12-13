import Foundation
import Observation
import PlannerCore
import WidgetKit

/// App-wide state: forecast cache and refreshes, key status, tonight's astronomy.
@MainActor @Observable
final class AppModel {
    let site = Sites.eastProvidence
    let timeZone = TimeZone(identifier: "America/New_York") ?? .current

    private(set) var entry: ForecastCache.Entry?
    private(set) var ledger: CreditLedger
    private(set) var hasKey: Bool
    private(set) var keyFingerprint: String?
    private(set) var isRefreshing = false
    private(set) var lastMessage: String?
    private(set) var night: NightTimes?
    private(set) var moonIllumination: Double?

    private let keyStore = APIKeyStore()
    private let service: ForecastService

    init() {
        let dir = URL.applicationSupportDirectory.appending(path: "Forecast")
        let cache = ForecastCache(directory: dir)
        let keyStore = APIKeyStore()
        service = ForecastService(client: ForecastClient(), cache: cache, keyProvider: { keyStore.key() })
        entry = cache.load()
        ledger = cache.ledger(at: .now)
        hasKey = keyStore.hasKey
        keyFingerprint = keyStore.fingerprint
        recomputeAstronomy()
    }

    func recomputeAstronomy() {
        let now = Date.now
        // Before local noon, "tonight" is the night that started yesterday evening.
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = timeZone
        let day = cal.component(.hour, from: now) < 12 ? now.addingTimeInterval(-86_400) : now
        night = Twilight.night(of: day, observer: site, timeZone: timeZone)
        moonIllumination = Moon.illumination(AstroTime(now)).fraction
    }

    func saveKey(_ key: String) throws {
        try keyStore.save(key)
        hasKey = keyStore.hasKey
        keyFingerprint = keyStore.fingerprint
        lastMessage = "Key saved."
        Task {
            await service.keyReplaced()
            ledger = await service.ledger()
        }
    }

    /// Foreground refresh: silent when the policy says no (cache fresh, budget).
    func appBecameActive() async {
        recomputeAstronomy()
        writeHeartbeat()
        await refresh(.foreground, quietWhenRefused: true)
    }

    func manualRefresh() async {
        await refresh(.manual, quietWhenRefused: false)
    }

    private func refresh(_ trigger: RefreshTrigger, quietWhenRefused: Bool) async {
        guard !isRefreshing else { return }
        isRefreshing = true
        defer { isRefreshing = false }
        do {
            entry = try await service.refresh(trigger, site: site)
            lastMessage = "Forecast updated."
        } catch {
            if case .refused = error, quietWhenRefused {
                // Normal: cache still fresh or budget reached.
            } else if case .noAPIKey = error, quietWhenRefused {
            } else {
                lastMessage = error.description
            }
        }
        ledger = await service.ledger()
    }

    /// Phase 0 link check, kept so the placeholder widget stays meaningful.
    private func writeHeartbeat() {
        guard let store = SharedFeedStore.sharedKeychain() else { return }
        let previous = try? store.read(Heartbeat.self, from: Heartbeat.key)
        try? store.write(Heartbeat(writtenAt: .now, count: (previous?.count ?? 0) + 1), as: Heartbeat.key)
        WidgetCenter.shared.reloadAllTimelines()
    }

    // MARK: Formatting

    func time(_ date: Date?) -> String {
        guard let date else { return "—" }
        let f = DateFormatter()
        f.timeZone = timeZone
        f.dateFormat = "h:mm a"
        return f.string(from: date)
    }

    var forecastAge: String {
        guard let entry else { return "No forecast yet" }
        let minutes = Int(Date.now.timeIntervalSince(entry.fetchedAt) / 60)
        return minutes < 60 ? "\(minutes) min old" : String(format: "%.1f h old", Double(minutes) / 60)
    }
}
