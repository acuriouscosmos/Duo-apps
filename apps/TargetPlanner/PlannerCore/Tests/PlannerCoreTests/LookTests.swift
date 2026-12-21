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

/// Aesthetics audit B3: the row's "Limited by …" note and the score ring's band.
@Suite struct ScoreNotesTests {
    private func row(t: Double = 1, f: Double = 1, c: Double = 1, s: Double = 1, hidden: HiddenReason? = nil,
                     sky: Double = 20, darkSky: Double = 20) -> ScoredTarget {
        let track = TrackSummary(targetIndex: 0, usableMinutes: 300, upMinutes: 300, skyMu: sky, skyMuNoMoon: darkSky,
                                 transmission: 1, seeing: nil, moonSeparation: nil, maxAltitude: 70, transit: nil)
        let score = 100 * pow(t, 0.35) * pow(f, 0.25) * pow(c, 0.30) * pow(s, 0.10)
        return ScoredTarget(target: ScorerFactorTests.m51, track: track, score: score, t: t, f: f, c: c, s: s, h: 0,
                            fill: 0.5, mosaic: false, filter: nil, cleanHours: nil, cleanByFilter: [:], hidden: hidden,
                            reason: "")
    }

    @Test func aPerfectRowHasNoNote() {
        #expect(row().limitingFactor == nil && row().limitNote == nil)
        // Small losses everywhere: nothing worth a note.
        #expect(row(t: 0.9, f: 0.9, c: 0.9, s: 0.9).limitingFactor == nil)
    }

    @Test func oneWeakFactorIsNamed() {
        #expect(row(t: 0.3).limitNote == "Limited by a short window")
        #expect(row(f: 0.2).limitNote == "Limited by framing")
        #expect(row(c: 0.2).limitNote == "Limited by brightness")
        #expect(row(c: 0.2, sky: 18.2, darkSky: 20).limitNote == "Limited by moonlight")
        // Seeing weighs a tenth: it has to be very poor to cost a tenth of the score.
        #expect(row(s: 0.3).limitNote == "Limited by seeing")
        #expect(row(s: 0.6).limitNote == nil)
    }

    @Test func twoWeakFactorsAreNotBlamedOnOne() {
        #expect(row(t: 0.4, c: 0.4).limitingFactor == nil)
        // Time clearly worse than brightness: time is named.
        #expect(row(t: 0.1, c: 0.7).limitingFactor == .time)
    }

    @Test func hiddenRowsCarryTheirOwnReason() {
        #expect(row(t: 0.1, hidden: .shortWindow).limitingFactor == nil)
    }

    @Test func lossesMultiplyBackToTheScore() {
        let r = row(t: 0.5, f: 0.8, c: 0.3, s: 0.9)
        let kept = ScoreFactor.allCases.reduce(1.0) { $0 * (1 - r.loss(to: $1)) }
        #expect(abs(kept * 100 - r.score) < 1e-9)
        #expect(abs(ScoreFactor.allCases.reduce(0) { $0 + $1.weight } - 1) < 1e-12)
    }

    @Test func bandsMatchTheFactorBars() {
        #expect(ScoreBand(fraction: 0.7) == .good && ScoreBand(fraction: 0.69) == .marginal)
        #expect(ScoreBand(fraction: 0.4) == .marginal && ScoreBand(fraction: 0.39) == .poor)
        #expect(row().band == .good && row(t: 0.1, c: 0.1).band == .poor)
    }
}
