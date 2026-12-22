import Foundation
import Testing
@testable import PlannerCore

/// Code audit speed items (C12 to C15): each must give exactly what the slower code gave.
@Suite struct AuditSpeedTests {
    // MARK: C12 search

    /// The matching the app used before: fold every name of every target for each search.
    private func slowSearch(_ targets: [Target], _ query: String) -> [String] {
        let q = Catalog.foldGeneral(query)
        return targets.filter { t in t.searchNames.contains { Catalog.foldGeneral($0).contains(q) } }.map(\.id)
    }

    @Test func foldIsTheSameBothWays() throws {
        let odd = ["", " ", "-", "NGC 7000", "Sh2-240", "sh 2 - 240", "Tab\tand\r\nbreaks\u{0B}\u{0C}", "Barnard’s Loop",
                   "Étoile – nébuleuse", "IC\u{00A0}1805", "ǅungla", "STRASSE ẞ", "İstanbul", "π-1 Gruis", "M 31 🌌"]
        for s in odd { #expect(Catalog.fold(s) == Catalog.foldGeneral(s), "\(s)") }
        let all = try BundledCatalog.load()
        for t in all.targets {
            for name in t.searchNames where Catalog.fold(name) != Catalog.foldGeneral(name) {
                Issue.record("fold differs for \(name)")
            }
        }
    }

    @Test func searchFindsExactlyWhatItDid() throws {
        let all = try BundledCatalog.load()
        let queries = ["m31", "M 31", "NGC 7000", "ngc70", "sh2 105", "Sh2-1", "california", "Heart Nebula", "veil",
                       "cygnus loop", "IC 1318", "abell 85", "squid", "g116.9+0.2", "ldn", "barnard", "7", "x", "zzzz",
                       "north america", "é", "’s"]
        for q in queries {
            #expect(all.search(q).map(\.id) == slowSearch(all.targets, q), "\(q)")
        }
        // A term never matches across two names of one target.
        let t = Target(id: "NGC1", aliases: ["Abc"], commonName: "Def", kind: .emission, raDeg: 0, decDeg: 0, majArcmin: 10)
        #expect(t.matches(SearchTerm("ABC")) && t.matches(SearchTerm("d e-f")) && t.matches(SearchTerm("ngc 1")))
        #expect(!t.matches(SearchTerm("abcdef")) && !t.matches(SearchTerm("ngc1abc")) && !t.matches(SearchTerm("é")))
        // Names outside ASCII are compared as text, as before.
        let accented = Target(id: "X1", commonName: "Étoile e\u{301}clat", kind: .emission, raDeg: 0, decDeg: 0, majArcmin: 10)
        for q in ["étoile", "éclat", "e", "clat", "toile", "x1", "zz"] {
            #expect(accented.matches(SearchTerm(q))
                    == accented.searchNames.contains { Catalog.foldGeneral($0).contains(Catalog.foldGeneral(q)) }, "\(q)")
        }
    }
}

/// Code audit C13: what each settings change sets off.
@Suite struct SettingsChangeTests {
    private func kind(_ change: (inout PlannerSettings) -> Void) -> SettingsChange {
        let old = PlannerSettings()
        var new = old
        change(&new)
        return SettingsChange.kind(from: old, to: new)
    }

    /// Every stored property has a line in the table, and the table names nothing else. A new setting fails here
    /// until its kind is decided.
    @Test func everySettingIsSorted() {
        let stored = Mirror(reflecting: PlannerSettings()).children.compactMap(\.label)
        let listed = SettingsChange.fields.map(\.name)
        #expect(Set(stored) == Set(listed), "not sorted: \(Set(stored).symmetricDifference(listed).sorted())")
        #expect(listed.count == Set(listed).count)
        #expect(stored.count == 21)
    }

    @Test func nothingChangedIsNothing() {
        #expect(kind { _ in } == .none)
    }

    @Test func siteAndDarknessRebuildTheTracks() {
        #expect(kind { $0.site.observer.latitude += 1 } == .tracks)
        #expect(kind { $0.site.horizon = .flat(20) } == .tracks)
        #expect(kind { $0.site.bortle = 4 } == .tracks)
        #expect(kind { $0.site.sqm = 20.5 } == .tracks)
        #expect(kind { $0.site.timeZoneID = "America/Denver" } == .tracks)
        #expect(kind { $0.darknessLimit = .nautical } == .tracks)
        // A new name with a new place is still a new place.
        #expect(kind { $0.site.name = "Dark site"; $0.site.observer.longitude -= 2 } == .tracks)
    }

    @Test func rigAndFilterChangesRank() {
        #expect(kind { $0.rigs[0].focalLengthMM += 1 } == .ranking)
        #expect(kind { $0.rigs[0].rotationDeg = 0 } == .ranking)
        #expect(kind { $0.rigs.removeLast() } == .ranking)
        #expect(kind { $0.rigs.append($0.rigs[0]) } == .ranking)
        #expect(kind { $0.activeRigID = Rig.rc6.id } == .ranking)
        #expect(kind { $0.minimumWindowMinutes = 90 } == .ranking)
        #expect(kind { $0.flags["NGC7000"] = .done } == .ranking)
        #expect(kind { $0.rankGuessesLower.toggle() } == .ranking)
        #expect(kind { $0.mosaicRigIDs.insert(Rig.fra400.id) } == .ranking)
        #expect(kind { $0.filtersInWheel.insert(.lQuad) } == .ranking)
        #expect(kind { $0.narrowbandMoonlight = 0.5 } == .ranking)
    }

    @Test func verdictPlanAndNotificationChangesOnlyPublish() {
        #expect(kind { $0.thresholds.goodCloud = 30 } == .publish)
        #expect(kind { $0.thresholds.dewWarnings.toggle() } == .publish)
        #expect(kind { $0.notificationsOn.toggle() } == .publish)
        #expect(kind { $0.notifyHour = 15 } == .publish)
        #expect(kind { $0.notifyMinute = 30 } == .publish)
        #expect(kind { $0.logReminderOn.toggle() } == .publish)
        #expect(kind { $0.meridianFlipLoss.toggle() } == .publish)
        #expect(kind { $0.setupMinutes = 15 } == .publish)
        #expect(kind { $0.flipMinutes = 5 } == .publish)
        #expect(kind { $0.minimumPanelHours = 1.5 } == .publish)
        // A rig's name is on the widgets.
        #expect(kind { $0.rigs[0].name = "Wide rig" } == .publish)
    }

    @Test func namesAndTheSeasonSwitchOnlySave() {
        #expect(kind { $0.site.name = "Back garden" } == .saveOnly)
        #expect(kind { $0.seasonAlertOn.toggle() } == .saveOnly)
    }

    @Test func theHeaviestChangeWins() {
        #expect(kind { $0.site.name = "Back garden"; $0.notifyHour = 15 } == .publish)
        #expect(kind { $0.notifyHour = 15; $0.flags["M31"] = .skip } == .ranking)
        #expect(kind { $0.flags["M31"] = .skip; $0.darknessLimit = .nautical } == .tracks)
        #expect(SettingsChange.allCases.sorted() == [.none, .saveOnly, .publish, .ranking, .tracks])
    }
}

/// Code audit C14: tracks worked out in parallel are the tracks worked out in order.
@Suite struct ParallelTests {
    @Test func mapKeepsOrderAndValues() {
        for count in [0, 1, 63, 511, 512, 513, 5_000, 11_872] {
            for slices in [1, 2, 3, 8, 64] {
                let got = Parallel.map(count, slices: slices) { $0 &* 2_654_435_761 % 1_000_003 }
                #expect(got == (0..<count).map { $0 &* 2_654_435_761 % 1_000_003 }, "\(count) items, \(slices) slices")
            }
        }
        let words = Parallel.map(2_000) { "item \($0)" }
        #expect(words.count == 2_000 && words[0] == "item 0" && words[1_999] == "item 1999")
    }

    @Test func tracksMatchTheOneByOneBuild() throws {
        let all = try BundledCatalog.load(minDec: BundledCatalog.minDec)
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(identifier: "UTC")!
        let day = utc.date(from: DateComponents(year: 2026, month: 12, day: 21, hour: 17))!
        let context = NightContext(site: .home, day: day)
        let tracks = NightTracks(context: context, targets: all.targets)
        let prep = StepPrep(context)
        #expect(tracks.summaries.count == all.targets.count)
        for i in all.targets.indices {
            let one = prep.summary(for: all.targets[i], index: i, from: 0)
            let got = tracks.summaries[i]
            let same = got.targetIndex == one.targetIndex && got.usableMinutes == one.usableMinutes
                && got.upMinutes == one.upMinutes && got.skyMu == one.skyMu && got.skyMuNoMoon == one.skyMuNoMoon
                && got.transmission == one.transmission && got.moonSeparation == one.moonSeparation
                && got.maxAltitude == one.maxAltitude && got.transit == one.transit
            if !same {
                Issue.record("track differs for \(all.targets[i].id)")
            }
        }
    }
}

/// Code audit C15: kept formatters write what a fresh one writes.
@Suite struct DateLabelsTests {
    private func fresh(_ date: Date, _ format: String, _ zone: TimeZone, posix: Bool) -> String {
        let f = DateFormatter()
        if posix { f.locale = Locale(identifier: "en_US_POSIX") }
        f.timeZone = zone
        f.dateFormat = format
        return f.string(from: date)
    }

    @Test func sameTextAsAFreshFormatter() {
        let zones = ["America/New_York", "America/Denver", "UTC", "Australia/Sydney"].map { TimeZone(identifier: $0)! }
        let formats = ["h:mm a", "EEE d MMM", "d MMM", "EEEE", "EEEE d MMMM", "MMMM d", "yyyy-MM-dd"]
        // Around both clock changes and a year end.
        let dates = [1_794_000_000.0, 1_773_558_000, 1_793_512_800, 1_798_761_599, 1_798_761_600].map(Date.init(timeIntervalSince1970:))
        for round in 0..<2 {
            for zone in zones { for format in formats { for date in dates { for posix in [true, false] {
                #expect(DateLabels.string(date, format: format, timeZone: zone, posix: posix)
                        == fresh(date, format, zone, posix: posix), "\(format) \(zone.identifier) round \(round)")
            } } } }
        }
    }

    /// The site's time zone can change in Settings: each zone has its own formatter.
    @Test func aChangedTimeZoneIsNotServedTheOldOne() {
        let date = Date(timeIntervalSince1970: 1_798_000_000)
        let east = DateLabels.string(date, format: "h:mm a", timeZone: TimeZone(identifier: "America/New_York")!, posix: true)
        let west = DateLabels.string(date, format: "h:mm a", timeZone: TimeZone(identifier: "America/Los_Angeles")!, posix: true)
        let eastAgain = DateLabels.string(date, format: "h:mm a", timeZone: TimeZone(identifier: "America/New_York")!, posix: true)
        #expect(east != west && east == eastAgain)
    }

    @Test func manyThreadsAtOnce() async {
        let zone = TimeZone(identifier: "America/New_York")!
        let expected = (0..<200).map { fresh(Date(timeIntervalSince1970: 1_798_000_000 + Double($0) * 3_600), "h:mm a", zone, posix: true) }
        await withTaskGroup(of: Bool.self) { group in
            for _ in 0..<8 {
                group.addTask {
                    (0..<200).allSatisfy {
                        DateLabels.string(Date(timeIntervalSince1970: 1_798_000_000 + Double($0) * 3_600), format: "h:mm a",
                                          timeZone: zone, posix: true) == expected[$0]
                    }
                }
            }
            for await ok in group { #expect(ok) }
        }
    }
}

/// Code audit C17: old verdict entries are dropped, nothing else is touched.
@Suite struct VerdictRecordsTests {
    @Test func onlyOldVerdictEntriesAreStale() {
        let zone = TimeZone(identifier: "America/New_York")!
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = zone
        let today = cal.date(from: DateComponents(year: 2026, month: 12, day: 21, hour: 12))!
        let keys = [
            "verdict.2026-12-21.FRA400", "verdict.2026-12-21.FRA400.snapshot",   // tonight
            "verdict.2026-12-14.RC6", "verdict.2026-12-14.RC6.snapshot",         // a week ago: kept
            "verdict.2026-12-13.RC6", "verdict.2026-12-13.RC6.snapshot",         // older: stale
            "verdict.2026-3-8.FRA400", "verdict.2025-12-31.my.rig.snapshot",     // months old, rig id with full stops
            "verdict.2027-1-2.FRA400",                                           // ahead: kept
            "verdict.", "verdict.2026-12-01", "verdict.2026-12-01.", "verdict.notadate.FRA400", "verdict.2026-13-01.FRA400",
            "verdictScene", "watch.alerted", "skymapScene", "AppleLanguages", "",
        ]
        let stale = VerdictRecords.staleKeys(keys, today: today, timeZone: zone)
        #expect(Set(stale) == ["verdict.2026-12-13.RC6", "verdict.2026-12-13.RC6.snapshot", "verdict.2026-3-8.FRA400",
                               "verdict.2025-12-31.my.rig.snapshot"])
        #expect(VerdictRecords.staleKeys(keys, today: today, timeZone: zone, keepDays: 0).contains("verdict.2026-12-14.RC6"))
        #expect(!VerdictRecords.staleKeys(keys, today: today, timeZone: zone, keepDays: 0).contains("verdict.2026-12-21.FRA400"))
    }
}
