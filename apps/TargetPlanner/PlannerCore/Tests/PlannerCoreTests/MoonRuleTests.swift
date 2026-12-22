import Foundation
import Testing
@testable import PlannerCore

/// Run planner, Phase A: the Moon rule per filter and the hours the sky allows (framework doc, "Tests").
@Suite struct MoonRuleTests {
    /// 30 nights from 2026-12-22 at the home site, as in the framework's prototype.
    static let firstNight = ISO8601DateFormatter().date(from: "2026-12-22T17:00:00Z")!
    static let sky = SeasonSky(site: .home, limit: .astronomical, firstNight: firstNight, nights: 30)
    static let catalog = try! BundledCatalog.load()

    static func track(_ id: String) throws -> SkyTrack {
        SkyTrack(target: try #require(catalog.target(id: id), "\(id) not in the catalog"), sky: sky, nights: 30)
    }

    static func hours(_ id: String, _ rule: MoonRule) throws -> Double { SkyHours(track: try track(id), rule: rule).total }

    // MARK: The rule

    @Test func standardRulesAreJakesNumbers() {
        let rules = MoonRules()
        for f in [ImagingFilter.d1, .d2] { #expect(rules[f] == MoonRule(maxLit: 1, minSeparation: 30)) }
        for f in [ImagingFilter.uvIRCut, .lQuad] { #expect(rules[f] == MoonRule(maxLit: 0.35, minSeparation: 60)) }
        #expect(rules[.irPass].moonDownOnly)
        #expect(rules.isStandard)
    }

    @Test func ruleLimits() {
        let d1 = MoonRule.standard(for: .d1), uv = MoonRule.standard(for: .uvIRCut), ir = MoonRule.standard(for: .irPass)
        // Moon down: everything may shoot, however lit or near the Moon is.
        for r in [d1, uv, ir] { #expect(r.allows(moonUp: false, lit: 1, separation: 0)) }
        #expect(d1.allows(moonUp: true, lit: 1, separation: 30))
        #expect(!d1.allows(moonUp: true, lit: 0.05, separation: 29.9))
        #expect(uv.allows(moonUp: true, lit: 0.34, separation: 60))
        #expect(!uv.allows(moonUp: true, lit: 0.35, separation: 90))
        #expect(!uv.allows(moonUp: true, lit: 0.1, separation: 59))
        #expect(!ir.allows(moonUp: true, lit: 0, separation: 180))
        // Out-of-range numbers are held to the range.
        #expect(MoonRule(maxLit: 4, minSeparation: -5) == MoonRule(maxLit: 1, minSeparation: 0))
    }

    @Test func ruleWords() {
        #expect(MoonRule.standard(for: .d1).words == "Any phase, 30 degrees away")
        #expect(MoonRule.standard(for: .uvIRCut).words == "Moon down, or under 35% lit and 60 degrees away")
        #expect(MoonRule.standard(for: .irPass).words == "Moon down only")
        #expect(MoonRule(maxLit: 1, minSeparation: 0).words == "Any phase")
        #expect(MoonRule(maxLit: 0.5, minSeparation: 0).words == "Moon down, or under 50% lit")
    }

    // MARK: Saving

    @Test func rulesSurviveSaving() throws {
        var s = PlannerSettings()
        s.moonRules[.uvIRCut] = MoonRule(maxLit: 0.5, minSeparation: 45)
        let back = try JSONDecoder().decode(PlannerSettings.self, from: JSONEncoder().encode(s))
        #expect(back == s)
        #expect(!back.moonRules.isStandard)
    }

    @Test func olderOrOddFilesDecode() throws {
        func rules(_ json: String) throws -> MoonRules {
            try JSONDecoder().decode(PlannerSettings.self, from: Data(json.utf8)).moonRules
        }
        #expect(try rules("{}").isStandard)
        // One filter saved, one a later version's: the rest keep the standard rule.
        let some = try rules(#"{"moonRules":{"D2":{"maxLit":0.8,"minSeparation":40},"Quad-Z":{"maxLit":1,"minSeparation":1}}}"#)
        #expect(some[.d2] == MoonRule(maxLit: 0.8, minSeparation: 40))
        #expect(some[.d1] == .standard(for: .d1))
        for name in ["settings-71", "settings-97", "settings-120", "settings-pkg5", "settings-pkg7"] {
            let s = try JSONDecoder().decode(PlannerSettings.self, from: Fixture.data("saved/\(name).json"))
            #expect(s.moonRules.isStandard, "\(name)")
        }
    }

    // MARK: Sky hours

    @Test func moonDownOnlyIsSeasonsMoonlessHours() throws {
        for id in ["LDN1622", "IC443", "Sh2-240", "NGC7000", "M81"] {
            let t = try #require(Self.catalog.target(id: id), "\(id)")
            let sky = SkyHours(track: SkyTrack(target: t, sky: Self.sky, nights: 30), rule: .standard(for: .irPass))
            let season = Season(target: t, sky: Self.sky)
            for (a, b) in zip(sky.nights, season.nights) { #expect(abs(a.hours - b.moonlessHours) < 1e-9, "\(id) \(a.night)") }
        }
    }

    @Test func noLimitsIsEveryDarkHourUp() throws {
        for id in ["LDN1622", "IC443", "M81"] {
            let t = try #require(Self.catalog.target(id: id))
            let sky = SkyHours(track: SkyTrack(target: t, sky: Self.sky, nights: 30), rule: MoonRule(maxLit: 1, minSeparation: 0))
            let season = Season(target: t, sky: Self.sky)
            for (a, b) in zip(sky.nights, season.nights) {
                #expect(abs(a.hours - b.upHours) < 1e-9 && a.hours == a.upHours, "\(id) \(a.night)")
            }
            #expect(abs(sky.total - sky.upTotal) < 1e-9)
        }
    }

    @Test func looseningNeverLowersTheCeiling() throws {
        for id in ["LDN1622", "IC443", "NGC7000", "M81"] {
            let track = try Self.track(id)
            for sep in stride(from: 0.0, through: 120, by: 15) {
                let totals = stride(from: 0.0, through: 1, by: 0.1).map { SkyHours(track: track, rule: MoonRule(maxLit: $0, minSeparation: sep)).total }
                #expect(zip(totals, totals.dropFirst()).allSatisfy { $0 <= $1 }, "\(id) lit at \(sep)")
            }
            for lit in [0.2, 0.5, 1] {
                let totals = stride(from: 120.0, through: 0, by: -15).map { SkyHours(track: track, rule: MoonRule(maxLit: lit, minSeparation: $0)).total }
                #expect(zip(totals, totals.dropFirst()).allSatisfy { $0 <= $1 }, "\(id) separation at \(lit)")
            }
        }
    }

    /// The framework's prototype numbers (a separate Python copy of the Sun and Moon formulas).
    @Test func matchesThePrototype() throws {
        let dark = Self.sky.nights.reduce(0) { $0 + $1.darkHours }, down = Self.sky.nights.reduce(0) { $0 + $1.moonDownHours }
        #expect(abs(dark - 340) <= 1, "dark \(dark)")
        #expect(abs(down - 177) <= 1, "Moon down \(down)")
        let expected: [(String, MoonRule, Double)] = [
            ("LDN1622", .standard(for: .uvIRCut), 107),
            ("LDN1622", MoonRule(maxLit: 0, minSeparation: 0), 99),
            ("LDN1622", MoonRule(maxLit: 0.5, minSeparation: 45), 114),
            ("IC443", .standard(for: .d2), 214),
            ("IC443", MoonRule(maxLit: 1, minSeparation: 45), 196),
            ("IC443", MoonRule(maxLit: 1, minSeparation: 20), 226),
            ("Sh2-240", .standard(for: .d2), 213),
        ]
        for (id, rule, hours) in expected {
            let h = try Self.hours(id, rule)
            #expect(abs(h - hours) <= 1.5, "\(id), \(rule.words): \(h), prototype \(hours)")
        }
    }

    /// The Moon's separation on the season grid agrees with the night's own 5-minute grid.
    @Test func separationMatchesTheNightGrid() throws {
        let t = try #require(Self.catalog.target(id: "IC443"))
        let track = try Self.track("IC443")
        for k in [0, 9, 20] {
            let n = Self.sky.nights[k]
            let curve = NightTracks.curve(for: t, in: NightContext(site: .home, day: n.noon))
            for i in track.nights[k].up.indices where track.nights[k].up[i] {
                let mid = try #require(n.time(step: i)).addingTimeInterval(SeasonSky.stepMinutes * 30)
                let near = curve.min { abs($0.date.timeIntervalSince(mid)) < abs($1.date.timeIntervalSince(mid)) }!
                #expect(abs(near.moonSeparation - Double(track.nights[k].separation[i])) < 0.1)
                if abs(near.moonAltitude) > 1.5 { #expect((near.moonAltitude > 0) == n.moonUp[i]) }
            }
        }
    }

    /// The three nights around each full Moon: IC 443 is within 30 degrees of it (framework, "A sample run").
    @Test func emptyNightsSayWhy() throws {
        let track = try Self.track("IC443"), d2 = MoonRule.standard(for: .d2)
        let empty = (0..<30).filter { track.limit(d2, night: $0) != nil }
        #expect(empty == [0, 1, 2, 27, 28, 29])
        for k in empty {
            guard case .moonTooNear(let degrees)? = track.limit(d2, night: k) else { Issue.record("night \(k)"); continue }
            #expect(degrees < 30)
        }
        #expect(track.limit(.standard(for: .irPass), night: 1) == .moonUp || track.limit(.standard(for: .irPass), night: 1) == nil)
        #expect(track.limit(MoonRule(maxLit: 0.35, minSeparation: 0), night: 2) != .notUp)
        let south = SkyTrack(ra: 83, dec: -60, sky: Self.sky, nights: 3)
        #expect(south.limit(d2, night: 0) == .notUp)
        // The nights' hours and the reasons agree.
        for (k, n) in SkyHours(track: track, rule: d2).nights.enumerated() { #expect((n.hours > 0) == (track.limit(d2, night: k) == nil)) }
    }

    @Test func runsOfSteps() {
        #expect(SeasonSky.runs([]) == [])
        #expect(SeasonSky.runs([false, true, true, false, true]) == [1..<3, 4..<5])
        #expect(SeasonSky.runs([true]) == [0..<1])
    }
}
