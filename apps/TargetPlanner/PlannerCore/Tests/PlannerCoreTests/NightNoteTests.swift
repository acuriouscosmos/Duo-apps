import Foundation
import Testing
@testable import PlannerCore

/// Notes on whole nights (Jake, 2026-12-26): kept with the night, with or without hours, and never lost by a save.
@Suite struct NightNoteTests {
    static let flip = "Meridian flip failed at 02:10, mount lost and pointing at the ground."

    static func night(_ k: Int) -> Date { RecordTests.night(k) }

    @Test func aNoteNeedsNoHours() {
        var log = UserLog()
        log.saveNightNote("  \(Self.flip)\n", on: Self.night(0), replacing: nil)
        #expect(log.nightNote(on: Self.night(0)) == Self.flip && log.nightNote(on: Self.night(1)) == nil)
        let nights = Logbook.nights(log)
        #expect(nights.count == 1 && nights[0].lines.isEmpty && nights[0].hours == 0 && nights[0].note == Self.flip)
        // A night with only a note is not an imaging night in the totals.
        #expect(Logbook.overall(log, timeZone: RecordTests.eastern).nights == 0 && log.records.isEmpty)
    }

    @Test func notesJoinTheirNightsInOrder() {
        var log = RecordTests.sampleLog()
        log.saveNightNote("Cloud from 1.", on: Self.night(5), replacing: nil)
        log.saveNightNote(Self.flip, on: Self.night(1), replacing: nil)
        let nights = Logbook.nights(log)
        #expect(nights.map(\.night) == [20, 5, 1, 0].map(Self.night))
        #expect(nights.map(\.note) == [nil, "Cloud from 1.", Self.flip, nil])
        #expect(nights[2].lines.count == 1 && nights[1].lines.isEmpty)
        #expect(log.nightNotes.map(\.night) == [Self.night(1), Self.night(5)])
    }

    @Test func editingMovingAndRemoving() {
        var log = UserLog()
        log.saveNightNote("One", on: Self.night(0), replacing: nil)
        log.saveNightNote("One, corrected", on: Self.night(0), replacing: Self.night(0))
        #expect(log.nightNotes == [NightNote(night: Self.night(0), text: "One, corrected")])
        // Moved to another night.
        log.saveNightNote("One", on: Self.night(2), replacing: Self.night(0))
        #expect(log.nightNotes == [NightNote(night: Self.night(2), text: "One")])
        // A second note on a night, new or moved there, goes below the first.
        log.saveNightNote("Two", on: Self.night(2), replacing: nil)
        #expect(log.nightNote(on: Self.night(2)) == "One\n\nTwo" && log.nightNotes.count == 1)
        log.saveNightNote("Three", on: Self.night(3), replacing: nil)
        log.saveNightNote("Three", on: Self.night(2), replacing: Self.night(3))
        #expect(log.nightNotes == [NightNote(night: Self.night(2), text: "One\n\nTwo\n\nThree")])
        // Nothing typed adds nothing; an edit left empty removes the note.
        log.saveNightNote(" \n", on: Self.night(4), replacing: nil)
        #expect(log.nightNotes.count == 1)
        log.saveNightNote("", on: Self.night(2), replacing: Self.night(2))
        #expect(log.nightNotes.isEmpty)
        log.saveNightNote("Four", on: Self.night(0), replacing: nil)
        log.removeNightNote(on: Self.night(0))
        #expect(log == UserLog())
    }

    @Test func savedReadBackAndInBackups() throws {
        var log = RecordTests.sampleLog()
        log.saveNightNote("Line one\nLine \"two\"", on: Self.night(0), replacing: nil)
        let data = try SafeStore.encoder().encode(log)
        #expect(try SafeStore.decoder(lenient: false).decode(UserLog.self, from: data) == log)
        let backup = Backup(created: Self.night(0), appBuild: "1", settings: PlannerSettings(), userLog: log)
        let read = try Backup.read(backup.encoded())
        #expect(!read.partial && read.userLog == log && read.summary.contains("1 night note,"))
        // Changing the plans leaves the notes alone, and a file from before them reads with none.
        log.plans = [RecordTests.plan("A", ["X"])]
        log.plans.removeAll()
        #expect(log.nightNotes.count == 1)
        let before = try SafeStore.decoder(lenient: false).decode(UserLog.self, from: Fixture.data("saved/userlog-record.json"))
        #expect(before.nightNotes.isEmpty)
        // A damaged note is dropped in recovery, the others stay.
        let damaged = Data(#"{"schema": 2, "nightNotes": [{"night": "2026-12-15T17:00:00Z", "text": "Kept"}, {"night": 5}]}"#.utf8)
        let recovered = try SafeStore.decoder(lenient: true).decode(UserLog.self, from: damaged)
        #expect(recovered.nightNotes.map(\.text) == ["Kept"])
    }

    @Test func theCSVHasTheNote() {
        var log = RecordTests.sampleLog()
        log.saveNightNote("Flip failed, mount lost", on: Self.night(0), replacing: nil)
        log.saveNightNote("Cloud", on: Self.night(5), replacing: nil)
        let rows = Logbook.hoursCSV(log, timeZone: RecordTests.eastern).split(separator: "\n").map(String.init)
        #expect(rows.count == 7)
        #expect(rows[1].hasSuffix(",\"Flip failed, mount lost\"") && rows[2].hasSuffix(",\"Flip failed, mount lost\""))
        #expect(rows[4] == "2026-12-20" + String(repeating: ",", count: 22) + "Cloud")
        #expect(rows[4].split(separator: ",", omittingEmptySubsequences: false).count == rows[0].split(separator: ",").count)
    }
}
