import Foundation
import PlannerCore

/// Hour logs (audit F9, package 5): editing any night's log and the morning reminder.
extension AppModel {
    /// Saves a new or edited log (any night, panel and filter); replaces whatever was in that slot.
    func saveLog(_ new: HourLog, replacing old: HourLog?, plan: UUID, entry: UUID) {
        updatePlan(plan) { p in
            guard let i = p.entries.firstIndex(where: { $0.id == entry }) else { return }
            p.entries[i].replaceLog(old, with: new)
        }
    }

    func deleteLog(_ log: HourLog, plan: UUID, entry: UUID) {
        updatePlan(plan) { p in
            guard let i = p.entries.firstIndex(where: { $0.id == entry }) else { return }
            p.entries[i].removeLog(log)
        }
    }

    /// Local noon of a picked date: the key a night's logs are stored under.
    func nightNoon(of date: Date) -> Date {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = timeZone
        return cal.date(bySettingHour: 12, minute: 0, second: 0, of: cal.startOfDay(for: date)) ?? date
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

    private func nightKey(_ night: Date) -> String { day(night, format: "yyyy-MM-dd") }

    /// The night that ended most recently (tonight moves on at sunrise, so this is the night before it).
    var lastNight: Date { nightNoon(of: nightDay(0).addingTimeInterval(-86_400)) }

    /// The reminder to show on the Plan tab: the night that ended most recently had a usable forecast and a plan
    /// block, nothing is logged for it, and it wasn't dismissed. Shown from sunrise until the next sunrise.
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
