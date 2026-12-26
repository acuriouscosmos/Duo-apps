import Foundation
import PlannerCore

/// Hour logs (audit F9, package 5): editing any night's log and the morning reminder.
extension AppModel {
    /// Saves a new or edited log on a target (any night, rig, filter and panel); replaces whatever was in that
    /// slot. The night's conditions are kept with it (feature audit FS5).
    func saveLog(_ new: HourLog, replacing old: HourLog?, target id: String) {
        var new = new
        if new.hours > 0, new.conditions == nil {
            new.conditions = conditions(targetID: id, night: new.night, rigID: new.rigID)
        }
        var log = userLog
        log.saveLog(new, replacing: old, target: id, name: recordName(id))
        userLog = log
        if new.hours > 0 { followLoggedHours(id) }
    }

    func deleteLog(_ log: HourLog, target id: String) {
        var all = userLog
        all.removeLog(log, target: id)
        userLog = all
    }

    /// The name kept with a target's record: the catalog's, else the one a plan entry holds.
    func recordName(_ id: String) -> String? {
        target(id)?.displayName ?? userLog.plans.lazy.flatMap(\.entries).first { $0.targetID == id }?.targetName
    }

    /// A record's name for display: the catalog's, the kept one, else the id.
    func recordDisplayName(_ id: String) -> String {
        if let t = target(id) { return t.displayName }
        if let name = userLog.records[id]?.targetName, !name.isEmpty { return name }
        return id
    }

    /// Local noon of a picked date: the key a night's logs are stored under.
    func nightNoon(of date: Date) -> Date { NightMath.noon(of: date, timeZone: timeZone) }

    // MARK: Conditions kept with a night (feature audit FS5)

    /// The conditions for a target on a night: the Moon and the target's altitude from astronomy, and the forecast,
    /// verdict and plan block if they were kept on that night. nil for a target no longer in the catalog.
    func conditions(targetID: String, night: Date, rigID: String?) -> NightConditions? {
        guard let t = target(targetID) else { return nil }
        let key = nightKey(night)
        let c: NightContext
        if let cached = conditionsContext, cached.key == key, cached.context.site == settings.site {
            c = cached.context
        } else {
            c = NightContext(site: settings.site, day: night, limit: settings.darknessLimit)
            conditionsContext = (key, c)
        }
        let sky = nightSky[key]
        return NightConditions.make(context: c, track: NightTracks.planTracks(for: [t], in: c)[0],
                                    block: sky?.blocks[targetID], sky: sky, rigID: rigID)
    }

    /// Called by every publish with tonight's forecast, verdicts and plan blocks. Three weeks of nights are kept.
    func keepNightSky(_ record: NightSkyRecord) {
        let key = nightKey(record.night)
        let merged = record.merged(over: nightSky[key])
        guard merged != nightSky[key] else { return }
        nightSky[key] = merged
        let cutoff = Date.now.addingTimeInterval(-21 * 86_400)
        nightSky = nightSky.filter { $0.value.night > cutoff }
        try? SafeStore.encoder().encode(nightSky).write(to: Self.nightSkyURL, options: .atomic)
    }

    /// Logs with no conditions (moved from before the record, or logged before the catalog loaded) get the Moon and
    /// altitude from astronomy, and the forecast if that night's was kept. Worked out off the main thread.
    func fillMissingConditions() {
        let site = settings.site, limit = settings.darknessLimit
        var work: [(id: String, target: Target, log: HourLog, sky: NightSkyRecord?)] = []
        for (id, r) in userLog.records {
            guard let t = target(id) else { continue }
            for l in r.logs where l.conditions == nil { work.append((id, t, l, nightSky[nightKey(l.night)])) }
        }
        guard !work.isEmpty else { return }
        let items = work
        Task {
            let done = await Task.detached(priority: .utility) { () -> [(String, HourLog, NightConditions)] in
                var contexts: [Date: NightContext] = [:]
                return items.map { item in
                    let c = contexts[item.log.night] ?? NightContext(site: site, day: item.log.night, limit: limit)
                    contexts[item.log.night] = c
                    let k = NightConditions.make(context: c, track: NightTracks.planTracks(for: [item.target], in: c)[0],
                                                 block: item.sky?.blocks[item.id], sky: item.sky, rigID: item.log.rigID)
                    return (item.id, item.log, k)
                }
            }.value
            var log = userLog
            for (id, old, k) in done {
                log.updateRecord(id) { r in
                    if let i = r.logs.firstIndex(of: old) { r.logs[i].conditions = k }
                }
            }
            userLog = log
        }
    }

    // MARK: The move to the record (feature audit FS1)

    /// This launch read the file from before the record: keep a copy of it in Backups (Files), then write the
    /// record file. The older file itself is never changed.
    func finishRecordUpgrade(problem: LoadProblem?) {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = timeZone
        f.dateFormat = "yyyy-MM-dd"
        let copy = Self.backupsURL.appending(path: "Target Planner before the logbook \(f.string(from: .now)).json")
        try? FileManager.default.createDirectory(at: Self.backupsURL, withIntermediateDirectories: true)
        if !FileManager.default.fileExists(atPath: copy.path(percentEncoded: false)) {
            try? FileManager.default.copyItem(at: Self.legacyUserLogURL, to: copy)
        }
        // An older file that couldn't be read at all is tried again at the next launch; nothing is written for it.
        guard problem?.kind != .unreadable else { return }
        persist(Self.userLogURL.lastPathComponent) { try userLog.save(to: Self.userLogURL) }
        let logs = userLog.records.values.reduce(0) { $0 + $1.logs.count }
        let hours = userLog.records.values.reduce(0) { $0 + $1.totalHours }
        if problem == nil, hours > 0 {
            recordUpgradeNote = String(format: "%.2f hours over %d logged nights were moved into the logbook. ", hours, logs)
                + "A copy from before is in Files, On My iPhone, Target Planner, Backups."
        }
    }

    // MARK: Morning reminder

    private static let recordsKey = "logReminder.records"
    private static let notificationPrefix = "log-reminder-"

    /// Records for recent nights, by night (ISO date in the site's time zone), at most a week back.
    private var reminderRecords: [String: LogReminder.Record] {
        get {
            (UserDefaults.standard.data(forKey: Self.recordsKey))
                .flatMap { try? JSONDecoder().decode([String: LogReminder.Record].self, from: $0) } ?? [:]
        }
        set {
            let cutoff = Date.now.addingTimeInterval(-7 * 86_400)
            let kept = newValue.filter { $0.value.night > cutoff }
            UserDefaults.standard.set(try? JSONEncoder().encode(kept), forKey: Self.recordsKey)
        }
    }

    func nightKey(_ night: Date) -> String { CSV.day(night, timeZone) }

    /// The night that ended most recently (tonight moves on when the dark window ends, so this is the night before it).
    var lastNight: Date { NightMath.noon(nightDay(0), addingNights: -1, timeZone: timeZone) }

    /// The reminder to show on the Plan tab: the night that ended most recently had a usable forecast and a plan
    /// block, nothing is logged for it, and it wasn't dismissed. Shown from the end of the dark window until the next one ends.
    var dueLogReminder: LogReminder.Record? {
        _ = logReminderRevision
        guard settings.logReminderOn else { return nil }
        let night = lastNight
        if let d = logReminderDismissed, HourLog.sameNoon(d, night) { return nil }
        let record = reminderRecords[nightKey(night)]
        return LogReminder.isDue(record, logNight: night, plans: userLog.plans) ? record : nil
    }

    /// "Nothing captured": hides the banner for that night and drops its notification if it hasn't gone off yet.
    func dismissLogReminder() {
        logReminderDismissed = lastNight
        Notifier.cancel(ids: [Self.notificationPrefix + nightKey(lastNight)])
    }

    /// Called by every publish: remembers whether tonight qualifies, schedules (or cancels) tomorrow morning's
    /// notification, and cancels any pending reminder whose night now has hours logged.
    func refreshLogReminder(plan: Plan?, timings: [EntryTiming]?, level: VerdictLevel?, night: Date) async {
        var records = reminderRecords
        let key = nightKey(night)
        let record = plan.flatMap { LogReminder.record(plan: $0, night: night, timings: timings ?? [], level: level) }
        if records[key] != record {
            records[key] = record
            reminderRecords = records
            logReminderRevision += 1
        }
        let id = Self.notificationPrefix + key
        if settings.logReminderOn, settings.notificationsOn, let record,
           LogReminder.isDue(record, logNight: night, plans: userLog.plans),
           let fire = LogReminder.fireDate(night: night, timeZone: timeZone) {
            await Notifier.schedule(id: id, title: LogReminder.title(record), body: LogReminder.body(record), at: fire)
        } else {
            Notifier.cancel(ids: [id])
        }
        // Hours logged for an earlier night (or the reminder turned off): drop its pending notification.
        let stale = records.filter { k, r in
            k != key && (!settings.logReminderOn || !LogReminder.isDue(r, logNight: r.night, plans: userLog.plans))
        }.map { Self.notificationPrefix + $0.key }
        if !stale.isEmpty { Notifier.cancel(ids: stale) }
    }
}
