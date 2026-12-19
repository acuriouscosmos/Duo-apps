import Foundation

/// The morning reminder to log a night's hours (audit F9, package 5): when the active plan had a block on a usable
/// night (verdict GO or MARGINAL) and nothing was logged for that night by the next morning.
public enum LogReminder {
    /// Local time the reminder goes off, the morning after the night.
    public static let hour = 9

    /// What tonight's publish remembers so the morning can decide (the verdict is gone once the night moves on).
    public struct Record: Codable, Sendable, Equatable {
        /// Local noon of the date whose evening started the night.
        public var night: Date
        public var planID: UUID
        public var planName: String
        public var level: VerdictLevel

        public init(night: Date, planID: UUID, planName: String, level: VerdictLevel) {
            self.night = night
            self.planID = planID
            self.planName = planName
            self.level = level
        }
    }

    /// A record for tonight when the plan has at least one block (not dropped, not already done earlier) and the
    /// verdict is GO or MARGINAL; nil otherwise.
    public static func record(plan: Plan, night: Date, timings: [EntryTiming], level: VerdictLevel?) -> Record? {
        guard plan.status == .active, let level, level != .noGo,
              timings.contains(where: { $0.dropped == nil && $0.start != nil }) else { return nil }
        return Record(night: night, planID: plan.id, planName: plan.name, level: level)
    }

    /// Whether to remind now: the record's night is the night logging goes to, its plan still exists and nothing
    /// was logged in that plan for that night.
    public static func isDue(_ record: Record?, logNight: Date, plans: [Plan]) -> Bool {
        guard let record, HourLog.sameNoon(record.night, logNight),
              let plan = plans.first(where: { $0.id == record.planID }) else { return false }
        return !plan.entries.contains { $0.hours(on: record.night) > 0 }
    }

    /// 9 AM local the morning after the night that starts on `night`'s date.
    public static func fireDate(night: Date, timeZone: TimeZone) -> Date? {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = timeZone
        guard let next = cal.date(byAdding: .day, value: 1, to: cal.startOfDay(for: night)) else { return nil }
        return cal.date(bySettingHour: hour, minute: 0, second: 0, of: next)
    }

    public static func title(_ r: Record) -> String { "Log last night's hours" }

    public static func body(_ r: Record) -> String {
        "Last night's forecast was \(r.level.rawValue) and \(r.planName.isEmpty ? "your plan" : r.planName) had "
            + "targets scheduled. Nothing is logged for it yet."
    }
}

extension HourLog {
    /// Two night noons within an hour of each other (daylight saving moves noon in UTC by an hour).
    public static func sameNoon(_ a: Date, _ b: Date) -> Bool { abs(a.timeIntervalSince(b)) < 3600 }
}
