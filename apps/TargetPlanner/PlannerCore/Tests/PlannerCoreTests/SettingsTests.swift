import Foundation
import Testing
@testable import PlannerCore

@Suite struct SettingsTests {
    @Test func roundTripAndDefaults() throws {
        var s = PlannerSettings()
        s.activeRigID = "RC6"
        s.site.horizon[9] = 55
        s.flags["NGC6888"] = .inProgress
        let url = URL.temporaryDirectory.appending(path: "planner-settings-\(UUID().uuidString)/settings.json")
        try s.save(to: url)
        let back = PlannerSettings.load(from: url)
        #expect(back == s)
        #expect(back.activeRig == .rc6)
        #expect(back.site.horizon.altitude(atAzimuth: 95) == 42.5)
        try? FileManager.default.removeItem(at: url.deletingLastPathComponent())

        // Missing keys fall back to defaults; a missing file gives defaults.
        let partial = try JSONDecoder().decode(PlannerSettings.self, from: Data(#"{"activeRigID":"RC6"}"#.utf8))
        #expect(partial.site == .home && partial.activeRigID == "RC6")
        #expect(PlannerSettings.load(from: URL(filePath: "/nonexistent/settings.json")) == PlannerSettings())
    }

    @Test func coordinateText() {
        #expect(CoordinateFormat.ra(303.0292) == "20h 12m 07.0s")
        #expect(CoordinateFormat.ra(359.99999) == "00h 00m 00.0s")       // carries, wraps
        #expect(CoordinateFormat.dec(38.355) == "+38° 21′ 18″")
        #expect(CoordinateFormat.dec(-5.39) == "−05° 23′ 24″")
        #expect(CoordinateFormat.dec(10.99999) == "+11° 00′ 00″")
    }

    @Test func jnowMovesByPrecession() {
        let t = Target(id: "NGC6888", kind: .emission, raDeg: 303.0292, decDeg: 38.355, majArcmin: 20)
        let date = ISO8601DateFormatter().date(from: "2026-12-13T00:00:00Z")!
        let now = CoordinateFormat.position(of: t, jnow: true, at: date)
        let j2000 = CoordinateFormat.position(of: t, jnow: false, at: date)
        #expect(j2000.ra == 303.0292)
        // About 27 years of precession: RA grows by roughly 0.3°.
        #expect(now.ra - j2000.ra > 0.2 && now.ra - j2000.ra < 0.4)
    }
}
