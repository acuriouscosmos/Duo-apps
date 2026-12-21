import Foundation

/// Dates as text in a fixed pattern, with the formatters kept (code audit C15). Making a DateFormatter is one of
/// the slower things Foundation does, and lists made one per label. A formatter is kept per pattern, time zone
/// and locale, so a change of the site's time zone gets its own.
public enum DateLabels {
    private struct Key: Hashable {
        let format: String
        let zone: String
        let posix: Bool
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var formatters: [Key: DateFormatter] = [:]
    nonisolated(unsafe) private static var watchingLocale = false

    /// `date` written with a DateFormatter pattern ("h:mm a", "EEE d MMM") in `timeZone`. `posix`: the fixed
    /// en_US_POSIX locale (file names, notifications, widgets); otherwise the phone's locale and its 12 or 24 hour
    /// setting, as a fresh DateFormatter would use.
    public static func string(_ date: Date, format: String, timeZone: TimeZone, posix: Bool = false) -> String {
        let key = Key(format: format, zone: timeZone.identifier, posix: posix)
        lock.lock()
        defer { lock.unlock() }
        watchLocale()
        if let f = formatters[key] { return f.string(from: date) }
        let f = DateFormatter()
        if posix { f.locale = Locale(identifier: "en_US_POSIX") }
        f.timeZone = timeZone
        f.dateFormat = format
        formatters[key] = f
        return f.string(from: date)
    }

    /// Formatters kept, for tests.
    static var count: Int { lock.withLock { formatters.count } }

    /// The phone's region or 12/24 hour setting changed: formatters made before would keep the old one.
    private static func watchLocale() {
        guard !watchingLocale else { return }
        watchingLocale = true
        #if canImport(Darwin)
        NotificationCenter.default.addObserver(forName: NSLocale.currentLocaleDidChangeNotification, object: nil,
                                               queue: nil) { _ in
            lock.withLock { formatters = formatters.filter { $0.key.posix } }
        }
        #endif
    }
}
