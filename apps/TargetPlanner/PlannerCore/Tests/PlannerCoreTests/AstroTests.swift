import Foundation
import Testing
@testable import PlannerCore

/// Meeus worked examples (Astronomical Algorithms, 2nd ed.). Examples are given in TT,
/// so the UT Julian date is shifted back by ΔT.
@Suite struct MeeusExampleTests {
    private func tt(_ jd: Double) -> AstroTime { AstroTime(jdUT: jd - AstroTime.deltaT / 86_400) }

    @Test func greenwichSiderealTime() {   // Ex. 12.a, 1987 Apr 10 0h UT
        #expect(abs(AstroTime(jdUT: 2_446_895.5).gmst - 197.693195) < 1e-5)
    }

    @Test func sunPosition() {             // Ex. 25.a, 1992 Oct 13 0h TD
        let sun = Sun.position(tt(2_448_908.5)).equatorial
        #expect(abs(sun.ra - 198.38083) < 5e-4)
        #expect(abs(sun.dec - -7.78507) < 5e-4)
    }

    @Test func moonPosition() {            // Ex. 47.a, 1992 Apr 12 0h TD
        let e = Moon.ecliptic(tt(2_448_724.5))
        #expect(abs(e.lambda - 133.162655) < 1e-3)
        #expect(abs(e.beta - -3.229126) < 1e-3)
        #expect(abs(e.distance - 368_409.7) < 1)
    }

    @Test func moonIllumination() {        // Ex. 48.a
        #expect(abs(Moon.illumination(tt(2_448_724.5)).fraction - 0.6786) < 5e-4)
    }

    @Test func precession() {              // Ex. 21.b position, precessed from J2000
        let p = Precession.fromJ2000(Equatorial(ra: 41.054063, dec: 49.227750), to: tt(2_462_088.69))
        #expect(abs(p.ra - 41.547214) < 1e-4)
        #expect(abs(p.dec - 49.348483) < 1e-4)
    }
}

/// 40 instants through 2026 against astropy (builtin ephemeris, topocentric, no refraction).
@Suite struct AstropyComparisonTests {
    struct File: Decodable {
        struct Sample: Decodable {
            let unix: Double
            let sun: [Double]
            let moon: [Double]
            let targets: [String: [Double]]
        }
        let targetsJ2000: [String: [Double]]
        let samples: [Sample]
    }

    private let observer = Observer(latitude: 41.81, longitude: -71.37, elevation: 15)

    private func sep(_ h: Horizontal, _ ref: [Double]) -> Double {
        AstroMath.separation(lon1: h.az, lat1: h.alt, lon2: ref[1], lat2: ref[0])
    }

    @Test func sunMoonAndTargetsMatch() throws {
        let file = try JSONDecoder().decode(File.self, from: Fixture.data("astropy-altaz.json"))
        var worst = (sun: 0.0, moon: 0.0, target: 0.0)
        for s in file.samples {
            let time = AstroTime(Date(timeIntervalSince1970: s.unix))
            let sun = HorizonMath.horizontal(Sun.position(time).equatorial, time: time, observer: observer)
            worst.sun = max(worst.sun, sep(sun, s.sun))

            let moon = Moon.position(time)
            var mh = HorizonMath.horizontal(moon.equatorial, time: time, observer: observer)
            mh.alt = HorizonMath.moonTopocentricAltitude(geocentric: mh.alt, distanceKm: moon.distanceKm)
            worst.moon = max(worst.moon, sep(mh, s.moon))

            for (name, j2000) in file.targetsJ2000 {
                let p = Precession.fromJ2000(Equatorial(ra: j2000[0], dec: j2000[1]), to: time)
                let h = HorizonMath.horizontal(p, time: time, observer: observer)
                worst.target = max(worst.target, sep(h, try #require(s.targets[name])))
            }
        }
        #expect(worst.sun < 0.02, "sun off by \(worst.sun)°")
        #expect(worst.moon < 0.05, "moon off by \(worst.moon)°")
        #expect(worst.target < 0.015, "target off by \(worst.target)°")
    }
}

/// Spec acceptance: East Providence on 2026-12-21 within 2 minutes of USNO; illumination within 1%.
@Suite struct USNOTests {
    private let observer = Observer(latitude: 41.81, longitude: -71.37, elevation: 15)
    private let est = TimeZone(identifier: "America/New_York")!

    private func localMinutes(_ date: Date?) throws -> Int {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = est
        let c = cal.dateComponents([.hour, .minute, .second], from: try #require(date))
        return c.hour! * 60 + c.minute! + (c.second! >= 30 ? 1 : 0)
    }

    private func dec21() -> Date {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = est
        return cal.date(from: DateComponents(year: 2026, month: 12, day: 21, hour: 12))!
    }

    @Test func nightOfDecember21() throws {
        let n = Twilight.night(of: dec21(), observer: observer, timeZone: est)
        let checks: [(String, Date?, String, Int, Int)] = [
            ("sunset", n.sunset, "year-task0.txt", 21, 1),
            ("nautical dusk", n.nauticalDusk, "year-task3.txt", 21, 1),
            ("astronomical dusk", n.astronomicalDusk, "year-task4.txt", 21, 1),
            ("astronomical dawn", n.astronomicalDawn, "year-task4.txt", 22, 0),
            ("nautical dawn", n.nauticalDawn, "year-task3.txt", 22, 0),
            ("sunrise", n.sunrise, "year-task0.txt", 22, 0),
        ]
        for (name, date, table, day, kind) in checks {
            let usno = try #require(try Fixture.usnoTable(table, day: day, month: 12, kind: kind))
            let mine = try localMinutes(date)
            #expect(abs(mine - usno) <= 2, "\(name): \(mine) min vs USNO \(usno) min")
        }
    }

    @Test func moonIlluminationAtLocalNoon() throws {
        // USNO's one-day "fracillum" (92%) matches the value at 12:00 local time.
        struct OneDay: Decodable {
            struct Props: Decodable { struct D: Decodable { let fracillum: String }; let data: D }
            let properties: Props
        }
        let usno = try JSONDecoder().decode(OneDay.self, from: Fixture.data("usno/oneday.json"))
        let percent = try #require(Double(usno.properties.data.fracillum.replacingOccurrences(of: "%", with: "")))
        let mine = Moon.illumination(AstroTime(dec21())).fraction * 100
        #expect(abs(mine - percent) <= 1, "illumination \(mine)% vs USNO \(percent)%")
    }

    @Test func fullMoonTiming() throws {
        // USNO: full Moon 2026-12-24 01:28 UT. Moon and Sun longitudes differ by 180° then.
        let t = AstroTime(ISO8601DateFormatter().date(from: "2026-12-24T01:28:00Z")!)
        let nut = Nutation(t: t.t)
        let diff = AstroMath.norm360(Moon.ecliptic(t).lambda + nut.dPsi - Sun.position(t).longitude)
        #expect(abs(diff - 180) < 0.05, "elongation \(diff)°")
    }
}

@Suite struct SkyTests {
    @Test func moonSkyTableFromSpec() throws {
        // Spec, Astronomy engine: Bortle 7 sky 18.7, Moon at 50° altitude, target at 40°.
        let rows: [(illum: Double, sep: Double, moon: Double, total: Double)] = [
            (0.25, 90, 22.4, 18.7), (0.50, 60, 20.7, 18.5), (0.90, 60, 19.1, 18.1), (0.90, 30, 18.4, 17.8),
        ]
        for r in rows {
            let phase = AstroMath.acosd(2 * r.illum - 1)
            let moon = try #require(SkyBrightness.moonlight(phaseAngle: phase, separation: r.sep,
                                                            moonAltitude: 50, targetAltitude: 40))
            #expect(abs(moon - r.moon) < 0.06, "moon-only \(moon) vs \(r.moon)")
            #expect(abs(SkyBrightness.combine(18.7, moon) - r.total) < 0.06)
        }
    }

    @Test func moonDownAddsNothing() {
        #expect(SkyBrightness.moonlight(phaseAngle: 0, separation: 60, moonAltitude: -5, targetAltitude: 40) == nil)
        #expect(abs(SkyBrightness.combine(18.7, nil) - 18.7) < 1e-9)
    }

    @Test func airmassAndRefraction() {
        #expect(abs(HorizonMath.airmass(apparentAltitude: 90) - 1.0) < 0.001)
        #expect(abs(HorizonMath.airmass(apparentAltitude: 30) - 1.994) < 0.005)
        #expect(HorizonMath.airmass(apparentAltitude: -1) == .infinity)
        #expect(abs(HorizonMath.refraction(trueAltitude: 0) - 0.483) < 0.01)
    }

    @Test func bortleMapping() {
        #expect(SkyBrightness.zenith(bortle: 7) == 18.7)
        #expect(SkyBrightness.atAirmass(zenith: 18.7, airmass: 1) == 18.7)
    }
}
