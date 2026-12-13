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

    @Test func entriesEveryHalfHourUntilSunrise() {
        let now = Date(timeIntervalSince1970: 1_797_000_000)
        let feed = WidgetFeed.sample(now: now)
        let dates = feed.entryDates(from: now)
        #expect(dates.first == now)
        #expect(zip(dates, dates.dropFirst()).allSatisfy { $1.timeIntervalSince($0) == 1800 })
        #expect(dates.last! < feed.sunrise!)
        #expect(feed.cloudStrip(from: now).count == 12)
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
        #expect(VerdictLevel.go.differs(from: .marginal) && !VerdictLevel.go.differs(from: .go)
                && !VerdictLevel.go.differs(from: nil))
    }
}
