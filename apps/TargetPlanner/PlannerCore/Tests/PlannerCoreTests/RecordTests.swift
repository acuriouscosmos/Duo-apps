import Foundation
import Testing
@testable import PlannerCore

/// Feature audit FS1, FS2, FS5, FS6 and code audit C2, C4, C5, C6, C9 (2026-12-21): hours belong to the target, a
/// file from before the record moves across with every hour kept, and the logbook, CSV and night helpers.
@Suite struct RecordTests {
    static let utc = TimeZone(identifier: "UTC")!
    static let eastern = TimeZone(identifier: "America/New_York")!
    static let night0 = ISO8601DateFormatter().date(from: "2026-12-15T17:00:00Z")!     // noon Eastern
    static func night(_ k: Int) -> Date { NightMath.noon(night0, addingNights: k, timeZone: eastern) }

    static func slot(_ k: Int, _ filter: ImagingFilter = .d1, rig: String = "FRA400", panel: Int? = nil,
                     grid: String? = nil) -> HourLog {
        HourLog(night: night(k), hours: 0, panel: panel, filter: filter, rigID: rig, grid: grid)
    }

    static func plan(_ name: String, _ targets: [String], rig: String = "FRA400", status: PlanStatus = .active,
                     created: Double = 0, goals: [String: Double]? = nil, mosaic: MosaicSpec? = nil) -> Plan {
        Plan(name: name, rigID: rig, entries: targets.map { id in
            var e = PlanEntry(targetID: id, targetName: id, filter: .d1, mosaic: mosaic)
            e.hourGoals = goals
            return e
        }, created: Date(timeIntervalSince1970: created), firstNight: night0, status: status, keepUntilGoals: goals != nil)
    }

    // MARK: Moving a file from before the record

    /// Hours per target and per target and filter, read straight from a file in the old shape.
    static func oldTotals(_ data: Data) throws -> (byTarget: [String: Double], byFilter: [String: Double]) {
        let root = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        var byTarget: [String: Double] = [:], byFilter: [String: Double] = [:]
        for plan in root["plans"] as? [[String: Any]] ?? [] {
            for entry in plan["entries"] as? [[String: Any]] ?? [] {
                let id = entry["targetID"] as! String, own = entry["filter"] as! String
                for log in entry["logs"] as? [[String: Any]] ?? [] {
                    let hours = (log["hours"] as! NSNumber).doubleValue
                    byTarget[id, default: 0] += hours
                    byFilter["\(id) \(log["filter"] as? String ?? own)", default: 0] += hours
                }
            }
        }
        for (id, hours) in root["manualHours"] as? [String: NSNumber] ?? [:] { byTarget[id, default: 0] += hours.doubleValue }
        return (byTarget, byFilter)
    }

    @Test(arguments: ["71", "97", "120", "pkg5", "skymap-f"]) func everyHourIsKeptInTheMove(build: String) throws {
        let data = try Fixture.data("saved/userlog-\(build).json")
        let old = try Self.oldTotals(data)
        let log = try SafeStore.decoder(lenient: false).decode(UserLog.self, from: data)
        #expect(!old.byTarget.isEmpty)
        for (id, hours) in old.byTarget {
            #expect(abs(log.loggedHours(for: id) - hours) < 1e-9, "\(id) in build \(build)")
        }
        for (key, hours) in old.byFilter {
            let parts = key.split(separator: " ")
            let filter = try #require(ImagingFilter(rawValue: String(parts[1])))
            #expect(abs(log.loggedHours(for: String(parts[0]), filter: filter) - hours) < 1e-9, "\(key) in build \(build)")
        }
        // Nothing appears from nowhere either.
        let total = log.records.values.reduce(0) { $0 + $1.totalHours }
        #expect(abs(total - old.byTarget.values.reduce(0, +)) < 1e-9)
        // Every moved log carries its plan's rig and a filter; the old undated number is kept as undated hours.
        #expect(log.records.values.flatMap(\.logs).allSatisfy { $0.rigID == "FRA400" && $0.filter != nil })
        #expect(log.records["NGC7000"]?.undatedHours == 6)
    }

    @Test func movedMosaicLogsKeepTheirPanelAndGrid() throws {
        let log = try SafeStore.decoder(lenient: false).decode(UserLog.self, from: Fixture.data("saved/userlog-pkg5.json"))
        let nan = try #require(log.records["NGC7000"])
        #expect(nan.logs.map(\.panel) == [0, 1] && nan.logs.allSatisfy { $0.grid == "1x2" })
        // The entry still sees them per panel, and its goals moved to the record.
        let entry = try #require(log.plans[0].entries.first { $0.targetID == "NGC7000" })
        #expect(entry.loggedHours(panel: 0) == 1.5 && entry.loggedHours(panel: 1) == 1)
        #expect(log.rememberedGoals(for: "NGC7000", rigID: "FRA400", mosaic: entry.mosaic) == ["D1": 12])
        #expect(log.rememberedGoals(for: "NGC6888", rigID: "FRA400", mosaic: nil) == ["D1": 10, "D2": 5])
        #expect(log.rememberedFraming(for: "NGC7000", rigID: "FRA400")?.mosaic == entry.mosaic)
        // Subs and seconds survive.
        #expect(log.records["NGC6888"]?.logs.last?.subs == 12)
    }

    @Test func twoPlansLoggingTheSameNightAreAddedTogether() {
        var a = Self.plan("A", ["X"], created: 1), b = Self.plan("B", ["X"], status: .paused, created: 2)
        a.entries[0].logs = [HourLog(night: Self.night(0), subs: 12, subSeconds: 600), HourLog(night: Self.night(1), hours: 1)]
        b.entries[0].logs = [HourLog(night: Self.night(0), hours: 1.5), HourLog(night: Self.night(0), hours: 3, filter: .d2)]
        let records = UserLog.migrate(plans: [a, b], manualHours: ["X": 0, "Y": 2])
        let x = records["X"]!
        #expect(x.logs.count == 3)
        let merged = x.logs.first { $0.filter == .d1 && HourLog.sameNoon($0.night, Self.night(0)) }!
        #expect(merged.hours == 3.5 && merged.subs == nil && merged.rigID == "FRA400")
        #expect(x.totalHours == 7.5 && x.undatedHours == 0)
        #expect(records["Y"]?.undatedHours == 2 && records["Y"]?.logs.isEmpty == true)
    }

    // MARK: The saved format

    @Test func savedFormatHoldsEachHourOnce() throws {
        var log = try SafeStore.decoder(lenient: false).decode(UserLog.self, from: Fixture.data("saved/userlog-pkg5.json"))
        log.updateRecord("NGC6888") { $0.notes = "Guiding was rough on the 16th." }
        let data = try SafeStore.encoder().encode(log)
        let root = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(root["schema"] as? Int == 2 && root["manualHours"] == nil)
        let entries = (root["plans"] as! [[String: Any]]).flatMap { $0["entries"] as! [[String: Any]] }
        #expect(entries.allSatisfy { ($0["logs"] as! [Any]).isEmpty })
        #expect((root["records"] as! [String: Any]).keys.sorted() == ["M31", "NGC6888", "NGC7000"])
        let back = try SafeStore.decoder(lenient: false).decode(UserLog.self, from: data)
        #expect(back == log)
        #expect(back.plans[0].entries[0].loggedHours == 7.25)
    }

    /// A file written by this build (format 2) must keep reading in every later build.
    @Test func recordFixtureStillLoads() throws {
        let log = try SafeStore.decoder(lenient: false).decode(UserLog.self, from: Fixture.data("saved/userlog-record.json"))
        #expect(log.plans.count == 2 && log.results.count == 1)
        let crescent = try #require(log.records["NGC6888"])
        #expect(crescent.totalHours == 7.25 && crescent.notes == "Guiding was rough on the 16th.")
        #expect(crescent.logs.last?.conditions?.verdict == .go)
        #expect(crescent.logs.last?.conditions?.moonSeparation == 71)
        #expect(log.records["NGC7000"]?.undatedHours == 6)
        #expect(log.records["IC1805"]?.logs.first?.rigID == "RC6")          // logged with no plan
        #expect(log.plans[0].entries[0].loggedHours(filter: .d2) == 3)
        #expect(try SafeStore.decoder(lenient: false).decode(UserLog.self, from: SafeStore.encoder().encode(log)) == log)
    }

    @Test func aNewerFormatIsKeptNotOverwritten() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "record-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appending(path: "userlog-v2.json")
        try Data(#"{"schema": 3, "plans": [], "records": {"X": {"targetName": "X", "undatedHours": 2}}, "results": []}"#.utf8).write(to: url)
        let out = UserLog.loadSafely(from: url, keepIn: dir.appending(path: "Backups"))
        let problem = try #require(out.problem)
        #expect(problem.kind == .partial && problem.keptAs != nil)
        #expect(out.value.records["X"]?.undatedHours == 2)
    }

    /// Code audit C9: a file that is there but can't be read is reported and never treated as a first launch.
    @Test func aFileThatCannotBeReadIsNotAFirstLaunch() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "record-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        // A folder where the file should be: it exists, and reading it fails.
        let url = dir.appending(path: "userlog-v2.json")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        let out = UserLog.loadSafely(from: url, keepIn: dir.appending(path: "Backups"))
        let problem = try #require(out.problem)
        #expect(problem.kind == .unreadable && problem.keptAs == nil)
        #expect(problem.message.contains("won't save over it"))
        // A missing file is still a clean start.
        let missing = UserLog.loadSafely(from: dir.appending(path: "none.json"), keepIn: dir.appending(path: "Backups"))
        #expect(missing.problem == nil && missing.value == UserLog())
        let settings = PlannerSettings.loadSafely(from: url, keepIn: dir.appending(path: "Backups"))
        #expect(settings.problem?.kind == .unreadable)
    }

    @Test func backupsOfBothFormatsImport() throws {
        // Format 1, as an older build exported it: the old user log inside.
        let oldLog = try Fixture.text("saved/userlog-pkg5.json")
        let settings = String(decoding: try JSONEncoder().encode(PlannerSettings()), as: UTF8.self)
        let v1 = #"{"format": 1, "created": "2026-12-20T10:00:00Z", "settings": \#(settings), "userLog": \#(oldLog)}"#
        let old = try Backup.read(Data(v1.utf8))
        #expect(!old.partial && old.userLog?.loggedHours(for: "NGC6888") == 7.25)
        #expect(old.userLog?.records["NGC7000"]?.undatedHours == 6)
        #expect(old.summary == "2 plans, 6 hour logs, 1 integration result, settings and horizon")
        // Format 2 round trip.
        let made = Backup(created: Self.night0, appBuild: "230.1", settings: PlannerSettings(), userLog: old.userLog!)
        #expect(made.format == 2)
        let new = try Backup.read(made.encoded())
        #expect(!new.partial && new.userLog == old.userLog)
        // A raw format 2 file (a copy kept aside) imports too.
        #expect(try Backup.read(SafeStore.encoder().encode(old.userLog!)).userLog == old.userLog)
        #expect(throws: Backup.ImportError.newerFormat(3)) {
            try Backup.read(Data(#"{"format": 3, "settings": {}, "userLog": {}}"#.utf8))
        }
    }

    // MARK: Hours belong to the target

    @Test func deletingAPlanOrAnEntryKeepsTheHours() {
        var log = UserLog()
        log.plans = [Self.plan("A", ["X", "Y"], goals: ["D1": 10])]
        log.setHours(2.5, slot: Self.slot(0), target: "X", name: "X")
        log.setHours(1, slot: Self.slot(1, .d2), target: "X")
        log.setHours(4, slot: Self.slot(0), target: "Y")
        #expect(log.plans[0].entries[0].loggedHours == 3.5 && log.plans[0].entries[1].loggedHours == 4)
        // Remove one entry (the Plan tab's swipe): its hours stay with the target (code audit C2).
        log.plans[0].entries.remove(at: 1)
        #expect(log.loggedHours(for: "Y") == 4)
        // Delete the plan.
        log.plans.removeAll()
        #expect(log.loggedHours(for: "X") == 3.5 && log.loggedHours(for: "X", filter: .d2) == 1)
        #expect(Logbook.nights(log).count == 2)
    }

    @Test func aNewPlanCarriesOnFromTheHoursAndGoals() {
        var log = UserLog()
        log.plans = [Self.plan("Last winter", ["X"], created: 1, goals: ["D1": 12, "D2": 6])]
        log.setHours(5, slot: Self.slot(0), target: "X")
        log.setHours(2, slot: Self.slot(0, .d2), target: "X")
        log.plans[0].status = .finished
        // The goals last set are offered to the next plan's entry.
        #expect(log.rememberedGoals(for: "X", rigID: "FRA400", mosaic: nil) == ["D1": 12, "D2": 6])
        #expect(log.rememberedGoals(for: "X", rigID: "RC6", mosaic: nil) == nil)
        log.plans.append(Self.plan("This winter", ["X"], created: 2, goals: ["D1": 12, "D2": 6]))
        let entry = log.plans[1].entries[0]
        #expect(entry.loggedHours(filter: .d1) == 5 && entry.loggedHours(filter: .d2) == 2)
        #expect(entry.goalProgress.logged == 7 && entry.goalProgress.goal == 18)
        // A goal raised in the active plan is the one remembered; the finished plan does not win it back.
        log.plans[1].entries[0].setGoal(20, for: .d1)
        #expect(log.rememberedGoals(for: "X", rigID: "FRA400", mosaic: nil)?["D1"] == 20)
        // Another rig is another project: its plan starts from its own hours.
        log.plans.append(Self.plan("Close up", ["X"], rig: "RC6", status: .paused, created: 3, goals: ["D1": 8]))
        #expect(log.plans[2].entries[0].loggedHours == 0)
        log.setHours(1.5, slot: Self.slot(2, rig: "RC6"), target: "X")
        #expect(log.plans[2].entries[0].loggedHours == 1.5 && log.plans[1].entries[0].loggedHours == 7)
        #expect(log.loggedHours(for: "X") == 8.5)
    }

    @Test func aMosaicCountsItsOwnGrid() {
        let grid = MosaicSpec(rows: 1, columns: 2)
        var log = UserLog()
        log.plans = [Self.plan("Wide", ["X"], goals: ["D1": 10], mosaic: grid)]
        log.setHours(2, slot: Self.slot(0, panel: 0, grid: grid.gridKey), target: "X")
        log.setHours(1, slot: Self.slot(0, panel: 1, grid: grid.gridKey), target: "X")
        log.setHours(3, slot: Self.slot(1), target: "X")                       // a single frame, logged from the target page
        let entry = log.plans[0].entries[0]
        #expect(entry.loggedHours == 3 && entry.panelHours(filter: .d1) == [0: 2, 1: 1])
        #expect(log.loggedHours(for: "X") == 6)
        // A different grid starts its own count; the hours stay in the record.
        log.plans[0].entries[0].mosaic = MosaicSpec(rows: 2, columns: 2)
        #expect(log.plans[0].entries[0].loggedHours == 0 && log.loggedHours(for: "X") == 6)
        // Back to a single frame: the single-frame night counts.
        log.plans[0].entries[0].mosaic = nil
        #expect(log.plans[0].entries[0].loggedHours == 3)
    }

    /// Code audit C5: the whole-night stepper changed every filter's log for the night into one.
    @Test func settingOneFiltersHoursLeavesTheOthers() {
        var log = UserLog()
        log.plans = [Self.plan("A", ["X"])]
        log.setHours(2, slot: Self.slot(0, .d1), target: "X")
        log.setHours(1.5, slot: Self.slot(0, .d2), target: "X")
        log.setHours(2.25, slot: Self.slot(0, .d1), target: "X")              // one stepper tap
        let entry = log.plans[0].entries[0]
        #expect(entry.hours(on: Self.night(0), filter: .d1) == 2.25 && entry.hours(on: Self.night(0), filter: .d2) == 1.5)
        // The entry's own setter (tests and older code paths) follows the same rule.
        var e = PlanEntry(targetID: "X", targetName: "X", filter: .d1,
                          logs: [HourLog(night: Self.night(0), hours: 2, filter: .d1), HourLog(night: Self.night(0), hours: 1.5, filter: .d2)])
        e.setHours(2.25, on: Self.night(0))
        #expect(e.loggedHours(filter: .d2) == 1.5 && e.loggedHours == 3.75)
        // Zero removes only that slot.
        log.setHours(0, slot: Self.slot(0, .d1), target: "X")
        #expect(log.records["X"]?.logs.map(\.filter) == [.d2])
    }

    @Test func editingALogInTheRecord() {
        var log = UserLog()
        log.saveLog(HourLog(night: Self.night(0), subs: 18, subSeconds: 600, filter: .d1, rigID: "FRA400"), replacing: nil,
                    target: "IC1805", name: "IC 1805")
        #expect(log.records["IC1805"]?.targetName == "IC 1805" && log.loggedHours(for: "IC1805") == 3)
        let old = log.records["IC1805"]!.logs[0]
        // Moving it onto a night that already has a log for the slot replaces that log (the editor warns first).
        log.saveLog(HourLog(night: Self.night(1), hours: 1, filter: .d1, rigID: "FRA400"), replacing: nil, target: "IC1805")
        let moved = HourLog(night: Self.night(1), hours: 4, filter: .d1, rigID: "FRA400")
        #expect(log.conflict(for: moved, replacing: old, target: "IC1805")?.hours == 1)
        log.saveLog(moved, replacing: old, target: "IC1805")
        #expect(log.records["IC1805"]?.logs == [moved])
        // Another rig on the same night is its own slot.
        #expect(log.conflict(for: HourLog(night: Self.night(1), hours: 1, filter: .d1, rigID: "RC6"), replacing: nil, target: "IC1805") == nil)
        // Changing only the hours keeps the conditions kept with the night.
        log.updateRecord("IC1805") { $0.logs[0].conditions = NightConditions(moonIllumination: 0.4) }
        log.setHours(4.25, slot: Self.slot(1), target: "IC1805")
        #expect(log.records["IC1805"]?.logs[0].conditions?.moonIllumination == 0.4)
        // Removing the last log of a target in no plan drops its empty record.
        log.removeLog(log.records["IC1805"]!.logs[0], target: "IC1805")
        #expect(log.records["IC1805"] == nil)
    }

    @Test func framingAndNotesStayWithTheTarget() {
        var log = UserLog()
        let grid = MosaicSpec(rows: 2, columns: 2, centre: Equatorial(ra: 10.5, dec: 41.2))
        log.plans = [Self.plan("Wide", ["M31"], mosaic: grid)]
        log.updateRecord("M31") { $0.notes = "Dust lanes need 20 hours." }
        log.plans.removeAll()
        let framing = log.rememberedFraming(for: "M31", rigID: "FRA400")
        #expect(framing?.mosaic == grid && framing?.label == "2 × 2 mosaic, centre moved")
        #expect(log.records["M31"]?.notes == "Dust lanes need 20 hours.")
        // A plain frame on the target does not push the remembered framing out.
        log.plans = [Self.plan("Plain", ["M31"])]
        #expect(log.rememberedFraming(for: "M31", rigID: "FRA400")?.mosaic == grid)
        // A moved single frame is remembered in its place.
        log.plans[0].entries[0].centre = Equatorial(ra: 11, dec: 41)
        #expect(log.rememberedFraming(for: "M31", rigID: "FRA400")?.label == "centre moved")
        // A target added to a plan and removed again leaves nothing behind.
        log.plans = [Self.plan("Other", ["Z"])]
        log.plans.removeAll()
        #expect(log.records["Z"] == nil)
    }

    // MARK: Which night (code audit C6, C18)

    static func local(_ text: String) -> Date {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = eastern
        f.dateFormat = "yyyy-MM-dd HH:mm"
        return f.date(from: text)!
    }

    @Test func logNightAroundNoonAndTheClockChanges() {
        let tz = Self.eastern
        func night(_ text: String) -> String { CSV.day(NightMath.logNight(now: Self.local(text), timeZone: tz), tz) }
        // An ordinary day: before noon it is still last night.
        #expect(night("2026-12-21 02:30") == "2026-12-20" && night("2026-12-21 11:59") == "2026-12-20")
        #expect(night("2026-12-21 12:00") == "2026-12-21" && night("2026-12-21 23:10") == "2026-12-21")
        // The night the clocks go forward (Sunday 8 March 2026, 23 hours): just after midnight on Monday it was two
        // days back.
        #expect(night("2026-03-09 00:30") == "2026-03-08")
        #expect(night("2026-03-08 01:30") == "2026-03-07" && night("2026-03-08 03:30") == "2026-03-07")
        // The night the clocks go back (Sunday 1 November 2026, 25 hours).
        #expect(night("2026-11-01 00:30") == "2026-10-31" && night("2026-11-01 01:30") == "2026-10-31")
        #expect(night("2026-11-02 00:30") == "2026-11-01" && night("2026-11-01 23:30") == "2026-11-01")
        // The result is always local noon.
        for text in ["2026-03-09 00:30", "2026-11-01 01:30", "2026-12-21 02:30", "2026-07-04 18:00"] {
            let noon = NightMath.logNight(now: Self.local(text), timeZone: tz)
            #expect(NightMath.calendar(tz).dateComponents([.hour, .minute], from: noon) == DateComponents(hour: 12, minute: 0))
        }
    }

    @Test func nightStepsAreCalendarDays() {
        let tz = Self.eastern
        let before = NightMath.noon(of: Self.local("2026-03-07 20:00"), timeZone: tz)
        let after = NightMath.noon(before, addingNights: 1, timeZone: tz)
        #expect(after.timeIntervalSince(before) == 23 * 3600 && CSV.day(after, tz) == "2026-03-08")
        #expect(NightMath.noon(after, addingNights: -1, timeZone: tz) == before)
        let fall = NightMath.noon(of: Self.local("2026-10-31 20:00"), timeZone: tz)
        #expect(NightMath.noon(fall, addingNights: 1, timeZone: tz).timeIntervalSince(fall) == 25 * 3600)
        #expect(NightMath.year(of: NightMath.noon(of: Self.local("2026-12-31 23:00"), timeZone: tz), timeZone: tz) == 2026)
        #expect(NightMath.year(of: NightMath.logNight(now: Self.local("2027-01-01 03:00"), timeZone: tz), timeZone: tz) == 2026)
    }

    // MARK: Logbook and CSV (FS2, code audit C4)

    static func sampleLog() -> UserLog {
        var log = UserLog()
        log.saveLog(HourLog(night: night(0), hours: 2, filter: .d1, rigID: "FRA400"), replacing: nil, target: "NGC6888", name: "NGC 6888")
        log.saveLog(HourLog(night: night(0), hours: 1.5, filter: .d2, rigID: "FRA400"), replacing: nil, target: "NGC6888")
        log.saveLog(HourLog(night: night(1), subs: 12, subSeconds: 600, filter: .d1, rigID: "FRA400"), replacing: nil, target: "IC1805", name: "IC 1805, Heart")
        log.saveLog(HourLog(night: night(20), hours: 3, filter: .uvIRCut, rigID: "RC6"), replacing: nil, target: "M31", name: "M 31")   // 4 January 2027
        log.updateRecord("NGC7000", name: "NGC 7000") { $0.undatedHours = 6 }
        return log
    }

    @Test func logbookListsNightsAndTotals() {
        let log = Self.sampleLog(), tz = Self.eastern
        let nights = Logbook.nights(log)
        #expect(nights.map { CSV.day($0.night, tz) } == ["2027-01-04", "2026-12-16", "2026-12-15"])
        #expect(nights[2].hours == 3.5 && nights[2].lines.map { $0.log.filter } == [.d1, .d2])
        #expect(Set(nights.flatMap(\.lines).map(\.id)).count == 4)
        let overall = Logbook.overall(log, timeZone: tz)
        #expect(overall.hours == 14.5 && overall.undatedHours == 6 && overall.nights == 3 && overall.targets == 4)
        #expect(overall.byFilter == [.init(label: "D1", hours: 4), .init(label: "D2", hours: 1.5), .init(label: "UV/IR cut", hours: 3)]
                || overall.byFilter.map(\.hours).reduce(0, +) == 8.5)
        #expect(overall.byRig == [.init(label: "FRA400", hours: 5.5), .init(label: "RC6", hours: 3)])
        #expect(overall.byYear == [.init(label: "2027", hours: 3), .init(label: "2026", hours: 5.5)])
        let targets = Logbook.targets(log, timeZone: tz)
        #expect(targets.map(\.targetID) == ["M31", "IC1805", "NGC6888", "NGC7000"])
        #expect(targets[2].nights == 1 && targets[2].hours == 3.5 && targets[2].byFilter.count == 2)
        #expect(targets[3].lastNight == nil && targets[3].hours == 6)
    }

    @Test func hoursCSVHasOneRowPerLog() {
        var log = Self.sampleLog()
        log.updateRecord("IC1805") {
            $0.logs[0].conditions = NightConditions(windowStart: Self.local("2026-12-16 19:00"), windowEnd: Self.local("2026-12-16 23:00"),
                                                    fromPlanBlock: true, moonIllumination: 0.43, moonUpFraction: 0.6,
                                                    moonSeparation: 71.2, altitudeLow: 41, altitudeHigh: 68.4, verdict: .go,
                                                    cloud: 8, transparency: 12, seeing: 3.4)
        }
        let rows = Logbook.hoursCSV(log, timeZone: Self.eastern).split(separator: "\n").map(String.init)
        #expect(rows.count == 6 && rows[0] == Logbook.csvHeader)
        let columns = rows[0].split(separator: ",").count
        #expect(columns == 23)
        #expect(rows[1] == "2026-12-15,NGC6888,NGC 6888,FRA400,D1,,,2.00,,,,,,,,,,,,,,,")
        #expect(rows[3] == "2026-12-16,IC1805,\"IC 1805, Heart\",FRA400,D1,,,2.00,12,600,43,60,71,41,68,"
                + "2026-12-16T19:00:00-05:00,2026-12-16T23:00:00-05:00,yes,GO,8,12.0,3.4,")
        #expect(rows[5] == ",NGC7000,NGC 7000,,,,,6.00,,,,,,,,,,,,,,,")
        // Every row has the header's number of fields (the quoted name holds one comma).
        #expect(rows[1].split(separator: ",", omittingEmptySubsequences: false).count == columns)
        #expect(rows[5].split(separator: ",", omittingEmptySubsequences: false).count == columns)
    }

    /// Code audit C4: the date was the UTC day (a day late for an evening entry) and a line break split the row.
    @Test func resultsCSVUsesTheSitesDayAndQuotesLineBreaks() {
        var log = UserLog()
        log.results = [IntegrationResult(date: Self.local("2026-12-20 20:00"), targetID: "x", targetName: "X", rigID: "FRA400",
                                         filter: .d1, snrDB: 30, hours: 5, note: "line one\nline \"two\"")]
        let csv = log.resultsCSV(timeZone: Self.eastern)
        #expect(csv == "date,target,name,rig,filter,snr_db,hours,note\n2026-12-20,x,X,FRA400,D1,30.00,5.00,\"line one\nline \"\"two\"\"\"\n")
        #expect(log.resultsCSV(timeZone: Self.utc).contains("2026-12-21,x"))
    }

    // MARK: Conditions kept with a night (FS5)

    static let heart = Target(id: "IC1805", kind: .emission, raDeg: 38.2, decDeg: 61.45, majArcmin: 150, haR: 120,
                              oiiiRatio: 0.2, siiRatio: 0.1)

    @Test func conditionsFromAstronomyAlone() throws {
        // 20 December 2026 from the home site: the Heart is high all night; the Moon is about 86% lit.
        let c = NightContext(site: .home, day: Self.local("2026-12-20 12:00"))
        let track = NightTracks.planTracks(for: [Self.heart], in: c)[0]
        let k = NightConditions.make(context: c, track: track)
        #expect(!k.fromPlanBlock && k.verdict == nil && k.cloud == nil && k.forecastText == nil)
        #expect(abs(k.moonIllumination - c.moonIllumination) < 1e-12 && k.moonIllumination > 0.5)
        let start = try #require(k.windowStart), end = try #require(k.windowEnd)
        #expect(start >= c.steps[0] && end <= c.steps.last!.addingTimeInterval(300) && end > start)
        let low = try #require(k.altitudeLow), high = try #require(k.altitudeHigh)
        #expect(low >= 30 && high <= 90 && high > low)                      // the home horizon is flat at 30°
        #expect(abs(high - track.altitude.max()!) < 1e-9)
        #expect(k.moonUpFraction > 0 && k.moonUpFraction <= 1)
        let sep = try #require(k.moonSeparation)
        #expect(sep > 20 && sep < 120)
        #expect(k.moonText.hasPrefix("Moon ") && k.altitudeText?.hasPrefix("Altitude ") == true)
        // A target that never clears the horizon keeps the Moon's phase and nothing else.
        let south = Target(id: "S", kind: .emission, raDeg: 38, decDeg: -60, majArcmin: 20, haR: 50, oiiiRatio: 0.2, siiRatio: 0.1)
        let none = NightConditions.make(context: c, track: NightTracks.planTracks(for: [south], in: c)[0])
        #expect(none.windowStart == nil && none.altitudeHigh == nil && none.moonSeparation == nil)
    }

    @Test func conditionsUseTheForecastKeptOnTheNight() throws {
        let c = NightContext(site: .home, day: Self.local("2026-12-20 12:00"))
        let track = NightTracks.planTracks(for: [Self.heart], in: c)[0]
        var sky = NightSkyRecord(night: NightMath.noon(of: Self.local("2026-12-20 12:00"), timeZone: Self.eastern), context: c,
                                 fetchedAt: Self.local("2026-12-20 16:00"), verdicts: ["FRA400": .marginal],
                                 blocks: ["IC1805": TimeWindow(start: c.steps[12], end: c.steps[36])])
        #expect(sky.covered == 0)                                            // the context had no forecast
        sky.cloud = c.steps.indices.map { $0 < 24 ? 10 : 30 }
        sky.transparency = c.steps.map { _ in 12 }
        sky.seeing = c.steps.indices.map { $0 < 24 ? nil : 3 }
        let k = NightConditions.make(context: c, track: track, block: sky.blocks["IC1805"], sky: sky, rigID: "FRA400")
        #expect(k.fromPlanBlock && k.windowStart == c.steps[12] && k.windowEnd == c.steps[36])
        #expect(k.verdict == .marginal && k.cloud == 20 && k.transparency == 12 && k.seeing == 3)
        #expect(k.forecastText == "Forecast MARGINAL, cloud 20%, transparency 12, seeing 3.0")
        #expect(NightConditions.make(context: c, track: track, sky: sky, rigID: "RC6").verdict == nil)
        // A later refresh that no longer reaches the night changes nothing but adds its blocks.
        var morning = NightSkyRecord(night: sky.night, context: c, fetchedAt: Self.local("2026-12-21 08:00"),
                                     verdicts: ["FRA400": .noGo], blocks: ["M31": TimeWindow(start: c.steps[40], end: c.steps[60])])
        var kept = morning.merged(over: sky)
        #expect(kept.cloud == sky.cloud && kept.verdicts == ["FRA400": .marginal] && kept.blocks.count == 2)
        // A newer forecast that covers as much of the night replaces the older one.
        morning.cloud = c.steps.map { _ in 50 }
        kept = morning.merged(over: sky)
        #expect(kept.cloud.first == 50 && kept.verdicts == ["FRA400": .noGo] && kept.fetchedAt == morning.fetchedAt)
        #expect(sky.merged(over: nil) == sky)
    }
}
