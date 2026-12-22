import Foundation
import Testing
@testable import PlannerCore

/// Weather-aware runs, Phase C: tonight's pick holds unless a change is worth it, and alerts come once.
@Suite struct TonightPickTests {
    static let noon = WeatherRunTests.noon

    static func context(_ cloud: @escaping (Int) -> Double?) -> NightContext {
        NightContext(site: .home, day: noon, limit: .astronomical, forecast: ForecastNightTests.forecast(from: noon, hours: 82, cloud: cloud))
    }

    static func publish(_ plan: Plan, _ stored: TonightPick? = nil, at hour: Double, cloud: @escaping (Int) -> Double?) throws -> TonightPick.Published {
        let targets = try plan.entries.map { try PlanMoonTests.target($0.targetID) }
        return TonightPick.publish(plan: plan, targets: Dictionary(targets.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a }), context: context(cloud),
                                   night: noon, options: WeatherRunTests.options, bias: EntryBias(), stored: stored, now: noon.addingTimeInterval(hour * 3600))
    }

    /// Two moonlight targets on a bright-Moon night: NGC 7000 sets 2.5 hours into the dark, IC 1848 is up nearly all night.
    static let plan = PlanMoonTests.plan([PlanMoonTests.entry("NGC7000", .d2), PlanMoonTests.entry("IC1848", .d2)])

    static func names(_ p: TonightPick) -> [String] { p.items.map(\.name) }

    /// The morning forecast: clear for an hour after dusk only, which NGC 7000 gets.
    static func morning() throws -> TonightPick {
        let first = try publish(plan, at: 1) { (6..<7).contains($0) ? 0 : 100 }
        #expect(first.replaced == nil && names(first.pick) == ["NGC7000"])
        return first.pick
    }

    @Test func aSmallGainDoesNotChangeThePick() throws {
        let old = try Self.morning()
        let cloud: (Int) -> Double? = { (5..<8).contains($0) ? 0 : 100 }
        // On its own the new forecast would choose the other target, for no more hours.
        #expect(try Self.names(Self.publish(Self.plan, at: 3, cloud: cloud).pick) == ["IC1848"])
        let held = try Self.publish(Self.plan, old, at: 3, cloud: cloud)
        #expect(held.replaced == nil && Self.names(held.pick) == ["NGC7000"])
        #expect(held.pick.since == old.since)
        // Its times follow the forecast, and the other target says why it waits.
        #expect(held.pick.timings[0].hours > old.timings[0].hours + 0.5)
        #expect(held.pick.timings[1].dropped == .pickStands)
        #expect(held.night.timings == held.pick.timings)
        #expect(held.night.tracks.count == 2)
    }

    @Test func aBigGainChangesIt() throws {
        let old = try Self.morning()
        let new = try Self.publish(Self.plan, old, at: 3) { _ in 0 }
        #expect(new.replaced == old && Self.names(new.pick) == ["IC1848"])
        // The same forecast again: nothing more to say.
        #expect(try Self.publish(Self.plan, new.pick, at: 4) { _ in 0 }.replaced == nil)
    }

    @Test func aCloudyTurnChangesIt() throws {
        let old = try Self.morning()
        let later = try Self.publish(Self.plan, old, at: 3) { (13..<14).contains($0) ? 0 : 100 }
        #expect(later.replaced == old && Self.names(later.pick) == ["IC1848"])
        let none = try Self.publish(Self.plan, old, at: 3) { _ in 100 }
        #expect(none.replaced == old && none.pick.items.isEmpty && none.pick.words == nil)
        // Half an hour opening up again is not worth a new alert; a whole night is.
        #expect(try Self.publish(Self.plan, none.pick, at: 4) { _ in 0 }.replaced == none.pick)
    }

    @Test func nothingChangesAfterTheStart() throws {
        let old = try Self.morning(), start = try #require(old.start)
        let hour = start.timeIntervalSince(Self.noon) / 3600
        #expect(!old.isLocked(at: start.addingTimeInterval(-60)) && old.isLocked(at: start))
        for cloud in [0.0, 100] {
            let p = try Self.publish(Self.plan, old, at: hour + 0.1) { _ in cloud }
            #expect(p.replaced == nil && p.pick == old && p.night.timings == old.timings)
        }
        // Hours logged while it runs don't move it either.
        var logged = Self.plan
        logged.entries[0].logs = [HourLog(night: Self.noon, hours: 1, filter: .d2)]
        #expect(try Self.publish(logged, old, at: hour + 0.1) { _ in 0 }.pick == old)
        // A pick first made in the middle of its night can still follow the download that is on its way.
        let late = try Self.publish(Self.plan, at: hour + 1) { (6..<7).contains($0) ? 0 : 100 }.pick
        #expect(!late.isLocked(at: Self.noon.addingTimeInterval((hour + 1.1) * 3600)))
        #expect(late.isLocked(at: Self.noon.addingTimeInterval((hour + 1.3) * 3600)))
    }

    @Test func changesByHandCountAtOnce() throws {
        let old = try Self.morning(), hour = try #require(old.start).timeIntervalSince(Self.noon) / 3600
        let clear: (Int) -> Double? = { (5..<8).contains($0) ? 0 : 100 }
        var edited = Self.plan
        edited.entries[0].setGoal(10, for: .d1)
        // Before the start and after it, and without an alert.
        for at in [3, hour + 0.1] {
            let p = try Self.publish(edited, old, at: at, cloud: clear)
            #expect(p.replaced == nil && p.pick.since == Self.noon.addingTimeInterval(at * 3600))
        }
        var logged = Self.plan
        logged.entries[0].logs = [HourLog(night: Self.noon.addingTimeInterval(-86_400), hours: 1, filter: .d2)]
        #expect(try Self.publish(logged, old, at: 3, cloud: clear).pick.since != old.since)
        // Another night or another plan starts afresh.
        var other = Self.plan
        other.id = UUID()
        #expect(try Self.publish(other, old, at: 3) { _ in 0 }.replaced == nil)
        let options = WeatherRunTests.options
        #expect(old.applies(to: Self.plan, night: Self.noon, options: options, site: .home, limit: .astronomical))
        #expect(!old.applies(to: edited, night: Self.noon, options: options, site: .home, limit: .astronomical))
        #expect(!old.applies(to: Self.plan, night: Self.noon.addingTimeInterval(86_400), options: options, site: .home, limit: .astronomical))
    }

    /// The app opened with yesterday's download: the stars alone made a pick, and the day's first forecast is no change.
    @Test func theFirstForecastIsNoChange() throws {
        let targets = Dictionary(uniqueKeysWithValues: try Self.plan.entries.map { ($0.targetID, try PlanMoonTests.target($0.targetID)) })
        let old = TonightPick.publish(plan: Self.plan, targets: targets, context: NightContext(site: .home, day: Self.noon, limit: .astronomical, forecast: nil),
                                      night: Self.noon, options: WeatherRunTests.options, bias: EntryBias(), stored: nil, now: Self.noon).pick
        #expect(Self.names(old) == ["IC1848"])
        let first = try Self.publish(Self.plan, old, at: 1) { _ in 100 }
        #expect(first.replaced == nil && first.pick.items.isEmpty)
    }

    @Test func thePickIsKeptAsWritten() throws {
        let old = try Self.morning()
        #expect(try JSONDecoder().decode(TonightPick.self, from: JSONEncoder().encode(old)) == old)
        #expect(old.words == "NGC7000 with D2")
    }

    @Test func theLookAheadShowsThePick() throws {
        let cloud: (Int) -> Double? = { (5..<8).contains($0 % 24) ? 0 : 100 }
        let pick = try Self.publish(Self.plan, Self.morning(), at: 3, cloud: cloud).pick
        let targets = Dictionary(uniqueKeysWithValues: try Self.plan.entries.map { ($0.targetID, try PlanMoonTests.target($0.targetID)) })
        let tracks = targets.mapValues { SkyTrack(target: $0, sky: WeatherRunTests.sky, nights: 3) }
        let run = RunSchedule(plan: Self.plan, tracks: tracks, options: WeatherRunTests.options, weather: WeatherRunTests.weather(cloud: cloud),
                              targets: targets, tonight: pick)
        #expect(run.nights[0].blocks.map(\.targetID) == ["NGC7000"])
        #expect(run.nights[0].blocks[0].start == pick.start)
    }

    // MARK: Alerts

    @Test func alertsOnlyOnceAndOnlyForTonight() throws {
        let a = Self.noon, b = a.addingTimeInterval(3600), c = a.addingTimeInterval(7200)
        let go = VerdictSnapshot(level: .go, forecast: a)
        #expect(ChangeAlert.changes(from: nil, to: go).isEmpty)
        // GO to MARGINAL is no alert; on to NO-GO is, once.
        let marginal = VerdictSnapshot(level: .marginal, after: go, forecast: b)
        #expect(ChangeAlert.changes(from: go, to: marginal).isEmpty && marginal.call == .go)
        let noGo = VerdictSnapshot(level: .noGo, after: marginal, forecast: c)
        #expect(ChangeAlert.changes(from: marginal, to: noGo) == [.verdict(from: .go, to: .noGo)])
        #expect(ChangeAlert.changes(from: noGo, to: VerdictSnapshot(level: .noGo, after: noGo, forecast: c.addingTimeInterval(60))).isEmpty)
        // The same forecast with a changed threshold: his own doing.
        #expect(ChangeAlert.changes(from: marginal, to: VerdictSnapshot(level: .noGo, after: marginal, forecast: b)).isEmpty)
        // A new National Weather Service file alone can turn it.
        #expect(ChangeAlert.changes(from: go, to: VerdictSnapshot(level: .noGo, after: go, forecast: a, service: b)).count == 1)

        let old = try Self.morning(), new = try Self.publish(Self.plan, old, at: 3) { _ in 0 }
        let both = ChangeAlert.changes(from: go, to: VerdictSnapshot(level: .noGo, after: go, forecast: b), replaced: new.replaced, pick: new.pick)
        #expect(ChangeAlert.title(both, rigName: "FRA400") == "Tonight on FRA400 is now NO-GO")
        #expect(ChangeAlert.lines(both) == ["Was GO.", "Now IC1848 with D2 (was NGC7000 with D2)."])
        let one = ChangeAlert.changes(from: go, to: go, replaced: new.replaced, pick: new.pick)
        #expect(ChangeAlert.title(one, rigName: "FRA400") == "Tonight's pick changed")
        #expect(ChangeAlert.title([], rigName: "FRA400") == nil)
        #expect(ChangeAlert.lines([.pick(from: "A with D1", to: nil)]) == ["Now nothing to shoot (was A with D1)."])
    }

    /// Jake, 2026-12-22: "bring back the rain alert".
    @Test func rainThatBecomesLikelyIsToldOnce() {
        let a = Self.noon, b = a.addingTimeInterval(3600), c = a.addingTimeInterval(7200)
        let dry = VerdictSnapshot(level: .go, service: a)
        let possible = VerdictSnapshot(level: .go, after: dry, service: b, rain: .possible, rainKind: "rain")
        #expect(ChangeAlert.changes(from: dry, to: possible).isEmpty)
        let likely = VerdictSnapshot(level: .go, after: possible, service: c, rain: .likely, rainKind: "snow")
        let told = ChangeAlert.changes(from: possible, to: likely)
        #expect(told == [.rainLikely(kind: "snow")])
        #expect(ChangeAlert.title(told, rigName: "FRA400") == "Snow now likely tonight" && ChangeAlert.lines(told) == ["Snow now likely."])
        // Still likely, and likely again after a launch without the service's file: told already.
        let later = VerdictSnapshot(level: .go, after: likely, service: c.addingTimeInterval(3600), rain: .likely, rainKind: "rain")
        #expect(ChangeAlert.changes(from: likely, to: later).isEmpty)
        let missing = VerdictSnapshot(level: .go, after: later)
        #expect(missing.rain == .likely && ChangeAlert.changes(from: missing, to: later).isEmpty)
        // A dry forecast in between makes it news again. Not on the first look at a night.
        let dryAgain = VerdictSnapshot(level: .go, after: later, service: b)
        #expect(ChangeAlert.changes(from: dryAgain, to: later).count == 1 && ChangeAlert.changes(from: nil, to: likely).isEmpty)
        // With a turned verdict, one alert says both.
        let both = ChangeAlert.changes(from: possible, to: VerdictSnapshot(level: .noGo, after: possible, service: c, rain: .likely))
        #expect(ChangeAlert.lines(both) == ["Was GO.", "Rain or snow now likely."])
    }

    /// Snapshots stored by earlier builds had the window and the rain in them.
    @Test func olderSnapshotsStillRead() throws {
        let old = try JSONDecoder().decode(VerdictSnapshot.self, from: Data(#"{"level":"GO","window":{"start":0,"end":3600},"rain":1}"#.utf8))
        #expect(old.level == .go && old.call == nil)
        #expect(VerdictSnapshot(level: .marginal, after: old).call == .go)
    }
}
