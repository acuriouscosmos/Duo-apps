import Foundation
import Testing
@testable import PlannerCore

/// Code audit C18: the night helpers that lived in the app model ("tonight", the log label, the default plan name),
/// around the end of the night, noon and both clock changes. (`logNight` and the night steps are in RecordTests.)
@Suite struct NightMathTests {
    static let eastern = TimeZone(identifier: "America/New_York")!

    static func at(_ iso: String) -> Date {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f.date(from: iso)!
    }

    /// The dark window ends at 5:30 AM local on the morning after the given noon.
    static func endOfNight(_ noon: Date) -> Date {
        let next = NightMath.noon(noon, addingNights: 1, timeZone: eastern)
        return next.addingTimeInterval(-(6 * 3600 + 30 * 60))
    }

    @Test func tonightMovesOnWhenTheDarkWindowEnds() {
        let dec20 = Self.at("2026-12-20T12:00:00-05:00"), dec21 = Self.at("2026-12-21T12:00:00-05:00")
        func tonight(_ iso: String) -> Date {
            NightMath.tonight(now: Self.at(iso), timeZone: Self.eastern, endOfNight: Self.endOfNight)
        }
        #expect(tonight("2026-12-20T15:00:00-05:00") == dec20)      // afternoon
        #expect(tonight("2026-12-20T23:59:00-05:00") == dec20)      // late evening
        #expect(tonight("2026-12-21T00:30:00-05:00") == dec20)      // after midnight: still last night
        #expect(tonight("2026-12-21T05:29:00-05:00") == dec20)      // a minute of darkness left
        #expect(tonight("2026-12-21T05:30:00-05:00") == dec21)      // the coming night
        #expect(tonight("2026-12-21T06:31:00-05:00") == dec21)      // up before sunrise
        #expect(tonight("2026-12-21T11:59:00-05:00") == dec21)
        #expect(tonight("2026-12-21T12:00:00-05:00") == dec21)
    }

    @Test func tonightHoldsAcrossBothClockChanges() {
        func tonight(_ iso: String) -> Date {
            NightMath.tonight(now: Self.at(iso), timeZone: Self.eastern, endOfNight: Self.endOfNight)
        }
        // Spring forward, 8 March 2026 (2 AM becomes 3 AM): 1:30 AM EST and 3:30 AM EDT are both the night of the 7th.
        let mar7 = Self.at("2026-03-07T12:00:00-05:00"), mar8 = Self.at("2026-03-08T12:00:00-04:00")
        #expect(tonight("2026-03-08T01:30:00-05:00") == mar7)
        #expect(tonight("2026-03-08T03:30:00-04:00") == mar7)
        #expect(tonight("2026-03-08T09:00:00-04:00") == mar8)
        #expect(NightMath.noon(mar7, addingNights: 1, timeZone: Self.eastern) == mar8)   // 23 hours on
        // Fall back, 1 November 2026 (2 AM becomes 1 AM): both 1:30 AMs are the night of 31 October.
        let oct31 = Self.at("2026-10-31T12:00:00-04:00"), nov1 = Self.at("2026-11-01T12:00:00-05:00")
        #expect(tonight("2026-11-01T01:30:00-04:00") == oct31)
        #expect(tonight("2026-11-01T01:30:00-05:00") == oct31)
        #expect(tonight("2026-11-01T08:00:00-05:00") == nov1)
        #expect(NightMath.noon(oct31, addingNights: 1, timeZone: Self.eastern) == nov1)  // 25 hours on
    }

    @Test func theLogLabelSaysLastNightOnlyBetweenSunriseAndNoon() {
        func label(_ iso: String) -> String {
            let now = Self.at(iso)
            let tonight = NightMath.tonight(now: now, timeZone: Self.eastern, endOfNight: Self.endOfNight)
            return NightMath.logNightLabel(now: now, timeZone: Self.eastern, tonight: tonight)
        }
        #expect(label("2026-12-20T21:00:00-05:00") == "Tonight")
        #expect(label("2026-12-21T03:00:00-05:00") == "Tonight")      // still dark: logging and tonight agree
        #expect(label("2026-12-21T06:31:00-05:00") == "Last night")   // before sunrise too
        #expect(label("2026-12-21T08:00:00-05:00") == "Last night")   // tonight moved on, logging hasn't
        #expect(label("2026-12-21T11:59:00-05:00") == "Last night")
        #expect(label("2026-12-21T12:00:00-05:00") == "Tonight")
    }

    /// The morning of Jake's report (Christmas 2026, 6:31 AM at home): the app and the widget both show the coming
    /// night, at either darkness limit, and hours logged then still go to the night before.
    @Test func theAppAndTheWidgetMoveOnTogether() throws {
        let eve = Self.at("2026-12-24T12:00:00-05:00"), christmas = Self.at("2026-12-25T12:00:00-05:00")
        let now = Self.at("2026-12-25T06:31:00-05:00")
        for limit in DarknessLimit.allCases {
            let c = NightContext(site: .home, day: eve, limit: limit)
            let end = try #require(c.times.end(limit: limit))
            #expect(end == c.darkEnd)
            #expect(end < now && now < c.times.sunrise!)
            var feed = WidgetFeed.make(context: c, forecast: nil, now: eve, activeRigID: "FRA400", rigs: [])
            let next = WidgetFeed.make(context: NightContext(site: .home, day: christmas, limit: limit), forecast: nil,
                                       now: eve, activeRigID: "FRA400", rigs: [])
            feed.nextNights = [next]
            for (moment, night) in [(end - 1, eve), (end, christmas), (now, christmas)] {
                #expect(NightMath.tonight(now: moment, timeZone: Self.eastern) { _ in end } == night)
                #expect(feed.night(at: moment).sunset == (night == eve ? feed.sunset : next.sunset))
                #expect(NightMath.logNight(now: moment, timeZone: Self.eastern) == eve)
            }
            // The widget has an entry at the very moment.
            #expect(feed.entryDates(from: end - 1000).contains(end))
        }
    }

    @Test func aNightThatNeverGetsDarkEndsAtSunrise() throws {
        // Edinburgh at midsummer: no astronomical darkness.
        let london = TimeZone(identifier: "Europe/London")!
        let n = Twilight.night(of: Self.at("2026-06-21T12:00:00+01:00"),
                               observer: Observer(latitude: 55.95, longitude: -3.19, elevation: 0), timeZone: london)
        #expect(n.astronomicalDawn == nil)
        #expect(n.end(limit: .astronomical) == n.sunrise)
        #expect(n.sunrise != nil)
    }

    @Test func theDefaultPlanNameIsTheFirstNightsDateAtTheSite() {
        #expect(NightMath.planName(firstNight: Self.at("2026-12-21T12:00:00-05:00"), timeZone: Self.eastern)
            == "Plan from December 21")
        // The site's date, not UTC's or the phone's: noon in Sydney on 1 January is still 31 December in UTC.
        let sydney = TimeZone(identifier: "Australia/Sydney")!
        #expect(NightMath.planName(firstNight: Self.at("2027-01-01T12:00:00+11:00"), timeZone: sydney) == "Plan from January 1")
    }
}
