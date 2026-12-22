import Foundation
import PlannerCore
import UserNotifications

/// Local notifications: the daily verdict at the chosen time and the change alert (spec, Notifications).
/// Nothing leaves the phone; these are scheduled on the device only.
nonisolated enum Notifier {
    static let dailyPrefix = "daily-verdict-"

    static func requestAuthorization() async {
        let center = UNUserNotificationCenter.current()
        let settings = await center.notificationSettings()
        guard settings.authorizationStatus == .notDetermined else { return }
        _ = try? await center.requestAuthorization(options: [.alert, .sound])
    }

    /// The next three times at `hour:minute` local, strictly after `now`.
    static func fireDates(hour: Int, minute: Int, after now: Date, timeZone: TimeZone, count: Int = 3) -> [Date] {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = timeZone
        var dates: [Date] = []
        var day = cal.startOfDay(for: now)
        while dates.count < count {
            if let d = cal.date(bySettingHour: hour, minute: minute, second: 0, of: day), d > now { dates.append(d) }
            guard let next = cal.date(byAdding: .day, value: 1, to: day) else { break }
            day = next
        }
        return dates
    }

    static func sameLocalDate(_ a: Date, _ b: Date, timeZone: TimeZone) -> Bool {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = timeZone
        return cal.isDate(a, inSameDayAs: b)
    }

    /// "Sunday"
    static func weekday(_ date: Date, timeZone: TimeZone) -> String {
        DateLabels.string(date, format: "EEEE", timeZone: timeZone, posix: true)
    }

    static func cancelDaily() async {
        let center = UNUserNotificationCenter.current()
        let pending = await center.pendingNotificationRequests()
        let ids = pending.map(\.identifier).filter { $0.hasPrefix(dailyPrefix) }
        center.removePendingNotificationRequests(withIdentifiers: ids)
    }

    static func cancel(ids: [String]) {
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: ids)
    }

    static func schedule(id: String, title: String, body: String, at date: Date) async {
        let interval = date.timeIntervalSinceNow
        guard interval > 1 else { return }
        await add(id: id, title: title, body: body,
                  trigger: UNTimeIntervalNotificationTrigger(timeInterval: interval, repeats: false))
    }

    /// Delivered at once (change alert).
    static func post(id: String, title: String, body: String) async {
        await add(id: id, title: title, body: body, trigger: nil)
    }

    private static func add(id: String, title: String, body: String, trigger: UNNotificationTrigger?) async {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        try? await UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: id, content: content, trigger: trigger))
    }

    // MARK: Last verdict per night, for the change alert

    private static func levelKey(night: Date, rigID: String, timeZone: TimeZone) -> String {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = timeZone
        let c = cal.dateComponents([.year, .month, .day], from: night)
        return "verdict.\(c.year ?? 0)-\(c.month ?? 0)-\(c.day ?? 0).\(rigID)"
    }

    static func storedLevel(night: Date, rigID: String, timeZone: TimeZone) -> VerdictLevel? {
        UserDefaults.standard.string(forKey: levelKey(night: night, rigID: rigID, timeZone: timeZone))
            .flatMap(VerdictLevel.init(rawValue:))
    }

    static func storeLevel(_ level: VerdictLevel, night: Date, rigID: String, timeZone: TimeZone) {
        UserDefaults.standard.set(level.rawValue, forKey: levelKey(night: night, rigID: rigID, timeZone: timeZone))
    }

    /// The last publish's verdict for a night. Falls back to the level alone that builds before package 8 stored.
    static func storedSnapshot(night: Date, rigID: String, timeZone: TimeZone) -> VerdictSnapshot? {
        let key = levelKey(night: night, rigID: rigID, timeZone: timeZone) + ".snapshot"
        if let data = UserDefaults.standard.data(forKey: key),
           let s = try? JSONDecoder().decode(VerdictSnapshot.self, from: data) { return s }
        return storedLevel(night: night, rigID: rigID, timeZone: timeZone).map { VerdictSnapshot(level: $0) }
    }

    /// Drops the entries for nights over a week old (code audit C17: two small entries per night and rig were
    /// kept for good). The change alert only ever reads tonight's.
    static func pruneVerdicts(today: Date, timeZone: TimeZone) {
        let stale = VerdictRecords.staleKeys(UserDefaults.standard.dictionaryRepresentation().keys, today: today,
                                             timeZone: timeZone)
        for key in stale { UserDefaults.standard.removeObject(forKey: key) }
    }

    // MARK: Tonight's pick

    private static let pickKey = "tonight.pick"

    /// The last published pick, whichever night it was for (`TonightPick.publish` looks at that).
    static func storedPick() -> TonightPick? {
        UserDefaults.standard.data(forKey: pickKey).flatMap { try? JSONDecoder().decode(TonightPick.self, from: $0) }
    }

    static func storePick(_ pick: TonightPick?) {
        UserDefaults.standard.set(pick.flatMap { try? JSONEncoder().encode($0) }, forKey: pickKey)
    }

    static func storeSnapshot(_ s: VerdictSnapshot, night: Date, rigID: String, timeZone: TimeZone) {
        if let level = s.level { storeLevel(level, night: night, rigID: rigID, timeZone: timeZone) }
        guard let data = try? JSONEncoder().encode(s) else { return }
        UserDefaults.standard.set(data, forKey: levelKey(night: night, rigID: rigID, timeZone: timeZone) + ".snapshot")
    }
}

/// Shows the change alert as a banner while the app is open (iOS hides notifications in the foreground otherwise).
final class NotificationPresenter: NSObject, UNUserNotificationCenterDelegate {
    static let shared = NotificationPresenter()

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .sound, .list]
    }
}
