import Foundation

/// Which night a moment belongs to (code audit C6, C18): plain functions of the time and the site's time zone, so
/// they are tested across both clock changes. A night is named by local noon of the date its evening starts on.
public enum NightMath {
    static func calendar(_ timeZone: TimeZone) -> Calendar {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = timeZone
        return cal
    }

    /// Local noon of the calendar date `date` falls on: the key a night's logs are stored under.
    public static func noon(of date: Date, timeZone: TimeZone) -> Date {
        let cal = calendar(timeZone)
        return cal.date(bySettingHour: 12, minute: 0, second: 0, of: cal.startOfDay(for: date)) ?? date
    }

    /// Noon of the night `nights` calendar days after the night of `noon` (negative: before). Calendar days, not
    /// 24-hour steps: the night after a clock change is 23 or 25 hours on.
    public static func noon(_ noon: Date, addingNights nights: Int, timeZone: TimeZone) -> Date {
        let cal = calendar(timeZone)
        let day = cal.date(byAdding: .day, value: nights, to: cal.startOfDay(for: noon)) ?? noon
        return cal.date(bySettingHour: 12, minute: 0, second: 0, of: day) ?? day
    }

    /// The night that hours logged at `now` belong to. Before local noon it is still the night that started
    /// yesterday evening, so a morning log goes to last night.
    public static func logNight(now: Date, timeZone: TimeZone) -> Date {
        let cal = calendar(timeZone)
        let today = noon(of: now, timeZone: timeZone)
        return cal.component(.hour, from: now) < 12 ? noon(today, addingNights: -1, timeZone: timeZone) : today
    }

    /// Noon of "tonight" at `now`: today's date, except between midnight and the end of last night's dark window, when
    /// it is still last night's (Jake, 2026-12-25: up before sunrise, and wants the coming night then).
    /// `endOfNight` gives the end of the night starting on a noon's evening (`NightTimes.end(limit:)`).
    public static func tonight(now: Date, timeZone: TimeZone, endOfNight: (Date) -> Date) -> Date {
        let today = noon(of: now, timeZone: timeZone)
        guard now < today else { return today }
        let yesterday = noon(today, addingNights: -1, timeZone: timeZone)
        return now < endOfNight(yesterday) ? yesterday : today
    }

    /// "Last night" while hours logged now still go to the night before tonight (the end of the dark window to
    /// noon), else "Tonight".
    public static func logNightLabel(now: Date, timeZone: TimeZone, tonight: Date) -> String {
        logNight(now: now, timeZone: timeZone) < tonight ? "Last night" : "Tonight"
    }

    /// "Plan from December 21": a new plan's name when none is typed, from its first night.
    public static func planName(firstNight: Date, timeZone: TimeZone) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = timeZone
        f.dateFormat = "MMMM d"
        return "Plan from \(f.string(from: firstNight))"
    }

    /// The calendar year a night belongs to (the year of its evening), for the logbook's yearly totals.
    public static func year(of night: Date, timeZone: TimeZone) -> Int {
        calendar(timeZone).component(.year, from: night)
    }
}
