import Foundation
import Testing
@testable import PlannerCore

/// Audit package 6 (F2): the season view against astropy (Fixtures/astropy-season.json, made by the script in
/// apps/TargetPlanner/NOTES.md "Audit packages 5 and 6": 365 nights from 2026-12-20, East Providence, flat 30°).
@Suite struct SeasonTests {
    struct File: Decodable {
        struct Target: Decodable {
            let ra: Double
            let dec: Double
            let upHours: [Double]
            let moonlessHours: [Double]
        }
        let observer: [String: Double]
        let timeZone: String
        let horizon: Double
        let firstNightNoonUnix: Double
        let nights: Int
        let darkHours: [Double]
        let targets: [String: Target]
    }

    static let file: File = try! JSONDecoder().decode(File.self, from: Fixture.data("astropy-season.json"))
    static let site = Site(name: "Test", observer: Observer(latitude: file.observer["latitude"]!,
                                                            longitude: file.observer["longitude"]!,
                                                            elevation: file.observer["elevation"]!),
                           bortle: 7, horizon: .flat(file.horizon), timeZoneID: file.timeZone)
    static let sky = SeasonSky(site: site, limit: .astronomical,
                               firstNight: Date(timeIntervalSince1970: file.firstNightNoonUnix), nights: file.nights)

    @Test func darkWindowsMatchAstropy() {
        let f = Self.file
        #expect(Self.sky.nights.count == f.nights)
        // One 10-minute step either way when the Sun sits on the limit at a step's middle.
        let worst = zip(Self.sky.nights, f.darkHours).map { abs($0.darkHours - $1) }.max() ?? 0
        #expect(worst <= 1.0 / 6 + 0.001, "dark hours off by \(worst)")
        #expect(abs(Self.sky.nights[0].noon.timeIntervalSince1970 - f.firstNightNoonUnix) < 1)
    }

    @Test func nightlyHoursMatchAstropy() {
        for (name, ref) in Self.file.targets {
            let s = Season(ra: ref.ra, dec: ref.dec, sky: Self.sky)
            let up = zip(s.nights, ref.upHours).map { abs($0.upHours - $1) }
            let moonless = zip(s.nights, ref.moonlessHours).map { abs($0.moonlessHours - $1) }
            // Same sampling (the fixture is rounded to 0.001 h), so only steps right at a threshold may differ: at most
            // one step, on few nights.
            #expect((up.max() ?? 0) <= 1.0 / 6 + 0.001, "\(name) up hours off by \(up.max() ?? 0)")
            #expect(up.filter { $0 > 0.01 }.count <= 25, "\(name): \(up.filter { $0 > 0.01 }.count) nights differ")
            #expect((moonless.max() ?? 0) <= 2.0 / 6 + 0.001, "\(name) moonless hours off by \(moonless.max() ?? 0)")
        }
    }

    /// The season-end night agrees with astropy's first night below two hours, within a night.
    @Test func seasonEndsMatchAstropy() throws {
        for (name, ref) in Self.file.targets {
            let s = Season(ra: ref.ra, dec: ref.dec, sky: Self.sky)
            let refEnd = ref.upHours.indices.dropFirst().first { ref.upHours[$0] < SeasonSky.usableHours }
            guard ref.upHours[0] >= SeasonSky.usableHours else { continue }
            if let refEnd {
                let end = try #require(s.ends, "\(name) has no end")
                let days = end.timeIntervalSince(s.nights[refEnd].night) / 86_400
                #expect(abs(days) <= 1.01, "\(name) ends \(days) days from astropy")
            } else {
                #expect(s.status == .allYear, "\(name) should be in season all year")
            }
        }
    }

    /// The package's device check: Sh2-240 leaves in spring, a circumpolar target never does.
    @Test func spaghettiEndsInSpringCircumpolarNever() throws {
        let sh = try #require(Self.file.targets["Sh2-240"])
        let s = Season(ra: sh.ra, dec: sh.dec, sky: Self.sky)
        guard case .inSeason(let end) = s.status else { Issue.record("Sh2-240 not in season: \(s.status)"); return }
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = Self.site.timeZone
        let month = cal.component(.month, from: end)
        #expect((3...5).contains(month), "Sh2-240 season ends in month \(month)")

        let polar = try #require(Self.file.targets["NGC2276"])
        let p = Season(ra: polar.ra, dec: polar.dec, sky: Self.sky)
        #expect(p.status == .allYear)
        #expect(p.ends == nil)
        #expect(p.bestWeeks.count == 2)
    }

    /// The Crescent (NGC 6888) is just out of season in late December, so it reads "later" with a start date.
    @Test func outOfSeasonTargetHasAStart() throws {
        let c = try #require(Self.file.targets["NGC6888"])
        let s = Season(ra: c.ra, dec: c.dec, sky: Self.sky)
        guard case .later(let start, let end) = s.status else { Issue.record("status \(s.status)"); return }
        #expect(start > s.nights[0].night)
        // A morning target sits near two hours for a few nights in late March; that blip is not a season (CI
        // screenshot, run 170: "Back from 29 Mar until 30 Mar").
        #expect(end.map { $0.timeIntervalSince(start) >= Double(Season.shortestRun) * 86_400 - 3_600 } ?? true,
                "season \(start) to \(String(describing: end))")
        // The best weeks sit inside that season.
        for w in s.bestWeeks {
            let inside = s.nights[w].allSatisfy { $0.inSeason }
            #expect(inside)
        }
    }

    /// The list's fast check agrees with the full season.
    @Test func quickSeasonEndAgrees() throws {
        for (name, ref) in Self.file.targets {
            let s = Season(ra: ref.ra, dec: ref.dec, sky: Self.sky)
            let quick = Self.sky.seasonEnd(ra: ref.ra, dec: ref.dec, within: 120)
            if case .inSeason(let end) = s.status, end.timeIntervalSince(s.nights[0].night) <= 120 * 86_400 + 3_600 {
                #expect(quick == end, "\(name): quick \(String(describing: quick)) full \(end)")
            } else {
                #expect(quick == nil, "\(name): quick end \(String(describing: quick))")
            }
        }
    }

    /// Best weeks: the run with the most moonless hours, at least two weeks apart.
    @Test func bestWeeksPickTheMoonlessRuns() {
        let day = Date(timeIntervalSince1970: 1_800_000_000)
        // 60 nights, all in season; moonless hours peak around night 10 and night 40.
        let nights = (0..<60).map { k in
            let moonless = k % 30 < 7 ? 0.0 : (abs(Double(k % 30) - 13) < 4 ? 6.0 : 3.0)
            return SeasonNight(night: day.addingTimeInterval(Double(k) * 86_400), darkHours: 8, upHours: 6,
                               moonlessHours: moonless, moonIllumination: 0.5)
        }
        let s = Season(nights: nights)
        #expect(s.status == .allYear)
        #expect(s.bestWeeks.count == 2)
        #expect(s.bestWeeks.first.map { $0.lowerBound } == 10)
        #expect(s.bestWeeks.last.map { $0.lowerBound } == 40)
        #expect(s.moonlessHours(s.bestWeeks[0]) == 42)
    }

    /// Short runs between longer ones flip; runs at either end of the span stay.
    @Test func shortRunsAreSmoothed() {
        let day = Date(timeIntervalSince1970: 1_800_000_000)
        // out 10, in 2 (blip), out 3 (gap), in 20, out 3 at the end.
        let pattern = Array(repeating: false, count: 10) + [true, true] + Array(repeating: false, count: 3)
            + Array(repeating: true, count: 20) + Array(repeating: false, count: 3)
        let nights = pattern.enumerated().map { k, on in
            SeasonNight(night: day.addingTimeInterval(Double(k) * 86_400), darkHours: 8, upHours: on ? 3 : 1,
                        moonlessHours: on ? 2 : 0, moonIllumination: 0)
        }
        let flags = Season.smoothedInSeason(nights)
        #expect(flags[10] == false && flags[11] == false)      // the blip is gone
        #expect(flags[12] == false)                            // the gap after it joins the out run before
        #expect(flags[15] && flags[34])
        #expect(!flags[35] && !flags[37])                      // the short run at the end stays
        let s = Season(nights: nights)
        guard case .later(let start, let end) = s.status else { Issue.record("status \(s.status)"); return }
        #expect(start == nights[15].night && end == nights[35].night)
    }

    @Test func neverInSeason() {
        let day = Date(timeIntervalSince1970: 1_800_000_000)
        let nights = (0..<30).map { SeasonNight(night: day.addingTimeInterval(Double($0) * 86_400), darkHours: 8,
                                                upHours: 1.5, moonlessHours: 1, moonIllumination: 0) }
        let s = Season(nights: nights)
        #expect(s.status == .never)
        #expect(s.bestWeeks.isEmpty)
    }

    /// Package 6 "done when": a year for one target in under 0.3 seconds (the shared sky is built once per site and
    /// reused by every target page; it is timed and reported separately).
    @Test func yearForOneTargetIsFast() {
        let clock = ContinuousClock()
        var sky: SeasonSky?
        let skyTime = clock.measure {
            sky = SeasonSky(site: Self.site, limit: .astronomical, firstNight: Date(timeIntervalSince1970: Self.file.firstNightNoonUnix))
        }
        var season: Season?
        let targetTime = clock.measure { season = Season(ra: 85.25, dec: 28.1, sky: sky!) }
        print("Season timing: sky \(skyTime), one target \(targetTime)")
        #expect(season?.nights.count == 365)
        #expect(targetTime < .milliseconds(300), "one target took \(targetTime)")
        #expect(skyTime < .seconds(3), "sky took \(skyTime)")
    }
}
