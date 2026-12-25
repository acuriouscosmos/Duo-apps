import Foundation
import Testing
@testable import PlannerCore

@Suite struct WidgetFeedTests {
    @Test func roundTripThroughTheSharedStore() throws {
        let store = SharedFeedStore(backend: MemoryBackend())
        let feed = WidgetFeed.sample(now: Date(timeIntervalSince1970: 1_797_000_000))
        try store.write(feed, as: WidgetFeed.key)
        let back = try #require(try store.read(WidgetFeed.self, from: WidgetFeed.key))
        #expect(back == feed)
        #expect(back.rig(nil)?.rigID == "FRA400")
        #expect(back.rig("RC6")?.rigID == "FRA400", "unknown rig falls back to the active one")
        // Small enough for one keychain item.
        let size = try JSONEncoder().encode(feed).count
        #expect(size < 16_000, "feed is \(size) bytes")
    }

    @Test func entriesEveryHalfHourUntilTheNightIsOver() {
        let now = Date(timeIntervalSince1970: 1_797_000_000)
        let feed = WidgetFeed.sample(now: now)
        let dates = feed.entryDates(from: now)
        #expect(dates.first == now)
        #expect(zip(dates, dates.dropFirst()).allSatisfy { $1.timeIntervalSince($0) == 1800 })
        #expect(dates.last! < feed.darkEnd!)
        #expect(feed.cloudStrip(from: now).count == 12)
    }

    /// When a night is over the widget moves on to the next one the app wrote, without the app running
    /// (Jake, 2026-12-15: widgets stuck on "Open Target Planner for tonight" in the morning).
    @Test func movesOnToTheNextNightWhenOneIsOver() throws {
        let now = Date(timeIntervalSince1970: 1_797_000_000)
        var feed = WidgetFeed.sample(now: now)
        let day = 86_400.0
        var second = WidgetFeed.sample(now: now.addingTimeInterval(day))
        second.moonIllumination = 0.4
        var third = WidgetFeed.sample(now: now.addingTimeInterval(2 * day))
        third.moonIllumination = 0.5
        feed.nextNights = [second, third]
        let end = try #require(feed.darkEnd)
        #expect(end < feed.sunrise!)
        #expect(feed.night(at: now) == feed)
        #expect(feed.night(at: end.addingTimeInterval(-60)) == feed)
        #expect(feed.night(at: end.addingTimeInterval(60)).moonIllumination == 0.4)
        #expect(feed.night(at: end.addingTimeInterval(day + 60)).moonIllumination == 0.5)
        // Past the last night: the last one, whose night is over (the widget then asks for the app).
        #expect(feed.night(at: end.addingTimeInterval(3 * day)).moonIllumination == 0.5)
        // Old feeds without following nights still work.
        var old = feed
        old.nextNights = nil
        #expect(old.night(at: end.addingTimeInterval(60)) == old)
        // The timeline runs past the first night's end, every half hour, capped at 36 hours.
        let dates = feed.entryDates(from: now)
        #expect(dates.last! > end)
        #expect(dates.count == 72)
        // Three nights still fit comfortably in one keychain item, and decode back.
        let data = try JSONEncoder().encode(feed)
        #expect(data.count < 64_000, "feed is \(data.count) bytes")
        #expect(try JSONDecoder().decode(WidgetFeed.self, from: data) == feed)
    }

    @Test func notificationReadsLikeTheSpec() {
        let tz = TimeZone(identifier: "America/New_York")!
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = tz
        let at = { (h: Int, m: Int, d: Int) in cal.date(from: DateComponents(year: 2026, month: 12, day: d, hour: h, minute: m))! }
        let v = NightVerdict(level: .go, bestWindow: TimeWindow(start: at(21, 10, 13), end: at(3, 40, 14)), goodHours: 6,
                             dew: [DewAlert(level: .watch, from: at(23, 20, 13))], wind: nil,
                             forecastFetchedAt: at(11, 0, 13), hours: [])
        let top = [WidgetFeed.FeedTarget(id: "NGC6888", name: "NGC 6888", commonName: nil, filter: "D1", score: 90,
                                         transit: nil, usableHours: 4),
                   WidgetFeed.FeedTarget(id: "Sh2-129", name: "Sh2-129", commonName: nil, filter: "D1", score: 85,
                                         transit: nil, usableHours: 4)]
        let text = NightFormatter(timeZone: tz).notificationBody(v, top: top, at: at(16, 0, 13))
        #expect(text == "GO, 9:10 PM to 3:40 AM. Top: NGC 6888 with D1 then Sh2-129 with D1. Dew from 11:20 PM. Forecast 5 hours old.")
        // Scheduled ahead: which forecast it stands on, with the day once that is not the day it is shown.
        let ahead = NightFormatter(timeZone: tz).notificationBody(v, top: [], at: at(16, 0, 13), ahead: true)
        #expect(ahead.hasSuffix("As of the forecast from 11:00 AM, 5 hours old."))
        #expect(NightFormatter(timeZone: tz).notificationBody(v, top: [], at: at(16, 0, 14), ahead: true)
            .hasSuffix("As of the forecast from Sunday 11:00 AM, 29 hours old."))
    }
}

/// Jake, 2026-12-16: the widget shows the plan with hours per filter instead of the top targets.
@Suite struct FeedFilterHoursTests {
    @Test func hoursPerFilter() throws {
        var e = PlanEntry(targetID: "NGC7000", targetName: "NGC 7000", filter: .d1)
        #expect(e.hoursByFilter.map { $0.filter } == [.d1] && e.hoursByFilter[0].logged == 0)
        let night = Date(timeIntervalSince1970: 1_797_440_400)
        e.setHours(2, on: night, filter: .uvIRCut)
        e.logs.append(HourLog(night: night.addingTimeInterval(86_400), hours: 1.5))      // entry's filter
        #expect(e.hoursByFilter.map { $0.filter } == [.d1, .uvIRCut])
        #expect(e.hoursByFilter.map { $0.logged } == [1.5, 2])
        e.setGoal(6, for: .d1)
        e.setGoal(3, for: .irPass)
        #expect(e.hoursByFilter.map { $0.filter } == [.d1, .irPass])
        #expect(e.hoursByFilter.map { $0.goal } == [6, 3])

        #expect(WidgetFeed.FilterHours(filter: "D1", logged: 3.5, goal: 6).text == "D1 3.5 of 6 hours")
        #expect(WidgetFeed.FilterHours(filter: "UV/IR cut", logged: 2.25, goal: nil).text == "UV/IR cut 2.25 hours")
        #expect(WidgetFeed.FilterHours(filter: "IR pass", logged: 0, goal: 2.5).text == "IR pass 0 of 2.5 hours")
        // Old feeds without per-filter hours still decode.
        let block = WidgetFeed.FeedBlock(name: "A", filter: "D1", start: nil, end: nil, loggedHours: 1, goalHours: 2,
                                         dropped: nil, filterHours: [.init(filter: "D1", logged: 1, goal: 2)])
        let data = try JSONEncoder().encode(block)
        var json = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        json["filterHours"] = nil
        let old = try JSONDecoder().decode(WidgetFeed.FeedBlock.self, from: JSONSerialization.data(withJSONObject: json))
        #expect(old.filterHours == nil && old.name == "A")
        #expect(try JSONDecoder().decode(WidgetFeed.FeedBlock.self, from: data) == block)
    }
}
