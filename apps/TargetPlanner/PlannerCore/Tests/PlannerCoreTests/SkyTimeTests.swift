import Foundation
import Testing
@testable import PlannerCore

/// Sky map Phase G: the map's time across tonight (default, scrubber span, light) and the Moon on the map.
@Suite struct MapTimelineTests {
    let t0 = Date(timeIntervalSince1970: 1.8e9)   // a whole 15 minutes (UTC)
    var night: NightTimes {
        NightTimes(sunset: t0, nauticalDusk: t0 + 3_600, astronomicalDusk: t0 + 5_400,
                   astronomicalDawn: t0 + 30_000, nauticalDawn: t0 + 32_000, sunrise: t0 + 36_000)
    }

    @Test func spanIsSunsetToSunrise() {
        let day = MapTimeline(now: t0 - 7_200, night: night)
        #expect(day.defaultTime == t0 + 5_400)
        #expect(day.range == t0...(t0 + 36_000))
        let late = MapTimeline(now: t0 + 20_000, night: night)
        #expect(late.defaultTime == t0 + 20_000)
        #expect(late.range == t0...(t0 + 36_000))
        // No crossings at all (polar): twelve hours about now.
        let polar = MapTimeline(now: t0, night: nil)
        #expect(polar.range == (t0 - 21_600)...(t0 + 21_600))
    }

    @Test func scrubbedTimeHoldsInsideTheSpanOnly() {
        let tl = MapTimeline(now: t0 - 7_200, night: night)
        #expect(tl.resolve(nil) == t0 + 5_400)
        #expect(tl.resolve(t0 + 12_000) == t0 + 12_000)
        // Last night's scrubbed time (the span moved on in the morning) falls back to the default.
        #expect(tl.resolve(t0 - 80_000) == t0 + 5_400)
    }

    @Test func stepsSnapAndStayInside() {
        let tl = MapTimeline(now: t0 - 7_200, night: night)
        #expect(tl.stepped(t0 + 5_400, minutes: 15) == t0 + 6_300)
        #expect(tl.stepped(t0 + 5_460, minutes: -15) == t0 + 4_500)   // 1 minute past, back to the quarter before
        #expect(tl.stepped(t0 + 35_900, minutes: 15) == t0 + 36_000)
        #expect(tl.stepped(t0 + 100, minutes: -15) == t0)
        #expect(tl.time(at: 0) == t0)
        #expect(tl.time(at: 1) == t0 + 36_000)
        #expect(tl.time(at: 0.5) == t0 + 18_000)
        let odd = tl.time(at: 0.123)
        #expect(odd.timeIntervalSince1970.truncatingRemainder(dividingBy: 300) == 0)
        #expect(abs(tl.fraction(of: odd) - 0.123) < 300 / 36_000.0)
        #expect(tl.time(at: .nan) == t0)
    }

    @Test func lightAndBands() {
        let tl = MapTimeline(now: t0 - 7_200, night: night)
        #expect(tl.light(at: t0 - 60) == .day)
        #expect(tl.light(at: t0 + 60) == .twilight)
        #expect(tl.light(at: t0 + 4_000) == .astronomicalTwilight)
        #expect(tl.light(at: t0 + 20_000) == .dark)
        #expect(tl.light(at: t0 + 31_000) == .astronomicalTwilight)
        #expect(tl.light(at: t0 + 35_000) == .twilight)
        let bands = tl.bands
        #expect(bands.map(\.light) == [.twilight, .astronomicalTwilight, .dark, .astronomicalTwilight, .twilight])
        #expect(bands.first?.start == t0)
        #expect(bands.last?.end == t0 + 36_000)
        for (a, b) in zip(bands, bands.dropFirst()) { #expect(a.end == b.start) }
        // Summer at a high site: no astronomical darkness, so the twilights join in the middle.
        var white = night
        white.astronomicalDusk = nil
        white.astronomicalDawn = nil
        let w = MapTimeline(now: t0 - 7_200, night: white)
        #expect(w.defaultTime == t0 + 3_600)
        #expect(w.bands.map(\.light) == [.twilight, .astronomicalTwilight, .twilight])
    }

    /// Real crossings at the home site: the default is the evening's astronomical dusk until it passes.
    @Test func realNightAtHome() {
        let observer = Observer(latitude: 41.81, longitude: -71.37, elevation: 15)
        let tz = TimeZone(identifier: "America/New_York")!
        let day = Date(timeIntervalSince1970: 1_797_000_000)   // 2026-12-10, mid-morning ET
        let n = Twilight.night(of: day, observer: observer, timeZone: tz)
        let dusk = try! #require(n.astronomicalDusk)
        let noon = Calendar.current.date(byAdding: .hour, value: 4, to: day)!
        #expect(MapTimeline(now: noon, night: n).defaultTime == dusk)
        let later = dusk.addingTimeInterval(3_600)
        #expect(MapTimeline(now: later, night: n).defaultTime == later)
        // The Sun is about 18° down at the default.
        #expect(abs(Twilight.sunAltitude(at: dusk, observer: observer) + 18) < 0.05)
    }
}

@Suite struct MapMoonTests {
    let observer = Observer(latitude: 41.81, longitude: -71.37, elevation: 15)

    /// Topocentric altitude agrees with the planner's Moon (geocentric of date, then `moonTopocentricAltitude`).
    @Test func altitudeMatchesThePlanner() {
        var worst = 0.0
        for h in stride(from: 0.0, to: 24 * 30, by: 7.3) {
            let date = Date(timeIntervalSince1970: 1_797_000_000 + h * 3_600)
            let vp = SkyViewpoint(observer: observer, date: date)
            let m = MapMoon(viewpoint: vp)
            let time = AstroTime(date)
            let pos = Moon.position(time)
            let geo = HorizonMath.horizontal(pos.equatorial, time: time, observer: observer)
            let topo = HorizonMath.moonTopocentricAltitude(geocentric: geo.alt, distanceKm: pos.distanceKm)
            worst = max(worst, abs(m.horizontal.alt - topo))
            #expect(m.radius > 0.24 && m.radius < 0.29)
            #expect(abs(m.direction.length - 1) < 1e-12)
            // The map's own horizontal of the direction is the same altitude.
            #expect(abs(vp.horizontal(m.direction).alt - m.horizontal.alt) < 1e-9)
        }
        // Nutation and aberration are left out of the map's direction: under about 0.01°.
        #expect(worst < 0.02, "worst \(worst)°")
    }

    /// astropy 7 (get_body, AltAz with no air) from the home site: (unix time, altitude, azimuth).
    @Test func matchesAstropy() {
        let cases: [(Double, Double, Double)] = [(1_797_012_000, 21.6041, 168.1564), (1_797_735_600, 52.3978, 238.5108)]
        for (t, alt, az) in cases {
            let m = MapMoon(viewpoint: SkyViewpoint(observer: observer, date: Date(timeIntervalSince1970: t)))
            #expect(abs(m.horizontal.alt - alt) < 0.03, "\(m.horizontal.alt)")
            #expect(abs(m.horizontal.az - az) < 0.05, "\(m.horizontal.az)")
        }
    }

    /// Full and new Moon of December 2026 (full 24 Dec 01:28 UTC, new 9 Dec 00:52 UTC; astropy agrees within 2 minutes).
    @Test func phases() {
        let full = MapMoon(viewpoint: SkyViewpoint(observer: observer, date: Date(timeIntervalSince1970: 1_798_075_680)))
        #expect(full.illuminated > 0.99)
        #expect(SkyFrames.angle(full.direction, full.sunDirection) > 175)
        let new = MapMoon(viewpoint: SkyViewpoint(observer: observer, date: Date(timeIntervalSince1970: 1_796_777_520)))
        #expect(new.illuminated < 0.01)
    }

    /// The lit polygon covers the illuminated fraction of the disc, and the bright limb faces the Sun on screen.
    @Test func discAndBrightLimb() {
        for k in [0.05, 0.3, 0.5, 0.75, 0.98] {
            let disc = MoonDisc(centre: SIMD2(100, 100), radius: 20, limb: SIMD2(0.6, -0.8), illuminated: k)
            let p = disc.litPolygon(segments: 200)
            var area = 0.0
            for (a, b) in zip(p, p.dropFirst() + [p[0]]) { area += a.x * b.y - b.x * a.y }
            #expect(abs(abs(area) / 2 / (Double.pi * 400) - k) < 0.002, "k \(k)")
            // The point farthest along the limb is the limb itself.
            let far = p.max { ($0 - disc.centre).x * 0.6 - ($0 - disc.centre).y * 0.8 < ($1 - disc.centre).x * 0.6 - ($1 - disc.centre).y * 0.8 }!
            #expect(abs(((far - disc.centre) * SIMD2(0.6, -0.8)).sum() - 20) < 0.01)
        }
        // A crescent evening Moon: centre a view between Moon and Sun, both in it; the limb points at the Sun.
        for date in [Date(timeIntervalSince1970: 1_797_050_000), Date(timeIntervalSince1970: 1_797_600_000)] {
            for mode in SkyMapMode.allCases {
                let vp = SkyViewpoint(observer: observer, date: date)
                let m = MapMoon(viewpoint: vp)
                let mid = SkyFrames.equatorial((m.direction + m.sunDirection).normalized)
                var cam = SkyCamera(ra: mid.ra, dec: mid.dec, degreesPerPoint: 0.3)
                if mode == .horizon { cam = cam.converted(to: .horizon, viewpoint: vp) }
                let view = cam.view(size: SIMD2(951, 669), viewpoint: vp)
                let disc = try! #require(m.disc(in: view))
                let sun = try! #require(view.screen(of: m.sunDirection))
                let d = sun - disc.centre
                #expect((d * disc.limb).sum() / (d * d).sum().squareRoot() > 0.9)
                #expect(disc.radius >= 7)
            }
        }
    }

    @Test func offScreenMoonHasNoDisc() {
        let vp = SkyViewpoint(observer: observer, date: Date(timeIntervalSince1970: 1_797_050_000))
        let m = MapMoon(viewpoint: vp)
        let away = SkyFrames.equatorial(-m.direction)
        let view = SkyCamera(ra: away.ra, dec: away.dec, degreesPerPoint: 0.1).view(size: SIMD2(466, 678))
        #expect(m.disc(in: view) == nil)
    }
}

@Suite struct MapMoonSettingTests {
    /// The Moon switch defaults on, survives a save, and an older file without it reads as on.
    @Test func moonSwitch() throws {
        #expect(SkyMapSettings().showMoon)
        var s = SkyMapSettings()
        s.showMoon = false
        let back = try JSONDecoder().decode(SkyMapSettings.self, from: JSONEncoder().encode(s))
        #expect(!back.showMoon)
        let old = try JSONDecoder().decode(SkyMapSettings.self, from: Data(#"{"version": 2, "showStars": false}"#.utf8))
        #expect(old.showMoon)
        #expect(!old.showStars)
    }
}
