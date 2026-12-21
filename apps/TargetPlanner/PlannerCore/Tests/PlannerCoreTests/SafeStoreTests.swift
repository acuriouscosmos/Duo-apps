import Foundation
import Testing
@testable import PlannerCore

/// Audit B1 and F10: saved files from earlier builds still read; a file that fails to read is kept, never
/// silently replaced; backups round-trip exactly.
@Suite struct SafeStoreTests {
    private func tempDir() -> URL {
        let d = URL.temporaryDirectory.appending(path: "safestore-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }

    private func copyFixture(_ name: String, to dir: URL, as file: String) throws -> URL {
        let url = dir.appending(path: file)
        try Fixture.data("saved/\(name).json").write(to: url)
        return url
    }

    // MARK: Files saved by earlier builds (hand-written from the schema at each build's commit)

    @Test(arguments: ["71", "97", "120", "pkg5"])
    func settingsFromEarlierBuildsReadStrictly(build: String) throws {
        let dir = tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = try copyFixture("settings-\(build)", to: dir, as: "settings.json")
        let out = PlannerSettings.loadSafely(from: url, keepIn: dir.appending(path: "Backups"))
        #expect(out.problem == nil, "\(out.problem?.detail ?? "")")
        let s = out.value
        #expect(s.activeRigID == "RC6")
        #expect(s.darknessLimit == .nautical)
        #expect(s.minimumWindowMinutes == 90)
        #expect(s.flags == ["NGC6888": .inProgress, "M31": .done, "IC1805": .skip])
        #expect(s.site.horizon[9] == 55 && s.site.horizon[10] == 45 && s.site.horizon[0] == 30)
        #expect(s.notifyHour == 17 && s.notifyMinute == 30)
        #expect(s.rigs == Rig.defaults)
        if build != "71" { #expect(s.mosaicRigIDs == ["FRA400"]) }
        #expect(s.logReminderOn == (build != "pkg5"))
        if build == "120" || build == "pkg5" {
            #expect(s.narrowbandMoonlight == 0.3)
            #expect(s.thresholds.goodCloud == 25)
            #expect(s.filtersInWheel == [.d1, .d2, .uvIRCut])
        }
        // Nothing was kept aside for a good file.
        #expect(!FileManager.default.fileExists(atPath: dir.appending(path: "Backups").path(percentEncoded: false)))
    }

    @Test(arguments: ["71", "97", "120", "pkg5"])
    func userLogFromEarlierBuildsReadsStrictly(build: String) throws {
        let dir = tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = try copyFixture("userlog-\(build)", to: dir, as: "userlog.json")
        let out = UserLog.loadSafely(from: url, keepIn: dir.appending(path: "Backups"))
        #expect(out.problem == nil, "\(out.problem?.detail ?? "")")
        let log = out.value
        let plan = try #require(log.plans.first)
        #expect(plan.name == "Cygnus week" && plan.status == .active)
        let crescent = plan.entries[0]
        #expect(crescent.targetID == "NGC6888")
        #expect(log.records["NGC7000"]?.undatedHours == 6)
        switch build {
        case "71":
            #expect(crescent.loggedHours == 4.25)
            #expect(plan.keepUntilGoals == nil)
        case "pkg5":
            // Package 5 (audit F9): a log entered as subs × seconds keeps its count and length.
            #expect(crescent.loggedHours == 7.25)
            #expect(crescent.loggedHours(filter: .d2) == 3)
            #expect(crescent.logs.last?.subs == 12 && crescent.logs.last?.subSeconds == 600)
            #expect(crescent.logs.first?.subs == nil)
            #expect(plan.entries[2].loggedHours(panel: 1) == 1)
            #expect(log.plans.count == 2)
        default:
            #expect(crescent.loggedHours == 5.25)
            #expect(crescent.loggedHours(filter: .d2) == 1)
            #expect(plan.untilGoals && crescent.hourGoals == ["D1": 10, "D2": 5])
            let mosaic = plan.entries[2]
            #expect(mosaic.mosaic == MosaicSpec(rows: 1, columns: 2, overlap: 0.15, angle: 90))
            #expect(mosaic.loggedHours(panel: 1) == 1)
            #expect(log.plans.count == 2)
        }
        if build == "120" || build == "pkg5" {
            #expect(log.results.count == 1 && log.results[0].snrDB == 31.4)
        }
    }

    // MARK: Failed reads (B1)

    @Test func unreadableFileIsKeptAndReported() throws {
        let dir = tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appending(path: "userlog.json")
        let broken = Data(#"{"plans": [{"id": "not a uuid"#.utf8)
        try broken.write(to: url)
        let keep = dir.appending(path: "Backups")
        let now = ISO8601DateFormatter().date(from: "2026-12-18T05:41:00Z")!
        let out = UserLog.loadSafely(from: url, keepIn: keep, now: now)
        let problem = try #require(out.problem)
        #expect(problem.kind == .unreadable)
        #expect(out.value == UserLog())
        let kept = try #require(problem.keptAs)
        #expect(kept.lastPathComponent.hasPrefix("userlog-unreadable-2026-12-1"))
        #expect(try Data(contentsOf: kept) == broken)
        // The original stays where it was until the app saves; the copy is never overwritten.
        #expect(try Data(contentsOf: url) == broken)
        #expect(problem.message.contains(kept.lastPathComponent))
    }

    @Test func oneBadPlanLeavesTheOthers() throws {
        let dir = tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        // A later build's filter name in one log: that plan fails, the other plan and the results survive.
        var text = try Fixture.text("saved/userlog-120.json")
        text = text.replacingOccurrences(of: #""filter": "D2""#, with: #""filter": "H-beta""#)
        let url = dir.appending(path: "userlog.json")
        try Data(text.utf8).write(to: url)
        let out = UserLog.loadSafely(from: url, keepIn: dir.appending(path: "Backups"))
        let problem = try #require(out.problem)
        #expect(problem.kind == .partial)
        #expect(problem.keptAs != nil)
        #expect(out.value.plans.map(\.name) == ["Old plan"])
        #expect(out.value.results.count == 1)
        #expect(out.value.records["NGC7000"]?.undatedHours == 6)
    }

    @Test func badSettingsFieldTakesItsDefaultOnly() throws {
        let dir = tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        var text = try Fixture.text("saved/settings-120.json")
        text = text.replacingOccurrences(of: #""notifyHour": 17"#, with: #""notifyHour": "five""#)
        let url = dir.appending(path: "settings.json")
        try Data(text.utf8).write(to: url)
        let out = PlannerSettings.loadSafely(from: url, keepIn: dir.appending(path: "Backups"))
        #expect(out.problem?.kind == .partial)
        #expect(out.value.notifyHour == PlannerSettings().notifyHour)
        #expect(out.value.site.horizon[9] == 55)
        #expect(out.value.flags.count == 3)
    }

    @Test func horizonWithoutThirtySixPointsFailsTheRead() throws {
        let short = #"{"altitudes": [10, 20, 30]}"#
        #expect(throws: DecodingError.self) { try JSONDecoder().decode(HorizonProfile.self, from: Data(short.utf8)) }
    }

    @Test func missingFileIsNotAProblem() {
        let out = UserLog.loadSafely(from: URL(filePath: "/nonexistent/userlog.json"), keepIn: tempDir())
        #expect(out.problem == nil && out.value == UserLog())
    }

    // MARK: Backups (F10)

    @Test func exportWipeImportRestoresExactly() throws {
        let dir = tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let settings = PlannerSettings.load(from: try copyFixture("settings-120", to: dir, as: "s.json"))
        let log = UserLog.load(from: try copyFixture("userlog-120", to: dir, as: "u.json"))
        #expect(log.plans.count == 2)
        let created = ISO8601DateFormatter().date(from: "2026-12-18T01:00:00Z")!
        let data = try Backup(created: created, appBuild: "121.1", settings: settings, userLog: log).encoded()

        // Wipe: the app starts from defaults; then import.
        let contents = try Backup.read(data)
        #expect(!contents.partial)
        #expect(contents.settings == settings)
        #expect(contents.userLog == log)
        #expect(contents.created == created)
        #expect(contents.summary == "2 plans, 5 hour logs, 1 integration result, settings and horizon")

        // Saved through the app's own files and read back: still identical.
        let sURL = dir.appending(path: "settings.json"), uURL = dir.appending(path: "userlog.json")
        try contents.settings!.save(to: sURL)
        try contents.userLog!.save(to: uURL)
        #expect(PlannerSettings.loadSafely(from: sURL, keepIn: dir).value == settings)
        #expect(UserLog.loadSafely(from: uURL, keepIn: dir).value == log)
    }

    @Test func importAcceptsKeptRawFiles() throws {
        let log = try Backup.read(Fixture.data("saved/userlog-97.json"))
        #expect(log.userLog?.plans.count == 2 && log.settings == nil && !log.partial)
        let s = try Backup.read(Fixture.data("saved/settings-71.json"))
        #expect(s.settings?.activeRigID == "RC6" && s.userLog == nil)
    }

    @Test func importRejectsOtherFiles() {
        #expect(throws: Backup.ImportError.notJSON) { try Backup.read(Data("hello".utf8)) }
        #expect(throws: Backup.ImportError.notTargetPlanner) { try Backup.read(Data(#"{"name": "x"}"#.utf8)) }
        #expect(throws: Backup.ImportError.newerFormat(9)) {
            try Backup.read(Data(#"{"format": 9, "settings": {}, "userLog": {}}"#.utf8))
        }
    }

    @Test func dailyCopiesKeepTheNewestFive() throws {
        let dir = tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let utc = TimeZone(identifier: "UTC")!
        let start = ISO8601DateFormatter().date(from: "2026-12-01T12:00:00Z")!
        // A file that isn't a daily copy is never pruned.
        try Data("{}".utf8).write(to: dir.appending(path: "userlog-unreadable-2026-11-30-120000.json"))
        for day in 0..<8 {
            let b = Backup(created: start.addingTimeInterval(Double(day) * 86_400), appBuild: nil,
                           settings: PlannerSettings(), userLog: UserLog())
            #expect(try DailyBackups.write(b, in: dir, timeZone: utc) != nil)
        }
        // A second write the same day leaves the first copy.
        let again = Backup(created: start.addingTimeInterval(7 * 86_400 + 3600), appBuild: "x",
                           settings: PlannerSettings(), userLog: UserLog())
        #expect(try DailyBackups.write(again, in: dir, timeZone: utc) == nil)
        let names = try FileManager.default.contentsOfDirectory(atPath: dir.path(percentEncoded: false)).sorted()
        #expect(names == ["Target Planner daily 2026-12-04.json", "Target Planner daily 2026-12-05.json",
                          "Target Planner daily 2026-12-06.json", "Target Planner daily 2026-12-07.json",
                          "Target Planner daily 2026-12-08.json", "userlog-unreadable-2026-11-30-120000.json"])
        let kept = try Backup.read(Data(contentsOf: dir.appending(path: "Target Planner daily 2026-12-08.json")))
        #expect(kept.created == start.addingTimeInterval(7 * 86_400))
    }
}
