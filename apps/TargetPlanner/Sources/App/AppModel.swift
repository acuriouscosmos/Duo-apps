import Foundation
import Observation
import PlannerCore
import WidgetKit

/// App-wide state: settings, forecast cache and refreshes, key status, tonight's astronomy, ranking.
@MainActor @Observable
final class AppModel {
    /// Saved on every change. Site or darkness edits rebuild the night's tracks; rig, flags and the
    /// minimum window only re-score.
    var settings: PlannerSettings {
        didSet {
            guard settings != oldValue else { return }
            try? settings.save(to: Self.settingsURL)
            if settings.site != oldValue.site || settings.darknessLimit != oldValue.darknessLimit {
                recomputeAstronomy()
                rebuildTracks(debounce: true)
            } else {
                rescore()
            }
        }
    }
    var site: Observer { settings.site.observer }
    var timeZone: TimeZone { settings.site.timeZone }
    var rig: Rig { settings.activeRig }

    // Ranking
    private(set) var catalog: Catalog?
    private(set) var catalogError: String?
    private(set) var tracks: NightTracks?
    /// Every target scored for the active rig, best first; hidden rows carry `hidden`.
    private(set) var rows: [ScoredTarget] = [] {
        didSet { rowIndex = Dictionary(rows.enumerated().map { ($1.target.id, $0) }, uniquingKeysWith: { a, _ in a }) }
    }
    @ObservationIgnored private var rowIndex: [String: Int] = [:]
    private(set) var isRanking = false
    /// Debug readout: seconds to build the night's tracks and to score them for the rig.
    private(set) var trackSeconds: Double?
    private(set) var scoreSeconds: Double?
    /// 0 = tonight. Up to 60 nights ahead (astronomy only past the forecast).
    var nightOffset = 0 {
        didSet { if nightOffset != oldValue { rebuildTracks(debounce: false) } }
    }
    private var trackTask: Task<Void, Never>?
    private var scoreTask: Task<Void, Never>?

    static let settingsURL = URL.applicationSupportDirectory.appending(path: "Settings/settings.json")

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
        settings = PlannerSettings.load(from: Self.settingsURL)
        let dir = URL.applicationSupportDirectory.appending(path: "Forecast")
        let cache = ForecastCache(directory: dir)
        let keyStore = APIKeyStore()
        service = ForecastService(client: ForecastClient(), cache: cache, keyProvider: { keyStore.key() })
        entry = cache.load()
        ledger = cache.ledger(at: .now)
        hasKey = keyStore.hasKey
        keyFingerprint = keyStore.fingerprint
        recomputeAstronomy()
        loadCatalog()
    }

    func recomputeAstronomy() {
        night = Twilight.night(of: nightDay(0), observer: site, timeZone: timeZone)
        moonIllumination = Moon.illumination(AstroTime(.now)).fraction
    }

    /// A time on the local date whose evening starts night `offset`. Before local noon, "tonight" is
    /// the night that started yesterday evening.
    func nightDay(_ offset: Int) -> Date {
        let now = Date.now
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = timeZone
        let base = cal.component(.hour, from: now) < 12 ? now.addingTimeInterval(-86_400) : now
        let noon = cal.date(bySettingHour: 12, minute: 0, second: 0, of: base) ?? base
        return cal.date(byAdding: .day, value: offset, to: noon) ?? noon
    }

    /// Night label for the picker: "Tonight", "Sun 14 Dec".
    func nightLabel(_ offset: Int) -> String {
        if offset == 0 { return "Tonight" }
        let f = DateFormatter()
        f.timeZone = timeZone
        f.dateFormat = "EEE d MMM"
        return f.string(from: nightDay(offset))
    }

    /// Whether the cached forecast reaches night `offset` at all.
    func forecastCovers(_ offset: Int) -> Bool {
        guard let f = entry?.forecast else { return false }
        let evening = nightDay(offset).addingTimeInterval(9 * 3600)   // about 9 PM local
        return f.hourIndex(for: evening) != nil
    }

    // MARK: Ranking

    private func loadCatalog() {
        guard let url = Bundle.main.url(forResource: "targets", withExtension: "sqlite") else {
            catalogError = "targets.sqlite is missing from the app."
            return
        }
        let minDec = settings.site.observer.latitude - 90
        Task {
            let result = await Task.detached(priority: .userInitiated) { () -> Result<Catalog, Error> in
                Result { try Catalog(url: url, minDec: minDec) }
            }.value
            switch result {
            case .success(let c):
                catalog = c
                rebuildTracks(debounce: false)
            case .failure(let e):
                catalogError = "\(e)"
            }
        }
    }

    /// Rebuilds the rig-independent tracks for the chosen night, then re-scores.
    func rebuildTracks(debounce: Bool) {
        guard let catalog else { return }
        let site = settings.site, limit = settings.darknessLimit, day = nightDay(nightOffset)
        let forecast = entry?.forecast
        // Spec: only targets that can clear the horizon (dec above latitude − 90° + lowest horizon point).
        let cut = site.observer.latitude - 90 + site.horizon.minimum - 1
        let targets = catalog.targets.filter { $0.decDeg > cut }
        trackTask?.cancel()
        isRanking = true
        trackTask = Task {
            if debounce { try? await Task.sleep(for: .milliseconds(400)) }
            guard !Task.isCancelled else { return }
            let built = await Task.detached(priority: .userInitiated) {
                NightTracks.timed(site: site, day: day, limit: limit, forecast: forecast, targets: targets)
            }.value
            guard !Task.isCancelled else { return }
            tracks = built.tracks
            trackSeconds = built.seconds
            rescore()
        }
    }

    /// Scores the current tracks for the active rig and flags.
    func rescore() {
        guard let tracks else { return }
        let rig = settings.activeRig, flags = settings.flags, window = settings.minimumWindowMinutes
        let penalty = settings.estimatePenalty
        scoreTask?.cancel()
        isRanking = true
        scoreTask = Task {
            let scored = await Task.detached(priority: .userInitiated) {
                tracks.timedRanking(rig: rig, flags: flags, minimumWindowMinutes: window, estimatePenalty: penalty)
            }.value
            guard !Task.isCancelled else { return }
            rows = scored.rows
            scoreSeconds = scored.seconds
            isRanking = false
        }
    }

    /// Tonight's best visible targets.
    func topTargets(_ n: Int) -> [ScoredTarget] {
        Array(rows.lazy.filter { $0.hidden == nil }.prefix(n))
    }

    func row(for id: String) -> ScoredTarget? { rowIndex[id].map { rows[$0] } }

    func setFlag(_ flag: TargetFlag?, for id: String) {
        settings.flags[id] = flag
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
            rebuildTracks(debounce: false)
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
        return minutes < 60 ? "\(minutes) minutes old" : String(format: "%.1f hours old", Double(minutes) / 60)
    }
}
