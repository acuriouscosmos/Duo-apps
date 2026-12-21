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
                     sky: Double = 20, darkSky: Double = 20, usable: Double = 300) -> ScoredTarget {
        let track = TrackSummary(targetIndex: 0, usableMinutes: usable, upMinutes: 300, skyMu: sky, skyMuNoMoon: darkSky,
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
        // Up for five hours but cloud leaves one: the window is not what is short.
        #expect(row(t: 0.3, usable: 60).limitNote == "Limited by cloud")
        #expect(row(t: 0.3, usable: 200).limitNote == "Limited by a short window")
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

/// Aesthetics audit E1: the verdict card's tiles and Moon glyph.
@Suite struct NightTilesTests {
    private let start = Date(timeIntervalSince1970: 1_798_000_000 - 1_798_000_000.truncatingRemainder(dividingBy: 3600))

    private func forecast(cloud: [Double?], seeing: [Double?], wind: [Double?]) -> Forecast {
        Forecast(utcStart: start, series: [ForecastField.cloudCover.rawValue: cloud, ForecastField.seeing.rawValue: seeing,
                                           ForecastField.windSpeed.rawValue: wind])
    }

    @Test func meansAndTheStrongestWindOverTheDarkHours() {
        let f = forecast(cloud: [90, 10, 20, 30, 90], seeing: [1, 3, 0, 4, 1], wind: [9, 2, 5, 3, 9])
        // Dark from hour 1 to hour 4: hours 1, 2 and 3 count.
        let dark = TimeWindow(start: start.addingTimeInterval(3600), end: start.addingTimeInterval(4 * 3600))
        let tiles = NightTiles.make(forecast: f, dark: dark)
        #expect(tiles.hours == 3)
        #expect(tiles.cloud == 20)
        // A seeing of 0 means "none forecast" (heavy cloud) and is left out of the mean.
        #expect(tiles.seeing == 3.5)
        #expect(tiles.wind == 5)
        #expect(tiles.cloudText == "20%" && tiles.seeingText == "Good" && tiles.windText == "11 miles per hour")
    }

    @Test func partHoursAtTheEdgesCount() {
        let f = forecast(cloud: [0, 100, 0], seeing: [nil, nil, nil], wind: [nil, nil, nil])
        let dark = TimeWindow(start: start.addingTimeInterval(1800), end: start.addingTimeInterval(5400))
        let tiles = NightTiles.make(forecast: f, dark: dark)
        #expect(tiles.hours == 2 && tiles.cloud == 50 && tiles.seeing == nil && tiles.wind == nil)
        #expect(tiles.seeingText == nil && tiles.windText == nil)
    }

    @Test func outsideTheForecastIsEmpty() {
        let f = forecast(cloud: [10, 10], seeing: [3, 3], wind: [1, 1])
        let late = TimeWindow(start: start.addingTimeInterval(10 * 3600), end: start.addingTimeInterval(12 * 3600))
        #expect(NightTiles.make(forecast: f, dark: late) == NightTiles())
        let early = TimeWindow(start: start.addingTimeInterval(-5 * 3600), end: start.addingTimeInterval(-3600))
        #expect(NightTiles.make(forecast: f, dark: early) == NightTiles())
        let backwards = TimeWindow(start: start.addingTimeInterval(3600), end: start)
        #expect(NightTiles.make(forecast: f, dark: backwards) == NightTiles())
    }

    @Test func seeingWords() {
        let words = [1.0, 2, 3, 4, 5].map { NightTiles(seeing: $0).seeingText }
        #expect(words == ["Poor", "Below average", "Average", "Good", "Excellent"])
    }

    @Test func moonPhaseNames() {
        #expect(MoonPhaseName(illumination: 0.01, waxing: true) == .new)
        #expect(MoonPhaseName(illumination: 0.2, waxing: true) == .waxingCrescent)
        #expect(MoonPhaseName(illumination: 0.2, waxing: false) == .waningCrescent)
        #expect(MoonPhaseName(illumination: 0.5, waxing: true) == .firstQuarter)
        #expect(MoonPhaseName(illumination: 0.5, waxing: false) == .lastQuarter)
        #expect(MoonPhaseName(illumination: 0.8, waxing: false) == .waningGibbous)
        #expect(MoonPhaseName(illumination: 0.99, waxing: true) == .full)
        #expect(Set(MoonPhaseName.allCases.map(\.symbol)).count == 8)
        // Full Moon 24 December 2026, new Moon 9 December 2026 (USNO): waxing in between.
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(identifier: "UTC")!
        func day(_ d: Int) -> Date { utc.date(from: DateComponents(year: 2026, month: 12, day: d, hour: 3))! }
        #expect(MoonPhaseName(at: day(24)) == .full)
        #expect(MoonPhaseName(at: day(9)) == .new)
        #expect(MoonPhaseName(at: day(13)) == .waxingCrescent)
        #expect(MoonPhaseName(at: day(20)) == .waxingGibbous)
        #expect(MoonPhaseName(at: day(28)) == .waningGibbous)
    }
}

/// The darkness strip's Moon-up stretches.
@Suite struct MoonUpWindowsTests {
    private let sunset = Date(timeIntervalSince1970: 1_798_000_000)
    private var sunrise: Date { sunset.addingTimeInterval(14 * 3600) }
    private func at(_ hours: Double) -> Date { sunset.addingTimeInterval(hours * 3600) }
    private func night(rise: Double?, set: Double?, up: Bool) -> MoonNight {
        MoonNight(rise: rise.map(at), set: set.map(at), upAtSunset: up, moonless: [], dark: nil)
    }

    @Test func upAtSunsetUntilItSets() {
        #expect(night(rise: nil, set: 5, up: true).upWindows(sunset: sunset, sunrise: sunrise)
                == [TimeWindow(start: sunset, end: at(5))])
    }

    @Test func upAllNight() {
        #expect(night(rise: nil, set: nil, up: true).upWindows(sunset: sunset, sunrise: sunrise)
                == [TimeWindow(start: sunset, end: sunrise)])
        // A set time after sunrise is the same thing.
        #expect(night(rise: nil, set: 20, up: true).upWindows(sunset: sunset, sunrise: sunrise)
                == [TimeWindow(start: sunset, end: sunrise)])
    }

    @Test func risesDuringTheNight() {
        #expect(night(rise: 6, set: nil, up: false).upWindows(sunset: sunset, sunrise: sunrise)
                == [TimeWindow(start: at(6), end: sunrise)])
        #expect(night(rise: 2, set: 9, up: false).upWindows(sunset: sunset, sunrise: sunrise)
                == [TimeWindow(start: at(2), end: at(9))])
    }

    @Test func downAllNight() {
        #expect(night(rise: nil, set: nil, up: false).upWindows(sunset: sunset, sunrise: sunrise).isEmpty)
        #expect(night(rise: 30, set: nil, up: false).upWindows(sunset: sunset, sunrise: sunrise).isEmpty)
        #expect(night(rise: 2, set: nil, up: false).upWindows(sunset: sunrise, sunrise: sunset).isEmpty)
    }
}

@Suite struct MethodNoteTests {
    @Test func sentencesBecomeParagraphs() {
        let note = "Rayleighs. Survey values are measured; \"about\" marks an estimate. Survey: narrowband (DR0.2, about 10″); oxygen is calibrated to about ±30%."
        let p = MethodNote.paragraphs(note)
        #expect(p == ["Rayleighs.", "Survey values are measured; \"about\" marks an estimate.",
                      "Survey: narrowband (DR0.2, about 10″); oxygen is calibrated to about ±30%."])
    }

    @Test func numbersAndOneSentenceStayWhole() {
        #expect(MethodNote.paragraphs("Sulfur-rich: 0.35 or more, with at least 3 rayleighs.") == ["Sulfur-rich: 0.35 or more, with at least 3 rayleighs."])
        #expect(MethodNote.paragraphs("").isEmpty)
        #expect(ScoreFactor.brightness.label == "Brightness")
    }
}
