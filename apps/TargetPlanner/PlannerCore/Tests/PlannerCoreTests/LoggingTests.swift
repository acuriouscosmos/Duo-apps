import Foundation
import Testing
@testable import PlannerCore

/// Audit package 5 (F9): any night's log can be edited, subs × seconds converts to hours, panel totals, and the
/// morning reminder after a usable night with nothing logged.
@Suite struct LoggingTests {
    let noon = Date(timeIntervalSince1970: 1_797_000_000)   // any fixed time stands in for a night's noon
    func night(_ k: Int) -> Date { noon.addingTimeInterval(Double(k) * 86_400) }

    func entry() -> PlanEntry {
        PlanEntry(targetID: "NGC6888", targetName: "NGC 6888", filter: .d1,
                  logs: [HourLog(night: night(0), hours: 2.5), HourLog(night: night(1), hours: 1, filter: .d2),
                         HourLog(night: night(2), hours: 3)])
    }

    @Test func subsTimesSecondsMakesHours() {
        #expect(HourLog.hours(subs: 18, seconds: 600) == 3)
        #expect(HourLog.hours(subs: 7, seconds: 300) == 7.0 * 300 / 3600)
        let log = HourLog(night: night(0), subs: 30, subSeconds: 180, filter: .d2)
        #expect(log.hours == 1.5 && log.subs == 30 && log.subSeconds == 180)
        #expect(HourLog.hours(subs: -3, seconds: 600) == 0)
    }

    /// The device check: correct a log from two nights ago.
    @Test func editAnEarlierNight() {
        var e = entry()
        let old = e.logs[0]                                   // night 0, two nights before night 2
        e.replaceLog(old, with: HourLog(night: night(0), subs: 12, subSeconds: 600))
        #expect(e.hours(on: night(0)) == 2)
        #expect(e.loggedHours == 6)
        #expect(e.logs.count == 3)
        // Moving it to another night with the same filter replaces what was there (the editor warns first).
        let edited = e.logs.first { HourLog.sameNoon($0.night, night(0)) }!
        let moved = HourLog(night: night(2), hours: 4)
        #expect(e.conflict(for: moved, replacing: edited) == e.logs.last)
        e.replaceLog(edited, with: moved)
        #expect(e.hours(on: night(0)) == 0 && e.hours(on: night(2)) == 4)
        #expect(e.loggedHours == 5)
        // Another filter on the same night is its own slot.
        #expect(e.conflict(for: HourLog(night: night(2), hours: 1, filter: .d2), replacing: nil) == nil)
        // Zero hours removes the log.
        e.replaceLog(e.logs.last, with: HourLog(night: night(2), hours: 0))
        #expect(e.hours(on: night(2)) == 0)
    }

    @Test func addANightNotLoggedBefore() {
        var e = entry()
        let new = HourLog(night: night(-5), hours: 1.25, filter: .d2)
        #expect(e.conflict(for: new, replacing: nil) == nil)
        e.replaceLog(nil, with: new)
        #expect(e.logs.first == new)                          // kept in night order
        #expect(e.loggedHours(filter: .d2) == 2.25)
    }

    @Test func entryFilterCountsAsTheSameSlot() {
        var e = entry()
        // A log written before per-filter goals (filter nil) is the entry's filter, D1.
        #expect(e.conflict(for: HourLog(night: night(0), hours: 1, filter: .d1), replacing: nil) == e.logs[0])
        e.removeLog(e.logs[0])
        #expect(e.loggedHours == 4)
    }

    @Test func logsGroupByNightNewestFirst() {
        var e = entry()
        e.mosaic = MosaicSpec(rows: 1, columns: 2, overlap: 0.15, angle: 90)
        e.logs = [HourLog(night: night(0), hours: 1, panel: 1), HourLog(night: night(0), hours: 2, panel: 0),
                  HourLog(night: night(3), hours: 1.5, panel: 0, filter: .d2)]
        let groups = e.logsByNight
        #expect(groups.count == 2)
        #expect(HourLog.sameNoon(groups[0].night, night(3)))
        #expect(groups[1].logs.map(\.panel) == [0, 1])
    }

    @Test func panelTotalsOverEveryNight() {
        var e = entry()
        e.mosaic = MosaicSpec(rows: 1, columns: 3, overlap: 0.15, angle: 90)
        e.logs = [HourLog(night: night(0), hours: 1, panel: 0), HourLog(night: night(1), hours: 2, panel: 0, filter: .d2),
                  HourLog(night: night(1), hours: 0.5, panel: 2)]
        let totals = e.panelTotals(panels: 3)
        #expect(totals.map(\.total) == [3, 0, 0.5])
        #expect(totals[0].byFilter.map(\.filter) == [.d1, .d2])
        #expect(totals[0].byFilter.map(\.hours) == [1, 2])
        #expect(totals[1].byFilter.isEmpty)
    }

    // MARK: Morning reminder

    func plan(_ entries: [PlanEntry]) -> Plan {
        Plan(name: "Cygnus week", rigID: "FRA400", entries: entries, firstNight: night(0))
    }

    @Test func reminderOnlyAfterAUsableNightWithABlock() throws {
        let e = PlanEntry(targetID: "NGC6888", targetName: "NGC 6888", filter: .d1)
        let p = plan([e])
        let block = EntryTiming(entryID: e.id, start: night(0).addingTimeInterval(30_000),
                                end: night(0).addingTimeInterval(40_000), dropped: nil)
        let dropped = EntryTiming(entryID: e.id, dropped: .notUp)
        #expect(LogReminder.record(plan: p, night: night(0), timings: [block], level: .go) != nil)
        #expect(LogReminder.record(plan: p, night: night(0), timings: [block], level: .marginal) != nil)
        #expect(LogReminder.record(plan: p, night: night(0), timings: [block], level: .noGo) == nil)
        #expect(LogReminder.record(plan: p, night: night(0), timings: [block], level: nil) == nil)
        #expect(LogReminder.record(plan: p, night: night(0), timings: [dropped], level: .go) == nil)
        var paused = p
        paused.status = .paused
        #expect(LogReminder.record(plan: paused, night: night(0), timings: [block], level: .go) == nil)

        let r = try #require(LogReminder.record(plan: p, night: night(0), timings: [block], level: .go))
        #expect(LogReminder.isDue(r, logNight: night(0), plans: [p]))
        #expect(!LogReminder.isDue(r, logNight: night(1), plans: [p]))   // another night
        #expect(!LogReminder.isDue(r, logNight: night(0), plans: []))    // plan deleted
        var logged = p
        logged.entries[0].setHours(1.5, on: night(0))
        #expect(!LogReminder.isDue(r, logNight: night(0), plans: [logged]))
        #expect(LogReminder.body(r).contains("GO") && LogReminder.body(r).contains("Cygnus week"))
    }

    @Test func reminderFiresNineTheNextMorning() throws {
        let tz = try #require(TimeZone(identifier: "America/New_York"))
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = tz
        let night = try #require(cal.date(from: DateComponents(year: 2027, month: 3, day: 13, hour: 12)))
        let fire = try #require(LogReminder.fireDate(night: night, timeZone: tz))
        let c = cal.dateComponents([.year, .month, .day, .hour, .minute], from: fire)
        #expect(c.year == 2027 && c.month == 3 && c.day == 14 && c.hour == 9 && c.minute == 0)   // across the DST change
    }
}
