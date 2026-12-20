import Foundation
import Testing
@testable import PlannerCore

/// Faint sulfur and oxygen toning (display, 2026-12-20): Swift against tools/skymap/faint_tone.py, and what it must
/// leave alone.
@Suite struct SkyFaintToneTests {
    struct Fixtures: Decodable {
        struct Case: Decodable {
            var name: String
            var line: String
            var width: Int
            var input: [UInt8]
            var expected: [UInt8]
        }
        var sigma: Double
        var amount: Double
        var reach: Double
        var noise: [String: Double]
        var cases: [Case]
    }

    private func line(_ key: String) -> EmissionLine {
        EmissionLine.allCases.first { $0.packKey == key }!
    }

    @Test func matchesPythonReference() throws {
        let f = try JSONDecoder().decode(Fixtures.self, from: Fixture.data("sky/faint-tone.json"))
        #expect(f.sigma == FaintTone.sigma && f.amount == FaintTone.amount && f.reach == FaintTone.reach)
        #expect(f.noise["sii"] == FaintTone.noise(.sulfur) && f.noise["oiii"] == FaintTone.noise(.oxygen))
        for c in f.cases {
            let out = FaintTone.codes(c.input, line: line(c.line), curve: .nsns, width: c.width)
            let worst = zip(out, c.expected).map { abs(Int($0) - Int($1)) }.max() ?? 0
            let off = zip(out, c.expected).filter { $0 != $1 }.count
            // Float against double rounding: at most one code, on a handful of pixels.
            #expect(worst <= 1, "\(c.name): worst \(worst)")
            #expect(off <= c.input.count / 100, "\(c.name): \(off) pixels differ")
        }
    }

    @Test func leavesBrightAndHydrogenAndNoData() {
        let w = 64
        let curve = EmissionCurve.nsns
        // Bright sulfur (200 R) with ±5 R ripple: barely moves.
        let bright = (0..<w * w).map { i in curve.code(rayleighs: 200 + (i % 2 == 0 ? 5 : -5), .sulfur) }
        let b = FaintTone.codes(bright, line: .sulfur, curve: curve, width: w)
        #expect(zip(bright, b).allSatisfy { abs(Int($0) - Int($1)) <= 1 })
        // Faint sulfur (2 R) with ±2 R checkerboard: pulled most of the way to the mean.
        let faint = (0..<w * w).map { i in
            curve.code(rayleighs: 2 + (((i / w) + i) % 2 == 0 ? 2 : -2), .sulfur)
        }
        let t = FaintTone.codes(faint, line: .sulfur, curve: curve, width: w)
        let spread = { (p: [UInt8]) -> Double in
            let r = p.map { curve.rayleighs(code: $0, .sulfur) ?? 0 }
            let mean = r.reduce(0, +) / Double(r.count)
            return (r.map { ($0 - mean) * ($0 - mean) }.reduce(0, +) / Double(r.count)).squareRoot()
        }
        #expect(spread(t) < 0.3 * spread(faint))
        // Hydrogen-alpha untouched; no data stays no data.
        #expect(FaintTone.codes(faint, line: .hydrogen, curve: curve, width: w) == faint)
        var holed = faint
        holed[100] = 0
        #expect(FaintTone.codes(holed, line: .sulfur, curve: curve, width: w)[100] == 0)
        #expect(FaintTone.applies(order: 5, line: .oxygen) && FaintTone.applies(order: 6, line: .sulfur))
        #expect(!FaintTone.applies(order: 4, line: .sulfur) && !FaintTone.applies(order: 6, line: .hydrogen))
        let k = FaintTone.kernel()
        #expect(k.count == 13 && abs(k.reduce(0, +) - 1) < 1e-5)
    }

    @Test func settingOnByDefault() throws {
        #expect(SkyMapSettings().softenFaintNoise)
        let old = try JSONDecoder().decode(SkyMapSettings.self, from: Data(#"{"version":3}"#.utf8))
        #expect(old.softenFaintNoise)
        var s = SkyMapSettings()
        s.softenFaintNoise = false
        #expect(try !JSONDecoder().decode(SkyMapSettings.self, from: JSONEncoder().encode(s)).softenFaintNoise)
    }

    @Test func speedOfOneTile() {
        let w = HiPS.tileWidth
        var seed: UInt64 = 7
        let plane = (0..<w * w).map { _ -> UInt8 in
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return UInt8(40 + Int(seed >> 59))
        }
        let start = Date()
        _ = FaintTone.codes(plane, line: .sulfur, curve: .nsns)
        _ = FaintTone.codes(plane, line: .oxygen, curve: .nsns)
        print("FaintTone: one 512 x 512 tile, two lines: \(Int(Date().timeIntervalSince(start) * 1000)) ms")
    }
}
