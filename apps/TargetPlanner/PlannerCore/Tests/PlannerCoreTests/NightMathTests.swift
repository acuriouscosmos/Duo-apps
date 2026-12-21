import Foundation
import Testing
@testable import PlannerCore

/// Code audit C18: the night helpers that lived in the app model ("tonight", the log label, the default plan name),
/// around sunrise, noon and both clock changes. (`logNight` and the night steps are in RecordTests.)
@Suite struct NightMathTests {
    static let eastern = TimeZone(identifier: "America/New_York")!

    static func at(_ iso: String) -> Date {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f.date(from: iso)!
    }

    /// Sunrise at 7:10 AM local on the morning after the given noon.
    static func sunrise(_ noon: Date) -> Date {
        let next = NightMath.noon(noon, addingNights: 1, timeZone: eastern)
        return next.addingTimeInterval(-(4 * 3600 + 50 * 60))
    }

    @Test func tonightMovesOnAtSunriseNotAtMidnightOrNoon() {
        let dec20 = Self.at("2026-12-20T12:00:00-05:00"), dec21 = Self.at("2026-12-21T12:00:00-05:00")
        func tonight(_ iso: String) -> Date {
            NightMath.tonight(now: Self.at(iso), timeZone: Self.eastern, sunriseEnding: Self.sunrise)
        }
        #expect(tonight("2026-12-20T15:00:00-05:00") == dec20)      // afternoon
        #expect(tonight("2026-12-20T23:59:00-05:00") == dec20)      // late evening
        #expect(tonight("2026-12-21T00:30:00-05:00") == dec20)      // after midnight: still last night
        #expect(tonight("2026-12-21T07:09:00-05:00") == dec20)      // a minute before sunrise
        #expect(tonight("2026-12-21T07:10:00-05:00") == dec21)      // sunrise: the coming night
        #expect(tonight("2026-12-21T11:59:00-05:00") == dec21)
        #expect(tonight("2026-12-21T12:00:00-05:00") == dec21)
    }

    @Test func tonightHoldsAcrossBothClockChanges() {
        func tonight(_ iso: String) -> Date {
            NightMath.tonight(now: Self.at(iso), timeZone: Self.eastern, sunriseEnding: Self.sunrise)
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
            let tonight = NightMath.tonight(now: now, timeZone: Self.eastern, sunriseEnding: Self.sunrise)
            return NightMath.logNightLabel(now: now, timeZone: Self.eastern, tonight: tonight)
        }
        #expect(label("2026-12-20T21:00:00-05:00") == "Tonight")
        #expect(label("2026-12-21T03:00:00-05:00") == "Tonight")      // before sunrise: logging and tonight agree
        #expect(label("2026-12-21T08:00:00-05:00") == "Last night")   // tonight moved on, logging hasn't
        #expect(label("2026-12-21T11:59:00-05:00") == "Last night")
        #expect(label("2026-12-21T12:00:00-05:00") == "Tonight")
    }

    @Test func theDefaultPlanNameIsTheFirstNightsDateAtTheSite() {
        #expect(NightMath.planName(firstNight: Self.at("2026-12-21T12:00:00-05:00"), timeZone: Self.eastern)
            == "Plan from December 21")
        // The site's date, not UTC's or the phone's: noon in Sydney on 1 January is still 31 December in UTC.
        let sydney = TimeZone(identifier: "Australia/Sydney")!
        #expect(NightMath.planName(firstNight: Self.at("2027-01-01T12:00:00+11:00"), timeZone: sydney) == "Plan from January 1")
    }
}
