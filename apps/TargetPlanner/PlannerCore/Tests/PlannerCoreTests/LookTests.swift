import Foundation
import Testing
@testable import PlannerCore

/// Small wording and parsing helpers behind the aesthetics audit's detail fixes (F1).
@Suite struct LookTests {
    @Test func forecastRunTextBecomesATime() {
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(identifier: "UTC")!
        let run = Forecast.runDate("2026121312")
        #expect(run == utc.date(from: DateComponents(year: 2026, month: 12, day: 13, hour: 12)))
        // 12:00 UTC is 7 AM in East Providence in December.
        let est = TimeZone(identifier: "America/New_York")!
        #expect(run.map { DateLabels.string($0, format: "EEE h a", timeZone: est, posix: true) } == "Sun 7 AM")
        for bad in ["", "20261213", "202612131200", "2026121324", "2026133112", "2026023012", "20261213ab", "２０２６１２１３１２"] {
            #expect(Forecast.runDate(bad) == nil, "\(bad)")
        }
    }

    @Test func tomorrowLineDoesNotSayTonight() {
        for reason in [DropReason.notUp, .tooShort, .goalMet] {
            #expect(!reason.tomorrowLabel.localizedCaseInsensitiveContains("tonight"))
            #expect(reason.tomorrowLabel.first?.isLowercase == true)
        }
        #expect(DropReason.notUp.tomorrowLabel == "not usable")
    }

    @Test func fieldChipsAreShort() {
        for p in [FieldPlacement.whole, .partly, .withinTarget, .around, .outside] {
            #expect(p.chip.count <= 20 && !p.chip.isEmpty)
        }
        #expect(FieldPlacement.whole.chip == "In frame" && FieldPlacement.outside.chip == "Outside the frame")
    }
}
