import BackgroundTasks
import Foundation
import Observation
import UserNotifications
import PlannerCore
import WidgetKit

/// App-wide state: settings, forecast cache and refreshes, key status, tonight's astronomy, ranking.
@MainActor @Observable
final class AppModel {
    /// Saved on every change. Each change then does only the work it calls for (`SettingsChange`, code audit
    /// C13): site or darkness edits rebuild the night's tracks; rig, flags and filters re-rank; thresholds, plan
    /// timing and notification settings publish again; a name is only saved.
    var settings: PlannerSettings {
        didSet {
            guard settings != oldValue else { return }
            persist("settings.json") { try settings.save(to: Self.settingsURL) }
            // The first change acts at once; changes that follow within 300 ms (a held stepper, typing) wait for
            // the last one.
            let now = ContinuousClock.now
            let rapid = lastSettingsChange.map { now - $0 < .milliseconds(300) } ?? false
            lastSettingsChange = now
            switch SettingsChange.kind(from: oldValue, to: settings) {
            case .tracks:
                recomputeAstronomy()
                rebuildTracks(debounce: true)
                reloadCatalogIfTheCutMoved()
                // A new location: the cached forecast is another site's, so fetch one as soon as the policy allows.
                if settings.site.observer != oldValue.site.observer, entry?.isFor(site) == false {
                    Task { await refresh(.foreground, quietWhenRefused: true) }
                }
            case .ranking:
                rescore(debounce: rapid)
            case .publish:
                schedulePublish()
            case .saveOnly, .none:
                break
            }
            if settings.flags != oldValue.flags || settings.activeRigID != oldValue.activeRigID
                || settings.site != oldValue.site || settings.darknessLimit != oldValue.darknessLimit
                || settings.seasonAlertOn != oldValue.seasonAlertOn {
                refreshProjectWatch()
            }
        }
    }
    /// The sky map's camera, layers and tile packs (Map tab). Lives here so it outlives any view.
    let skyMap = SkyMapModel()
    /// The real-sky pictures in the target rows and on target pages.
    let targetPictures = TargetImageModel()
    /// The plan "Build the next plan" was pressed on, while the builder is open. It is marked finished only when
    /// the builder saves another plan (code audit C11); cancelling leaves it as it was.
    @ObservationIgnored var planBeingReplaced: UUID?

    var site: Observer { settings.site.observer }
    var timeZone: TimeZone { settings.site.timeZone }
    var rig: Rig { settings.activeRig }

    /// Plans, the record of each target (logged nights, goals, notes, framing) and integration results. Saved on
    /// every change, to the record file (`userLogURL`); the file from before the record is never written.
    var userLog: UserLog {
        didSet {
            guard userLog != oldValue else { return }
            persist(Self.userLogURL.lastPathComponent) { try userLog.save(to: Self.userLogURL) }
            schedulePublish()
            refreshProjectWatch()
        }
    }
    /// The active plan re-timed for tonight.
    private(set) var tonightPlan: TonightPlan?
    /// Publishes in flight: only the newest one's results are kept (audit B14).
    @ObservationIgnored private var publishRuns = RunGeneration()
    @ObservationIgnored private var publishTask: Task<Void, Never>?
    @ObservationIgnored private var lastSettingsChange: ContinuousClock.Instant?

    /// Coalesces rapid changes (every hour-stepper tap saves) into one publish 300 ms after the last (audit B14).
    func schedulePublish() {
        publishTask?.cancel()
        publishTask = Task {
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }
            await publishTonight()
        }
    }

    nonisolated struct TonightPlan: Sendable {
        let planID: UUID
        let steps: [Date]
        let tracks: [PlanTrack]
        let timings: [EntryTiming]
        /// Tomorrow night's timings for the same plan (audit F8), astronomy only past the forecast.
        var tomorrow: [EntryTiming] = []
        /// Re-timed from this time on ("From now", audit F1); nil for the whole night.
        var from: Date? = nil

        func timing(_ entryID: UUID) -> EntryTiming? { timings.first { $0.entryID == entryID } }
        func tomorrowTiming(_ entryID: UUID) -> EntryTiming? { tomorrow.first { $0.entryID == entryID } }
    }

    /// The pick `tonightPlan` was made from, kept from one publish to the next (weather-aware runs, Phase C); nil without an
    /// active plan.
    private(set) var tonightPick: TonightPick? = Notifier.storedPick()

    /// Forgets tonight's pick, so the next publish chooses freely; also once its first window has started.
    func chooseTonightAgain() {
        tonightPick = nil
        Notifier.storePick(nil)
        Task { await publishTonight() }
    }

    /// "From now" (audit F1): tonight's ranking and the plan count only what is left of the night. Not saved: it
    /// starts off each launch. While on, the list re-ranks every 10 minutes.
    var fromNow = false {
        didSet {
            guard fromNow != oldValue else { return }
            rebuildTracks(debounce: false)
            fromNowTask?.cancel()
            guard fromNow else { return }
            fromNowTask = Task { [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(600))
                    guard !Task.isCancelled, let self, self.fromNow else { return }
                    self.rebuildTracks(debounce: false)
                }
            }
        }
    }
    @ObservationIgnored private var fromNowTask: Task<Void, Never>?
    /// The start time the ranking uses: now with "From now" on tonight, else nil (whole night).
    var rankFrom: Date? { fromNow && nightOffset == 0 ? Date.now : nil }
    /// Tonight's Moon times (audit F4), from the last publish.
    private(set) var moonNight: MoonNight?
    /// Tonight's Moon by line through D1 and D2 (audit F16).
    private(set) var moonLines: MoonLineEffect?

    /// Percentiles among targets that frame on a rig (audit D8), built once per rig and catalog.
    @ObservationIgnored private var rigIndexes: [String: BrightnessIndex] = [:]
    func brightnessIndex(for rig: Rig) -> BrightnessIndex? {
        guard let catalog else { return nil }
        let key = "\(rig.id) \(rig.fovLongDeg) \(rig.fovShortDeg)"
        if let index = rigIndexes[key] { return index }
        let index = BrightnessIndex(targets: catalog.targets, rig: rig)
        rigIndexes[key] = index
        return index
    }

    /// "Also in this field" groups (audit F15), by target, rig and camera angle; worked out off the main thread.
    private(set) var fieldGroups: [String: FieldGroup] = [:]
    @ObservationIgnored private var fieldGroupsPending: Set<String> = []

    private func fieldGroupKey(_ t: Target, rig: Rig) -> String {
        "\(t.id) \(rig.id) \(rig.fovLongDeg) \(rig.fovShortDeg) \(rig.cameraAngle)"
    }

    /// The group for a target on the active rig, once worked out (`loadFieldGroup`).
    func fieldGroup(for t: Target) -> FieldGroup? { fieldGroups[fieldGroupKey(t, rig: rig)] }

    /// Works out a target's group on the active rig (about 10 to 100 ms over the whole catalog).
    func loadFieldGroup(for t: Target) async {
        let rig = rig
        let key = fieldGroupKey(t, rig: rig)
        guard fieldGroups[key] == nil, !fieldGroupsPending.contains(key), let targets = catalog?.targets else { return }
        fieldGroupsPending.insert(key)
        let group = await Task.detached(priority: .userInitiated) {
            FieldGroup.build(for: t, rig: rig, candidates: targets)
        }.value
        fieldGroupsPending.remove(key)
        if fieldGroups.count > 64 { fieldGroups.removeAll() }
        fieldGroups[key] = group
    }

    /// Mosaics and the filters in the wheel, as the ranking uses them.
    var estimateOptions: EstimateOptions {
        EstimateOptions(mosaicRigIDs: settings.mosaicRigIDs, filters: settings.filtersInWheel,
                        narrowbandMoonlight: settings.narrowbandMoonlight)
    }

    // Ranking
    private(set) var catalog: Catalog?
    @ObservationIgnored private(set) var catalogIndex: [String: Target] = [:]
    private(set) var catalogError: String?
    private(set) var tracks: NightTracks?
    /// Every target scored for the active rig, best first; hidden rows carry `hidden`.
    private(set) var rows: [ScoredTarget] = [] {
        didSet {
            rowIndex = Dictionary(rows.enumerated().map { ($1.target.id, $0) }, uniquingKeysWith: { a, _ in a })
            rowsVersion &+= 1
        }
    }
    /// Counts each published ranking, so lists animate into a new order when the ranking changes and not while a
    /// search is typed (aesthetics audit D1).
    private(set) var rowsVersion = 0
    /// "Open Settings" buttons in empty states open the Settings sheet.
    func requestOpenSettings() { showSettings = true }
    @ObservationIgnored private var rowIndex: [String: Int] = [:]
    private(set) var isRanking = false
    /// Debug readout: seconds to build the night's tracks and to score them for the rig.
    private(set) var trackSeconds: Double?
    private(set) var scoreSeconds: Double?
    /// 0 = tonight. Up to 60 nights ahead (astronomy only past the forecast).
    var nightOffset = 0 {
        didSet { if nightOffset != oldValue { rebuildTracks(debounce: false) } }
    }
    /// The night the current tracks were built for, to notice when "tonight" has moved on (`nightDay`).
    @ObservationIgnored private var tracksDay: Date?
    private var trackTask: Task<Void, Never>?
    private var scoreTask: Task<Void, Never>?
    private var catalogTask: Task<Void, Never>?
    /// The declination cut the catalog in memory was read with, and a pending re-read after the latitude moved.
    @ObservationIgnored private var catalogMinDec: Double?
    @ObservationIgnored private var catalogReload: Task<Void, Never>?

    // Season (audit F2, package 6) and the morning log reminder (audit F9, package 5); see AppModel+Season and
    // AppModel+Logging.
    /// The night each visible target drops below two dark hours, when within 30 nights of the night on screen.
    private(set) var seasonEnds: [String: Date] = [:]
    @ObservationIgnored var seasonTagTask: Task<Void, Never>?
    /// The year of nights the target pages share, and the key it was built for.
    @ObservationIgnored var seasonSkyCache: (key: String, sky: SeasonSky)?
    /// Past weather over the same year, and each plan's likely finish (AppModel+Finish).
    @ObservationIgnored var typicalNightsCache: (key: String, nights: TypicalNights?)?
    @ObservationIgnored var finishCache: [UUID: (key: String, plan: Plan, finish: LikelyFinish)] = [:]
    @ObservationIgnored var seasonSkyTask: (key: String, task: Task<SeasonSky, Never>)?
    /// The night whose log reminder the user dismissed with "Nothing captured".
    var logReminderDismissed: Date? = UserDefaults.standard.object(forKey: "logReminder.dismissed") as? Date {
        didSet { UserDefaults.standard.set(logReminderDismissed, forKey: "logReminder.dismissed") }
    }
    /// Bumped when the stored reminder records change, so the banner re-reads them.
    var logReminderRevision = 0

    func setSeasonEnds(_ ends: [String: Date]) { seasonEnds = ends }

    // Project watch (feature audit FS4): targets in progress or shortlisted, with hours against goals and what is
    // left of each season. See ProjectWatchViews.swift.
    private(set) var projectWatch: [ProjectWatch.Item] = []
    @ObservationIgnored var watchTask: Task<Void, Never>?
    /// Seasons worked out for the watch, and the site and night they were built for.
    @ObservationIgnored var watchSeasons: (key: String, seasons: [String: Season])?

    func setProjectWatch(_ items: [ProjectWatch.Item]) {
        if items != projectWatch { projectWatch = items }
    }

    // Tonight (night 0), shared with the widgets and the notifications.
    /// The last feed written for the widgets: tonight's verdict per rig, cloud, Moon and top targets.
    private(set) var feed: WidgetFeed?
    /// Set by a successful forecast refresh; the next publish compares verdicts for a change alert.

    static let refreshTaskID = "TargetPlanner.refresh"

    static let settingsURL = URL.applicationSupportDirectory.appending(path: "Settings/settings.json")
    /// Saved format 2 (feature audit FS1). A new file name, so a build from before the record never reads or
    /// writes it; that build's own file is left as it was at the upgrade.
    static let userLogURL = URL.applicationSupportDirectory.appending(path: "Settings/userlog-v2.json")
    static let legacyUserLogURL = URL.applicationSupportDirectory.appending(path: "Settings/userlog.json")
    /// The forecast as it stood on recent nights, for the conditions kept with a logged night (feature audit FS5).
    static let nightSkyURL = URL.applicationSupportDirectory.appending(path: "Settings/night-sky.json")
    @ObservationIgnored var nightSky: [String: NightSkyRecord] = [:]
    @ObservationIgnored var conditionsContext: (key: String, context: NightContext)?
    /// When this launch moved the older file's hours into the record; shown once in the Logbook.
    var recordUpgradeNote: String? = UserDefaults.standard.string(forKey: "record.upgradeNote") {
        didSet { UserDefaults.standard.set(recordUpgradeNote, forKey: "record.upgradeNote") }
    }
    /// Daily copies, kept-aside unreadable files and pre-import copies. In Documents, so they show in Files
    /// (On My iPhone, Target Planner, Backups).
    static let backupsURL = URL.documentsDirectory.appending(path: "Backups")

    /// Saved files that failed to read at launch (audit B1): shown as a banner until dismissed.
    var storageProblems: [LoadProblem] = []
    /// The last failed save, shown in the banner.
    private(set) var saveError: String?
    /// Files whose unreadable original couldn't be copied aside: never saved over this session.
    @ObservationIgnored private var blockedSaves: Set<String> = []
    /// A launch read failed: no daily copy this session (it would hold defaults).
    @ObservationIgnored private(set) var hadLoadProblem = false

    func isSaveBlocked(_ file: String) -> Bool { blockedSaves.contains(file) }
    func unblockSaves() { blockedSaves = []; hadLoadProblem = false }
    func clearSaveError() { if saveError != nil { saveError = nil } }
    func recordSaveError(_ text: String) { saveError = text }
    func dismissStorageBanner() { storageProblems = []; saveError = nil }

    private(set) var entry: ForecastCache.Entry?
    /// The cached forecast if it is for the current site; another site's forecast is never used (audit B15).
    var forecastEntry: ForecastCache.Entry? { entry.flatMap { $0.isFor(site) ? $0 : nil } }
    private(set) var ledger: CreditLedger
    /// Settings is a sheet opened by the gear button on each tab (`SettingsToolbarItem`), not a tab.
    var showSettings = false
    private(set) var hasKey: Bool
    private(set) var keyFingerprint: String?
    private(set) var isRefreshing = false
    private(set) var lastMessage: String?
    private(set) var night: NightTimes?
    private(set) var moonIllumination: Double?

    private let keyStore = APIKeyStore()
    private let service: ForecastService

    /// National Weather Service precipitation (rain warning), cached with the site's grid URL.
    nonisolated struct PrecipCache: Codable, Sendable {
        var latitude: Double
        var longitude: Double
        var gridURL: URL?
        var forecast: PrecipForecast?
        var outsideCoverage = false
    }
    private(set) var precip: PrecipCache?
    static let precipURL = URL.applicationSupportDirectory.appending(path: "Forecast/nws.json")
    /// Minutes between National Weather Service fetches (it updates about hourly; the service is free).
    static let precipMaxAgeMinutes = 60.0

    /// The app's one model: the Shortcuts action (`RefreshForecastIntent`) runs without a window and needs the same one.
    static let shared = AppModel()

    init() {
        let loadedSettings = PlannerSettings.loadSafely(from: Self.settingsURL, keepIn: Self.backupsURL)
        // The record file if there is one; else the file from before the record, which is moved across as it is read.
        let fm = FileManager.default
        let hasRecordFile = fm.fileExists(atPath: Self.userLogURL.path(percentEncoded: false))
        let upgrading = !hasRecordFile && fm.fileExists(atPath: Self.legacyUserLogURL.path(percentEncoded: false))
        let loadedLog = UserLog.loadSafely(from: upgrading ? Self.legacyUserLogURL : Self.userLogURL, keepIn: Self.backupsURL)
        settings = loadedSettings.value
        userLog = loadedLog.value
        let problems = [loadedSettings.problem, loadedLog.problem].compactMap { $0 }
        storageProblems = problems
        blockedSaves = Set(problems.filter { $0.keptAs == nil }.map(\.file))
        hadLoadProblem = !problems.isEmpty
        let dir = URL.applicationSupportDirectory.appending(path: "Forecast")
        let cache = ForecastCache(directory: dir)
        let keyStore = APIKeyStore()
        service = ForecastService(client: ForecastClient(), cache: cache, keyProvider: { keyStore.key() })
        entry = cache.load()
        precip = (try? Data(contentsOf: Self.precipURL)).flatMap { try? JSONDecoder().decode(PrecipCache.self, from: $0) }
        ledger = cache.ledger(at: .now)
        hasKey = keyStore.hasKey
        keyFingerprint = keyStore.fingerprint
        UNUserNotificationCenter.current().delegate = NotificationPresenter.shared
        feed = SharedFeedStore.sharedKeychain().flatMap { try? $0.read(WidgetFeed.self, from: WidgetFeed.key) }
        nightSky = (try? Data(contentsOf: Self.nightSkyURL))
            .flatMap { try? SafeStore.decoder(lenient: false).decode([String: NightSkyRecord].self, from: $0) } ?? [:]
        if upgrading { finishRecordUpgrade(problem: loadedLog.problem) }
        recomputeAstronomy()
        loadCatalog()
    }

    /// Tonight's verdict for the active rig, from the last publish.
    var verdict: NightVerdict? { feed?.rig(settings.activeRigID)?.verdict }
    var formatter: NightFormatter { NightFormatter(timeZone: timeZone) }

    func recomputeAstronomy() {
        night = Twilight.night(of: nightDay(0), observer: site, timeZone: timeZone)
        moonIllumination = Moon.illumination(AstroTime(.now)).fraction
    }

    /// Noon on the local date whose evening starts night `offset`. "Tonight" moves on to the coming night
    /// when the dark window ends (Jake, 2026-12-25; before that it was sunrise): no hours are left in it to rank.
    /// The arithmetic is `NightMath` in PlannerCore (code audit C18), tested across the clock changes.
    func nightDay(_ offset: Int) -> Date {
        let tonight = NightMath.tonight(now: .now, timeZone: timeZone) { endOfNight($0) }
        return NightMath.noon(tonight, addingNights: offset, timeZone: timeZone)
    }

    /// The night that hours logged now belong to. Before local noon it is still the night that started
    /// yesterday evening, so a morning log goes to last night (`NightMath`, tested across the clock changes).
    func logNight() -> Date { NightMath.logNight(now: .now, timeZone: timeZone) }

    /// "Last night" between the end of the dark window and noon (when logging still goes to last night), else "Tonight".
    var logNightLabel: String { NightMath.logNightLabel(now: .now, timeZone: timeZone, tonight: nightDay(0)) }

    @ObservationIgnored private var nightEndCache: (day: Date, site: Site, limit: DarknessLimit, end: Date)?

    /// The end of the night that starts on `day`'s evening (6 AM local if the Sun neither gets that low nor rises).
    private func endOfNight(_ day: Date) -> Date {
        let limit = settings.darknessLimit
        if let c = nightEndCache, c.day == day, c.site == settings.site, c.limit == limit { return c.end }
        let end = Twilight.night(of: day, observer: site, timeZone: timeZone).end(limit: limit) ?? day.addingTimeInterval(18 * 3600)
        nightEndCache = (day, settings.site, limit, end)
        return end
    }

    /// Night label for the picker: "Tonight", "Sun 14 Dec".
    func nightLabel(_ offset: Int) -> String {
        if offset == 0 { return "Tonight" }
        return DateLabels.string(nightDay(offset), format: "EEE d MMM", timeZone: timeZone)
    }

    /// Whether the cached forecast reaches night `offset` at all.
    func forecastCovers(_ offset: Int) -> Bool {
        guard let f = forecastEntry?.forecast else { return false }
        let evening = nightDay(offset).addingTimeInterval(9 * 3600)   // about 9 PM local
        return f.hourIndex(for: evening) != nil
    }

    // MARK: Ranking

    /// The catalog is read with a cut at the declination that never rises (latitude minus 90°). When the site's
    /// latitude moves, it is read again with the new cut, so targets a more southern site can see don't stay
    /// missing until the next launch (code audit C10). The catalog in use stays until the new one is in.
    private func reloadCatalogIfTheCutMoved() {
        guard let loaded = catalogMinDec, abs(settings.site.observer.latitude - 90 - loaded) > 0.01 else { return }
        catalogReload?.cancel()
        catalogReload = Task {
            // Wait out typing in the latitude field.
            try? await Task.sleep(for: .milliseconds(800))
            guard !Task.isCancelled else { return }
            loadCatalog()
        }
    }

    private func loadCatalog() {
        guard let url = Bundle.main.url(forResource: "targets", withExtension: "sqlite") else {
            catalogError = "targets.sqlite is missing from the app."
            return
        }
        let minDec = settings.site.observer.latitude - 90
        catalogMinDec = minDec
        catalogTask = Task {
            let result = await Task.detached(priority: .userInitiated) { () -> Result<Catalog, Error> in
                Result { try Catalog(url: url, minDec: minDec) }
            }.value
            switch result {
            case .success(let c):
                catalog = c
                rigIndexes = [:]
                catalogIndex = Dictionary(c.targets.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
                rebuildTracks(debounce: false)
                fillMissingConditions()
                refreshProjectWatch()
            case .failure(let e):
                catalogError = "\(e)"
            }
        }
    }

    /// Rebuilds the rig-independent tracks for the chosen night, then re-scores.
    func rebuildTracks(debounce: Bool) {
        guard let catalog else { return }
        let site = settings.site, limit = settings.darknessLimit, day = nightDay(nightOffset)
        let forecast = forecastEntry?.forecast, from = rankFrom
        tracksDay = day
        // Spec: only targets that can clear the horizon (dec above latitude − 90° + lowest horizon point).
        let cut = site.observer.latitude - 90 + site.horizon.minimum - 1
        let targets = catalog.targets.filter { $0.decDeg > cut }
        trackTask?.cancel()
        isRanking = true
        trackTask = Task {
            if debounce { try? await Task.sleep(for: .milliseconds(400)) }
            guard !Task.isCancelled else { return }
            let built = await Self.offMain(priority: .userInitiated) {
                NightTracks.timed(site: site, day: day, limit: limit, forecast: forecast, targets: targets, from: from)
            }
            guard !Task.isCancelled, let built else { return }
            tracks = built.tracks
            trackSeconds = built.seconds
            rescore()
        }
    }

    /// Work off the main actor that a newer request can call off: a detached task does not hear that the task
    /// waiting for it was cancelled, so this passes it on. Nil when it was cancelled before it started.
    nonisolated static func offMain<T: Sendable>(priority: TaskPriority, _ work: @escaping @Sendable () -> T) async -> T? {
        let task = Task.detached(priority: priority) { () -> T? in
            Task.isCancelled ? nil : work()
        }
        return await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
    }

    /// Scores the current tracks for the active rig and flags. `debounce`: wait 300 ms for a newer request first.
    func rescore(debounce: Bool = false) {
        guard let tracks else { return }
        scoreTask?.cancel()
        isRanking = true
        scoreTask = Task {
            if debounce { try? await Task.sleep(for: .milliseconds(300)) }
            guard !Task.isCancelled else { return }
            // Read after the wait, so the newest settings are ranked.
            let rig = settings.activeRig, flags = settings.flags, window = settings.minimumWindowMinutes
            let penalty = settings.estimatePenalty, options = estimateOptions
            let scored = await Self.offMain(priority: .userInitiated) {
                tracks.timedRanking(rig: rig, flags: flags, minimumWindowMinutes: window, estimatePenalty: penalty,
                                    options: options)
            }
            guard !Task.isCancelled, let scored else { return }
            rows = scored.rows
            scoreSeconds = scored.seconds
            isRanking = false
            refreshSeasonTags()
            await publishTonight()
        }
    }

    /// Tonight's verdict for every rig, the widget feed, the daily notifications and the change alert.
    /// Runs after every re-score; when another night is on screen, tonight's top targets carry over.
    func publishTonight() async {
        // Audit B14: an older publish that finishes last must not overwrite a newer one's plan timings and feed.
        let generation = publishRuns.next()
        let settings = settings, forecast = forecastEntry?.forecast, fetched = forecastEntry?.fetchedAt, day = nightDay(0)
        let precipitation = precip?.forecast
        let options = estimateOptions
        let plan = userLog.activePlan
        let planTargets = plan?.entries.compactMap { catalogIndex[$0.targetID] } ?? []
        // Each night's filters come from that night's Moon and the Moon rules (`PlanNight`).
        let planTargetsByID = Dictionary(planTargets.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let planOptions = PlanNightOptions(settings: settings)
        let bias = await planBias(plan)
        let moonlight = settings.narrowbandMoonlight
        let tonightTracks = nightOffset == 0 ? tracks : nil
        let activeTop = nightOffset == 0 ? topTargets(3).map(WidgetFeed.FeedTarget.init) : nil
        // Candidates for the following nights' top targets: the best 300 of the list on screen.
        let activePool = Array(rows.lazy.filter { $0.hidden == nil }.prefix(300).map(\.target))
        let previous = feed, storedPick = tonightPick
        let now = Date.now
        let fromNow = fromNow
        // Before the catalog is read the plan's targets are unknown: that is no reason to change the pick.
        let knowsTargets = catalog != nil
        let result = await Task.detached(priority: .utility) { () -> (WidgetFeed, TonightPlan?, [(WidgetFeed, [EntryTiming]?)], MoonNight, MoonLineEffect, NightSkyRecord, TonightPick.Published?) in
            let c = NightContext(site: settings.site, day: day, limit: settings.darknessLimit, forecast: forecast,
                                 precipitation: precipitation)
            let fromStep = fromNow ? c.stepIndex(atOrAfter: now) : 0
            var candidates = activePool
            var seen = Set(candidates.map(\.id))
            let rigs = settings.rigs.map { rig in
                let v = Verdict.evaluate(context: c, forecast: forecast, rig: rig, thresholds: settings.thresholds,
                                         fetchedAt: fetched, precipitation: precipitation)
                let top: [WidgetFeed.FeedTarget]
                if rig.id == settings.activeRigID, let activeTop {
                    top = activeTop
                } else if let tonightTracks {
                    let list = tonightTracks.ranked(rig: rig, flags: settings.flags,
                                                    minimumWindowMinutes: settings.minimumWindowMinutes,
                                                    estimatePenalty: settings.estimatePenalty, options: options)
                    top = list.prefix(3).map(WidgetFeed.FeedTarget.init)
                    for r in list.prefix(300) where seen.insert(r.target.id).inserted { candidates.append(r.target) }
                } else {
                    top = previous?.rigs.first { $0.rigID == rig.id }?.top ?? []
                }
                return WidgetFeed.RigFeed(rigID: rig.id, rigName: rig.name, verdict: v, top: top)
            }
            var published: TonightPick.Published?
            func planned(_ plan: Plan, in c: NightContext, from: Int = 0) -> PlanNight {
                PlanNight(plan: plan, targets: planTargetsByID, context: c, options: planOptions, bias: bias, from: from)
            }
            var tonight: TonightPlan?
            if let plan {
                let night: PlanNight
                if fromStep > 0 || !knowsTargets {
                    // "From now" is an ask to lay out what is left; the pick kept for the night is not touched.
                    night = planned(plan, in: c, from: fromStep)
                } else {
                    let made = TonightPick.publish(plan: plan, targets: planTargetsByID, context: c, night: day, options: planOptions,
                                                   bias: bias, stored: storedPick, now: now)
                    published = made
                    night = made.night
                }
                tonight = TonightPlan(planID: plan.id, steps: c.steps, tracks: night.tracks, timings: night.timings,
                                      from: fromStep > 0 ? now : nil)
            }
            // The following nights the forecast reaches, so the widget moves on by itself when tonight is over.
            var cal = Calendar(identifier: .gregorian)
            cal.timeZone = settings.site.timeZone
            var following: [(WidgetFeed, [EntryTiming]?)] = []
            for k in 1...2 {
                guard let nextDay = cal.date(byAdding: .day, value: k, to: day) else { break }
                let nc = NightContext(site: settings.site, day: nextDay, limit: settings.darknessLimit, forecast: forecast,
                                      precipitation: precipitation)
                guard nc.hasForecast else { break }
                let nt = NightTracks(context: nc, targets: candidates)
                let nrigs = settings.rigs.map { rig in
                    let v = Verdict.evaluate(context: nc, forecast: forecast, rig: rig, thresholds: settings.thresholds,
                                             fetchedAt: fetched, precipitation: precipitation)
                    let top = nt.ranked(rig: rig, flags: settings.flags, minimumWindowMinutes: settings.minimumWindowMinutes,
                                        estimatePenalty: settings.estimatePenalty, options: options)
                        .prefix(3).map(WidgetFeed.FeedTarget.init)
                    return WidgetFeed.RigFeed(rigID: rig.id, rigName: rig.name, verdict: v, top: top)
                }
                let cloudFrom = max(now, (nc.times.sunset ?? nextDay).addingTimeInterval(-6 * 3600))
                let feed = WidgetFeed.make(context: nc, forecast: forecast, now: now, activeRigID: settings.activeRigID,
                                           rigs: nrigs, cloudFrom: cloudFrom)
                following.append((feed, plan.map { planned($0, in: nc).timings }))
            }
            // Tomorrow's timings for the plan page (audit F8): the first following night, or astronomy only.
            if let plan, tonight != nil {
                if let t = following.first?.1 {
                    tonight?.tomorrow = t
                } else if let nextDay = cal.date(byAdding: .day, value: 1, to: day) {
                    let nc = NightContext(site: settings.site, day: nextDay, limit: settings.darknessLimit, forecast: forecast,
                                          precipitation: precipitation)
                    tonight?.tomorrow = planned(plan, in: nc).timings
                }
            }
            // Feature audit FS5: the forecast, verdicts and plan blocks as they stand tonight, for the conditions kept
            // with whatever is logged for this night later.
            var blocks: [String: TimeWindow] = [:]
            if let plan, let tonight {
                for e in plan.entries {
                    if let t = tonight.timing(e.id), t.dropped == nil, let s = t.start, let end = t.end {
                        blocks[e.targetID] = TimeWindow(start: s, end: end)
                    }
                }
            }
            var levels: [String: VerdictLevel] = [:]
            for r in rigs { if let level = r.verdict.level { levels[r.rigID] = level } }
            let sky = NightSkyRecord(night: day, context: c, fetchedAt: fetched, verdicts: levels, blocks: blocks)
            return (WidgetFeed.make(context: c, forecast: forecast, now: now, activeRigID: settings.activeRigID, rigs: rigs),
                    tonight, following, MoonNight(context: c), c.moonLineEffect(scale: moonlight), sky, published)
        }.value
        guard publishRuns.isCurrent(generation) else { return }
        var made = result.0
        tonightPlan = result.1
        moonNight = result.3
        moonLines = result.4
        keepNightSky(result.5)
        // Kept before anything can fail or return early, so that a change is told once at most.
        if result.6 != nil || plan == nil {
            tonightPick = result.6?.pick
            Notifier.storePick(tonightPick)
        }
        if let plan, let tonight = result.1 {
            made.planName = plan.name
            made.plan = feedBlocks(plan, timings: tonight.timings)
        }
        made.nextNights = result.2.map { feed, timings in
            var f = feed
            if let plan, let timings {
                f.planName = plan.name
                f.plan = feedBlocks(plan, timings: timings)
            }
            return f
        }

        let oldSnapshot = Notifier.storedSnapshot(night: day, rigID: settings.activeRigID, timeZone: timeZone)
        feed = made
        if let store = SharedFeedStore.sharedKeychain() {
            do { try store.write(made, as: WidgetFeed.key) } catch { lastMessage = "Widgets not updated: \(error)" }
        }
        WidgetCenter.shared.reloadAllTimelines()

        await refreshLogReminder(plan: plan, timings: result.1?.timings,
                                 level: (plan.flatMap { made.rig($0.rigID) } ?? made.rig(settings.activeRigID))?.verdict.level,
                                 night: day)
        guard let v = made.rig(settings.activeRigID)?.verdict, v.level != nil else { return }
        let snapshot = VerdictSnapshot(level: v.level, after: oldSnapshot, forecast: fetched, service: precipitation?.fetchedAt,
                                       rain: v.rain?.level, rainKind: v.rain?.kind)
        Notifier.storeSnapshot(snapshot, night: day, rigID: settings.activeRigID, timeZone: timeZone)
        let dusk = made.darkStart ?? made.sunset ?? .distantPast
        // Jake, 2026-12-22: only when tonight's pick changes, or GO becomes NO-GO or the reverse, or rain becomes likely.
        let changes = ChangeAlert.changes(from: oldSnapshot, to: snapshot, replaced: result.6?.replaced, pick: result.6?.pick)
        if settings.notificationsOn, now < dusk, let title = ChangeAlert.title(changes, rigName: settings.activeRig.id) {
            let lines = ChangeAlert.lines(changes).joined(separator: " ")
            await Notifier.post(id: "change-\(Int(now.timeIntervalSince1970))", title: title,
                                body: lines + " " + formatter.notificationBody(v, top: made.rig(nil)?.top ?? [], at: now,
                                                                              plan: made.plan ?? []))
        }
        await scheduleDailyNotifications()
    }

    /// The plan's entries as widget blocks for one night's timings, in the order they are shot.
    private func feedBlocks(_ plan: Plan, timings: [EntryTiming]) -> [WidgetFeed.FeedBlock] {
        plan.shootingOrder(timings).map { e in
            let t = timings.first { $0.entryID == e.id }
            let p = progress(e, rigID: plan.rigID)
            // Audit F13: a mosaic block names tonight's one or two panels.
            let panels = t?.start != nil ? panelNumbersText(e, plan: plan, timing: t) : nil
            return WidgetFeed.FeedBlock(name: e.displayName + (panels.map { ", \($0)" } ?? ""), filter: (t?.filter ?? e.leadingFilter).rawValue, start: t?.start,
                                        end: t?.end, loggedHours: p.logged, goalHours: p.goal, dropped: t?.dropped?.label,
                                        filterHours: e.hoursByFilter.map {
                                            WidgetFeed.FilterHours(filter: $0.filter.rawValue, logged: $0.logged, goal: $0.goal)
                                        })
        }
    }

    /// The verdict notification at the chosen time for each of the next three nights the forecast reaches,
    /// worded from the current forecast, which each one names with its age at delivery. Each publish replaces them.
    private func scheduleDailyNotifications() async {
        await Notifier.cancelDaily()
        guard settings.notificationsOn, let forecast = forecastEntry?.forecast else { return }
        let settings = settings, fetched = forecastEntry?.fetchedAt, tz = timeZone, now = Date.now
        let precipitation = precip?.forecast
        let fires = Notifier.fireDates(hour: settings.notifyHour, minute: settings.notifyMinute, after: now, timeZone: tz)
        let tonight = nightDay(0), feed = feed
        let messages = await Task.detached(priority: .utility) { () -> [(Int, Date, String, String)] in
            let fmt = NightFormatter(timeZone: tz)
            var out: [(Int, Date, String, String)] = []
            for (i, fire) in fires.enumerated() {
                let c = NightContext(site: settings.site, day: fire, limit: settings.darknessLimit, forecast: forecast)
                guard c.hasForecast else { continue }
                let v = Verdict.evaluate(context: c, forecast: forecast, rig: settings.activeRig,
                                         thresholds: settings.thresholds, fetchedAt: fetched,
                                         precipitation: precipitation)
                let sameNight = Notifier.sameLocalDate(fire, tonight, timeZone: tz)
                let top = sameNight ? (feed?.rig(settings.activeRigID)?.top ?? []) : []
                let plan = sameNight ? (feed?.plan ?? [])
                    : feed?.nextNights?.first { f in f.sunset.map { Notifier.sameLocalDate(fire, $0, timeZone: tz) } ?? false }?.plan ?? []
                let title = (sameNight ? "Tonight" : Notifier.weekday(fire, timeZone: tz)) + " on \(settings.activeRig.id)"
                out.append((i, fire, title, fmt.notificationBody(v, top: top, at: fire, plan: plan, ahead: true)))
            }
            return out
        }.value
        for (i, fire, title, body) in messages {
            await Notifier.schedule(id: "\(Notifier.dailyPrefix)\(i)", title: title, body: body, at: fire)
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

    /// Status follows the work (feature audit FS3): hours logged on a target with no status, or a shortlisted one,
    /// make it In progress. Done and Skip stay as set.
    func followLoggedHours(_ id: String) {
        let next = TargetStatus.afterLogging(settings.flags[id])
        if next != settings.flags[id] { settings.flags[id] = next }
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
        writeDailyBackup()
        recomputeAstronomy()
        // Screenshot scenes (-skymapScene) skip the permission prompt, which would cover the map.
        let scenes = ["skymapScene", "seasonScene", "mosaicScene", "rigScene", "verdictScene", "framingScene", "fieldScene",
                      "dustScene", "logbookScene", "startTab", "runScene", "pageScene"]
        if settings.notificationsOn, scenes.allSatisfy({ UserDefaults.standard.string(forKey: $0) == nil }) {
            await Notifier.requestAuthorization()
        }
        scheduleBackgroundRefresh()
        refreshProjectWatch()
        skyMap.appBecameActive()
        targetPictures.cellularAllowed = { [skyMap] in skyMap.settings.cellularPacks }
        targetPictures.retryIfStopped()
        Notifier.pruneVerdicts(today: nightDay(0), timeZone: timeZone)
        let rain = await refreshPrecipitation(force: false)
        let fetched = await refresh(.foreground, quietWhenRefused: true)
        if !fetched { republishAfterQuietRefresh(rainChanged: rain) }
    }

    /// With no new Astrospheric forecast: rebuild if the night moved on, else re-score if the rain forecast changed.
    private func republishAfterQuietRefresh(rainChanged: Bool) {
        if catalog != nil, let built = tracksDay, built != nightDay(nightOffset) {
            rebuildTracks(debounce: false)
        } else if rainChanged {
            rescore()
        }
    }

    /// Fetches the National Weather Service precipitation forecast when the cached one is over an hour old
    /// (or `force`). True when a new forecast arrived. Quiet on failure: the rain line just stays as it was.
    @discardableResult
    func refreshPrecipitation(force: Bool) async -> Bool {
        let o = site
        var cache = precip
        if cache.map({ abs($0.latitude - o.latitude) > 1e-4 || abs($0.longitude - o.longitude) > 1e-4 }) ?? true {
            cache = PrecipCache(latitude: o.latitude, longitude: o.longitude)
        }
        guard var c = cache, !c.outsideCoverage || force else { return false }
        if !force, let f = c.forecast, Date.now.timeIntervalSince(f.fetchedAt) < Self.precipMaxAgeMinutes * 60 { return false }
        let client = NWSClient()
        do {
            let grid: URL
            if let g = c.gridURL { grid = g } else { grid = try await client.gridURL(for: o); c.gridURL = grid }
            c.forecast = try await client.forecast(grid: grid)
            c.outsideCoverage = false
        } catch {
            if case .outsideCoverage = error { c.outsideCoverage = true; c.forecast = nil }
            precip = c
            savePrecip()
            return false
        }
        precip = c
        savePrecip()
        return true
    }

    private func savePrecip() {
        guard let precip, let data = try? JSONEncoder().encode(precip) else { return }
        try? FileManager.default.createDirectory(at: Self.precipURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: Self.precipURL, options: .atomic)
    }

    /// While the app is open: moves on to the coming night when the dark window ends, checked once a minute
    /// (the Darkness setting or the site can change that moment). Ends when the caller's task is cancelled.
    func followTheNight() async {
        while !Task.isCancelled {
            try? await Task.sleep(for: .seconds(60))
            guard !Task.isCancelled, catalog != nil, let built = tracksDay, built != nightDay(nightOffset) else { continue }
            recomputeAstronomy()
            rebuildTracks(debounce: false)
        }
    }

    /// Background app refresh: fetch if the policy allows, then recompute and publish before returning,
    /// so the widgets and the next notification carry the new forecast.
    func backgroundRefresh() async {
        scheduleBackgroundRefresh()
        recomputeAstronomy()
        await catalogTask?.value
        await refreshPrecipitation(force: false)
        let fetched = await refresh(.background, quietWhenRefused: true)
        if !fetched {
            // Still republish: the feed's age and tonight's times move on.
            if let built = tracksDay, built != nightDay(nightOffset) { rebuildTracks(debounce: false) } else { rescore() }
        }
        await trackTask?.value
        await scoreTask?.value
    }

    /// Asks for the next background refresh about 90 minutes before the notification, else in 3 hours.
    func scheduleBackgroundRefresh() {
        let now = Date.now
        let next = Notifier.fireDates(hour: settings.notifyHour, minute: settings.notifyMinute, after: now,
                                      timeZone: timeZone).first?.addingTimeInterval(-90 * 60)
        let request = BGAppRefreshTaskRequest(identifier: Self.refreshTaskID)
        if let next, next.timeIntervalSince(now) > 15 * 60 {
            request.earliestBeginDate = min(next, now.addingTimeInterval(6 * 3600))
        } else {
            request.earliestBeginDate = now.addingTimeInterval(3 * 3600)
        }
        try? BGTaskScheduler.shared.submit(request)
    }

    /// The Shortcuts action: a refresh he set up himself, so it has the manual limits. Returns once the widgets, the next
    /// notifications and any alert stand, with tonight in words.
    func shortcutRefresh() async -> String {
        recomputeAstronomy()
        await catalogTask?.value
        await refreshPrecipitation(force: false)
        let decision = await service.decision(for: .manual, site: site)
        let fetched = await refresh(.manual, quietWhenRefused: true)
        let outcome = decision.isAllowed ? lastMessage : decision.explanation + "."
        if !fetched {
            if let built = tracksDay, built != nightDay(nightOffset) { rebuildTracks(debounce: false) } else { rescore() }
        }
        await trackTask?.value
        await scoreTask?.value
        guard let v = feed?.rig(settings.activeRigID)?.verdict, v.level != nil else { return outcome ?? "No forecast" }
        let tonight = "Tonight: " + formatter.notificationBody(v, top: feed?.rig(nil)?.top ?? [], at: .now, plan: feed?.plan ?? [])
        return fetched ? tonight : [outcome, tonight].compactMap { $0 }.joined(separator: " ")
    }

    func manualRefresh() async {
        let rain = await refreshPrecipitation(force: true)
        let fetched = await refresh(.manual, quietWhenRefused: false)
        if !fetched { republishAfterQuietRefresh(rainChanged: rain) }
    }

    /// True when a new forecast arrived (tracks are then rebuilding).
    @discardableResult
    private func refresh(_ trigger: RefreshTrigger, quietWhenRefused: Bool) async -> Bool {
        guard !isRefreshing else { return false }
        isRefreshing = true
        defer { isRefreshing = false }
        var fetched = false
        do {
            entry = try await service.refresh(trigger, site: site)
            lastMessage = "Forecast updated."
            fetched = true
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
        return fetched
    }

    // MARK: Formatting

    func time(_ date: Date?) -> String {
        guard let date else { return "—" }
        return DateLabels.string(date, format: "h:mm a", timeZone: timeZone)
    }

    /// "16 Dec" (or another DateFormatter pattern) in the site's time zone.
    func day(_ date: Date?, format: String = "d MMM") -> String {
        guard let date else { return "—" }
        return DateLabels.string(date, format: format, timeZone: timeZone)
    }

    var forecastAge: String {
        guard let current = forecastEntry else { return entry == nil ? "No forecast yet" : "No forecast for this site yet" }
        let minutes = Int(Date.now.timeIntervalSince(current.fetchedAt) / 60)
        return minutes < 60 ? "\(minutes) minutes old" : String(format: "%.1f hours old", Double(minutes) / 60)
    }
}
