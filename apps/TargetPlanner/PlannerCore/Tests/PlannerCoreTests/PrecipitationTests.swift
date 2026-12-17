import Foundation
import Testing
@testable import PlannerCore

/// Rain warning from the National Weather Service (Jake, 2026-12-16). Fixtures are a real api.weather.gov
/// response for the home site fetched by the nws-sample workflow (Fixtures/nws, 2026-12-16 21:13 UTC).
@Suite struct PrecipitationTests {
    static func utc(_ s: String) -> Date { ISO8601DateFormatter().date(from: s)! }

    @Test func durationsAndIntervals() throws {
        #expect(NWSDecoder.duration("PT1H") == 3600)
        #expect(NWSDecoder.duration("PT30M") == 1800)
        #expect(NWSDecoder.duration("P6DT17H") == 579_600.0)                         // 6 days 17 hours
        #expect(NWSDecoder.duration("P1D") == 86_400)
        #expect(NWSDecoder.duration("1H") == nil)
        let iv = try #require(NWSDecoder.interval("2026-12-16T21:00:00+00:00/PT2H"))
        #expect(iv.start == Self.utc("2026-12-16T21:00:00Z") && iv.seconds == 7200)
    }

    @Test func realResponseDecodes() throws {
        let grid = try NWSDecoder.gridURL(fromPoints: Fixture.data("nws/points.json"))
        #expect(grid.absoluteString == "https://api.weather.gov/gridpoints/BOX/65,74")
        let p = try NWSDecoder.forecast(fromGrid: Fixture.data("nws/grid.json"), fetchedAt: Self.utc("2026-12-16T21:14:00Z"))
        #expect(p.hours.first?.start == Self.utc("2026-12-16T15:00:00Z"))
        #expect(zip(p.hours, p.hours.dropFirst()).allSatisfy { $1.start.timeIntervalSince($0.start) == 3600 })
        let h21 = try #require(p.hour(at: Self.utc("2026-12-16T21:30:00Z")))
        #expect(h21.chance == 53 && h21.kind == "rain")
        #expect(abs((h21.amountMM ?? 0) - 0.254) < 1e-9)
        #expect(p.hour(at: Self.utc("2026-12-17T03:30:00Z"))?.chance == 8)
    }

    /// The evening of 16 Dec 2026: 53% at 4 PM EST falling below 30% by 6 PM.
    @Test func alertForTheRealNight() throws {
        let p = try NWSDecoder.forecast(fromGrid: Fixture.data("nws/grid.json"), fetchedAt: .now)
        let a = try #require(Rain.alert(p, from: Self.utc("2026-12-16T21:15:00Z"), to: Self.utc("2026-12-17T12:10:00Z")))
        #expect(a.level == .possible && a.chance == 53 && a.kind == "rain")
        #expect(a.from == Self.utc("2026-12-16T21:15:00Z"))
        #expect(a.until == Self.utc("2026-12-16T23:00:00Z"))
        let fmt = NightFormatter(timeZone: TimeZone(identifier: "America/New_York")!)
        #expect(VerdictText.rain(a, time: fmt.time) == "Chance of rain from 4:15 PM to 6:00 PM (53%)")
        // The next night is dry: no alert.
        #expect(Rain.alert(p, from: Self.utc("2026-12-17T21:15:00Z"), to: Self.utc("2026-12-18T12:10:00Z")) == nil)
    }

    @Test func likelyAndUntilSunrise() {
        let start = Self.utc("2026-12-20T22:00:00Z")
        let chances: [Double] = [10, 40, 70, 80, 80, 80]
        let p = PrecipForecast(fetchedAt: start, hours: chances.enumerated().map { i, c in
            .init(start: start.addingTimeInterval(Double(i) * 3600), chance: c, amountMM: nil, kind: i > 2 ? "snow" : nil)
        })
        let a = Rain.alert(p, from: start, to: start.addingTimeInterval(6 * 3600))
        #expect(a?.level == .likely && a?.chance == 80 && a?.until == nil && a?.kind == "snow")
        #expect(a?.from == start.addingTimeInterval(3600))
        let words = VerdictText.rain(a!, time: { _ in "6:00 PM" })
        #expect(words == "Snow likely from 6:00 PM (80% chance)")
        // No precipitation forecast at all: no alert, and the verdict carries none.
        #expect(Rain.alert(nil, from: start, to: start) == nil)
    }
}

/// Jake, 2026-12-16: tonight's best plan put a target in a rainy hour. Rain hours count as clouded out for
/// planning, and shown blocks start and end on usable steps.
@Suite struct PlanAroundRainTests {
    @Test func rainyStepsAreCloudedOut() throws {
        let p = try NWSDecoder.forecast(fromGrid: Fixture.data("nws/grid.json"), fetchedAt: .now)
        let noon = PrecipitationTests.utc("2026-12-16T17:00:00Z")
        let dry = NightContext(site: .home, day: noon, limit: .nautical)
        let wet = NightContext(site: .home, day: noon, limit: .nautical, precipitation: p)
        #expect(dry.steps == wet.steps && !wet.steps.isEmpty)
        let rainEnds = PrecipitationTests.utc("2026-12-16T23:00:00Z")     // 46% until 23:00Z, then 19%
        #expect(wet.steps.first! < rainEnds)
        for (i, step) in wet.steps.enumerated() {
            #expect(dry.cloudWeight[i] == 1)
            #expect(wet.cloudWeight[i] == (step < rainEnds ? 0 : 1))
        }
    }

    @Test func blocksStartWhenTheSkyClears() throws {
        // Clouded out for the first 40 steps; A is up all night, B from step 60.
        let cloud = (0..<120).map { $0 < 40 ? 0.0 : 1.0 }
        let a = PlanTrack(targetID: "A", value: cloud, usable: cloud)
        let bUp = (0..<120).map { $0 >= 60 ? 1.0 : 0.0 }
        let b = PlanTrack(targetID: "B", value: bUp, usable: bUp)
        let config = PlannerConfig(meridianFlip: false)
        let built = try #require(Planner.build(tracks: [a, b], config: config).first)
        #expect(built.blocks.allSatisfy { $0.start >= 40 })
        #expect(built.blocks.first?.start == 40)
        let kept = try #require(Planner.retime(order: [0, 1], tracks: [a, b], config: config).option)
        #expect(kept.blocks[0].start == 40 && kept.blocks[0].end <= kept.blocks[1].start)
        #expect(kept.blocks[1].end == 120)
        // A block with no usable step at all is left alone.
        let none = PlanOption(order: [0], blocks: [PlanBlock(track: 0, start: 0, end: 20, value: 0)], value: 0)
        #expect(Planner.trimmed(none, tracks: [a]).blocks[0].start == 0)
    }
}

/// Jake, 2026-12-17: plans started at 8 PM while the card said "Clear from 11 PM". Plans now use only the
/// steps the verdict calls clear.
@Suite struct PlanOnlyWhenClearTests {
    @Test func planStepsAreClearSteps() throws {
        let f = try ForecastDecoder.decode(Fixture.data("forecast/v2-real-2026-12-13.json"))
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "America/New_York")!
        let c = NightContext(site: .home, day: cal.date(from: DateComponents(year: 2026, month: 12, day: 13, hour: 12))!,
                             forecast: f)
        let vega = Target(id: "M57", kind: .pn, raDeg: 283.4, decDeg: 33.0, majArcmin: 1.4, haR: 500)
        let deneb = Target(id: "NGC7000", kind: .emission, raDeg: 314.7, decDeg: 44.3, majArcmin: 120, haR: 100)
        let loose = NightTracks.planTracks(for: [vega, deneb], in: c)
        let strict = NightTracks.planTracks(for: [vega, deneb], in: c, clearCloud: 20)
        for (l, s) in zip(loose, strict) {
            for i in c.steps.indices {
                if s.usable[i] > 0 { #expect((c.cloudCover[i] ?? 0) <= 20) }
                if (c.cloudCover[i] ?? 0) <= 20 { #expect(s.usable[i] == l.usable[i]) }
            }
        }
        // Built blocks start on a clear step.
        for o in Planner.build(tracks: strict, config: PlannerConfig()) {
            for b in o.blocks where strict[b.track].usable[b.start] > 0 {
                #expect((c.cloudCover[b.start] ?? 0) <= 20)
            }
        }
    }
}
