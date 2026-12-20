import Foundation
import Testing
@testable import PlannerCore

/// Phase 5 of the integration-time work: hour ranges from the measured constants.
@Suite struct IntegrationHoursTests {
    static let home = Site.home
    static let fra = Rig.fra400

    /// Depth (1σ per 30.4" element, rayleighs) after one hour: a faint line, so the signal adds no noise.
    static func depthOneHour(_ f: ImagingFilter, _ line: EmissionLine, dec: Double = 60, moon: Double = 0) -> Double {
        let b = 0.001
        let s = IntegrationHours.snrPerHour(filter: f, line: line, brightness: b, rig: fra, site: home, declination: dec,
                                            moonNanolamberts: moon) ?? 0
        return b / s
    }

    // Phase 3: a D1 stack reaches about 8 R/√hours in hydrogen-alpha and 6.7 in oxygen under a dark sky.
    @Test func darkSkyDepthMatchesPhase3() {
        let ha = Self.depthOneHour(.d1, .hydrogen), oiii = Self.depthOneHour(.d1, .oxygen)
        #expect(ha > 7.5 && ha < 9.5, "\(ha)")
        #expect(oiii > 6.2 && oiii < 8.0, "\(oiii)")
        // D2 sulfur sees a darker sky than D1 hydrogen-alpha but has less throughput.
        let sii = Self.depthOneHour(.d2, .sulfur)
        #expect(sii > 7 && sii < 11, "\(sii)")
    }

    // Jake's own D1 sky averaged 1.37 times the moonless model, so the depth is about √1.37 = 1.17 times shallower.
    @Test func yourSkyRaisesDepth() throws {
        let dark = try #require(IntegrationHours.snrPerHour(filter: .d1, line: .hydrogen, brightness: 0.001, rig: Self.fra,
                                                             site: Self.home, declination: 60, sky: .moonDown))
        let yours = try #require(IntegrationHours.snrPerHour(filter: .d1, line: .hydrogen, brightness: 0.001, rig: Self.fra,
                                                              site: Self.home, declination: 60, sky: .likeYours))
        #expect(dark / yours > 1.12 && dark / yours < 1.18, "\(dark / yours)")
        // Moonlight in nanolamberts adds on top (a half Moon 60° away is a few hundred).
        #expect(Self.depthOneHour(.d1, .hydrogen, moon: 300) > Self.depthOneHour(.d1, .hydrogen))
    }

    // The anchors: V433 Aurigae's own field brightness and declination, at its own goal, comes back near the 41 hours
    // it took (Moon up for part of it), inside the range.
    @Test func anchorReproducesItsHours() throws {
        let h = try #require(IntegrationHours.hours(filter: .d1, line: .hydrogen, brightness: 10.91, rig: Self.fra,
                                                    site: Self.home, declination: 26.25, sky: .likeYours,
                                                    goal: .v433Aurigae))
        let s = IntegrationHours.spread(sky: .likeYours, provisional: false)
        #expect(h * s.low <= 41.2 && 41.2 <= h * s.high, "\(h)")
    }

    // Hours go as the goal squared and as one over the brightness squared (sky-limited).
    @Test func scalingWithGoalAndBrightness() throws {
        func h(_ b: Double, _ g: IntegrationGoal) throws -> Double {
            try #require(IntegrationHours.hours(filter: .d1, line: .hydrogen, brightness: b, rig: Self.fra, site: Self.home,
                                                declination: 60, sky: .moonDown, goal: g))
        }
        #expect(try h(10, .ngc7822) < h(10, .v433Aurigae))
        #expect(try h(10, .v433Aurigae) < h(10, .lacertae10))
        let ratio = try h(5, .v433Aurigae) / h(10, .v433Aurigae)
        #expect(ratio > 3.9 && ratio < 4.1, "\(ratio)")
        let g = try h(10, .lacertae10) / h(10, .ngc7822)
        let expected = pow(IntegrationGoal.lacertae10.signalToNoise / IntegrationGoal.ngc7822.signalToNoise, 2)
        #expect(abs(g / expected - 1) < 1e-9)
    }

    // Above the brightest anchor field the goal holds that depth: hours stop shrinking (only the target's own shot
    // noise still changes them a little).
    @Test func brightTargetsHoldTheDepth() throws {
        func h(_ b: Double) throws -> Double {
            try #require(IntegrationHours.hours(filter: .d1, line: .hydrogen, brightness: b, rig: Self.fra, site: Self.home,
                                                declination: 60, sky: .moonDown, goal: .defaultGoal))
        }
        let atCeiling = try h(IntegrationGoal.brightnessCeiling)
        #expect(try h(100) / atCeiling > 1.0 && h(100) / atCeiling < 1.2)
        #expect(try h(600) > atCeiling)
        #expect(try h(5) > atCeiling * 10)
    }

    @Test func goalValues() {
        #expect(abs(IntegrationGoal.ngc7822.signalToNoise - 5.42) < 0.01)
        #expect(abs(IntegrationGoal.v433Aurigae.signalToNoise - 6.71) < 0.01)
        #expect(abs(IntegrationGoal.lacertae10.signalToNoise - 10.79) < 0.01)
        #expect(IntegrationGoal.defaultGoal == .v433Aurigae)
    }

    // Lines per filter, provisional marks, the RC6 and filters without constants.
    @Test func linesAndProvisional() {
        let t = BrightnessPresentationTests.measured()
        let rows = IntegrationHours.lineHours(for: t, rig: Self.fra, site: Self.home, filters: [.d1, .d2, .uvIRCut, .irPass],
                                              goal: .defaultGoal)
        #expect(rows.map(\.id) == ["D1hydrogen", "D1oxygen", "D2sulfur", "D2oxygen"])
        #expect(rows.first?.provisional == false)
        #expect(rows.dropFirst().allSatisfy { $0.provisional })
        #expect(rows.allSatisfy { $0.ranges.map(\.sky) == [.moonDown, .likeYours] })
        // Moon nights take longer.
        for r in rows { #expect(r.ranges[1].hours > r.ranges[0].hours) }
        // Hydrogen-alpha, Moon down: 0.71 to 1.43 times the model's figure.
        let ha = rows[0].ranges[0]
        #expect(abs(ha.low / ha.hours - 1 / 1.4) < 1e-9 && abs(ha.high / ha.hours - 1 / 0.7) < 1e-9)
        // The RC6 isn't measured yet: no hours.
        #expect(IntegrationHours.lineHours(for: t, rig: .rc6, site: Self.home, filters: [.d1], goal: .defaultGoal).isEmpty)
        // No hours for broadband or IR filters, or continuum targets.
        #expect(IntegrationHours.lineHours(for: t, rig: Self.fra, site: Self.home, filters: [.uvIRCut, .lQuad, .irPass],
                                           goal: .defaultGoal).isEmpty)
        #expect(IntegrationHours.lineHours(for: ScorerFactorTests.m51, rig: Self.fra, site: Self.home, filters: [.d1],
                                           goal: .defaultGoal).isEmpty)
    }

    // A survey upper limit gives a floor; a type default is called an estimate.
    @Test func limitsAndEstimates() throws {
        let lbn = AuditFixTests.faintLBN()
        let rows = IntegrationHours.lineHours(for: lbn, rig: Self.fra, site: Self.home, filters: [.d2], goal: .defaultGoal)
        let sii = try #require(rows.first { $0.line == .sulfur })
        #expect(sii.ranges.allSatisfy { $0.atLeast })
        #expect(sii.ranges[0].text.hasPrefix("at least ") || sii.ranges[0].text.hasPrefix("more than "))
        let guess = Target(id: "G", kind: .emission, raDeg: 0, decDeg: 50, majArcmin: 20, haR: 30, confidence: "default")
        let g = IntegrationHours.lineHours(for: guess, rig: Self.fra, site: Self.home, filters: [.d1], goal: .defaultGoal)
        #expect(g.first?.notes.contains { $0.contains("estimate") } == true)
    }

    // A target that never clears the horizon gets no hours.
    @Test func belowHorizon() {
        let south = Target(id: "S", kind: .emission, raDeg: 0, decDeg: -50, majArcmin: 20, haR: 100, confidence: "measured")
        #expect(IntegrationHours.lineHours(for: south, rig: Self.fra, site: Self.home, filters: [.d1], goal: .defaultGoal).isEmpty)
    }

    @Test func textAndRemaining() {
        let r = HourRange(filter: .d1, line: .hydrogen, sky: .moonDown, hours: 14, low: 10, high: 20, provisional: false,
                          atLeast: false)
        #expect(r.text == "10 to 20 hours")
        #expect(r.remaining(after: 0) == nil)
        let left = r.remaining(after: 12)
        #expect(left?.low == 0 && left?.high == 8)
        #expect(r.remaining(after: 20) == nil)
        let small = HourRange(filter: .d1, line: .hydrogen, sky: .moonDown, hours: 1, low: 0.71, high: 1.43, provisional: false,
                              atLeast: false)
        #expect(small.text == "0.7 to 1.4 hours")
        let big = HourRange(filter: .d1, line: .oxygen, sky: .moonDown, hours: 200, low: 100, high: 400, provisional: true,
                            atLeast: false)
        #expect(big.text == "100 to over 300 hours")
        let huge = HourRange(filter: .d1, line: .oxygen, sky: .moonDown, hours: 1000, low: 500, high: 2000, provisional: true,
                             atLeast: false)
        #expect(huge.text == "more than 300 hours")
        #expect(IntegrationHours.format(37) == "35" && IntegrationHours.format(12.4) == "12")
    }

    // The measured sky holds at home; a darker site elsewhere scales it down.
    @Test func siteScaling() {
        #expect(IntegrationHours.siteFactor(Self.home) == 1)
        var away = Self.home
        away.observer = Observer(latitude: 44.5, longitude: -72.0, elevation: 300)
        away.bortle = 4
        let f = IntegrationHours.siteFactor(away)
        #expect(abs(f - pow(10, -0.4 * (20.9 - 18.7))) < 1e-9)
    }

    // The goal is saved with the settings; an unknown one falls back to the default.
    @Test func settingsGoalRoundTrip() throws {
        var s = PlannerSettings()
        s.integrationGoal = .lacertae10
        let data = try JSONEncoder().encode(s)
        #expect(try JSONDecoder().decode(PlannerSettings.self, from: data).integrationGoal == .lacertae10)
        var dict = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        dict["integrationGoal"] = "someLaterGoal"
        let odd = try JSONSerialization.data(withJSONObject: dict)
        #expect(try JSONDecoder().decode(PlannerSettings.self, from: odd).integrationGoal == .defaultGoal)
        dict.removeValue(forKey: "integrationGoal")
        let old = try JSONSerialization.data(withJSONObject: dict)
        #expect(try JSONDecoder().decode(PlannerSettings.self, from: old).integrationGoal == .defaultGoal)
    }
}
