import Foundation
import Testing
@testable import PlannerCore

/// Speck toning (display, 2026-12-20): Swift against tools/skymap/speck_tone.py, and what it must leave alone.
@Suite struct SkySpeckToneTests {
    struct Fixtures: Decodable {
        struct Case: Decodable {
            var name: String
            var line: String
            var width: Int
            var input: [UInt8]
            var expected: [UInt8]
        }
        var near: Int
        var far: Int
        var passes: Int
        var cases: [Case]
    }

    private func line(_ key: String) -> EmissionLine {
        EmissionLine.allCases.first { $0.packKey == key }!
    }

    @Test func matchesPythonReference() throws {
        let f = try JSONDecoder().decode(Fixtures.self, from: Fixture.data("sky/speck-tone.json"))
        #expect(f.near == SpeckTone.near && f.far == SpeckTone.far && f.passes == SpeckTone.passes)
        for c in f.cases {
            let out = SpeckTone.codes(c.input, line: line(c.line), curve: .nsns, width: c.width)
            let worst = zip(out, c.expected).map { abs(Int($0) - Int($1)) }.max() ?? 0
            let off = zip(out, c.expected).filter { $0 != $1 }.count
            #expect(worst <= 1, "\(c.name): worst \(worst)")
            #expect(off <= c.input.count / 200, "\(c.name): \(off) pixels differ")
            if c.line == "halpha" { #expect(out == c.input) }
        }
    }

    @Test func removesAWideSpeckAndKeepsALine() {
        let w = 64
        let curve = EmissionCurve.nsns
        var r = [Double](repeating: 3, count: w * w)
        // A 3 × 3 speck of 15 R at (20, 20); a filament of 15 R along row 40.
        for y in 19...21 { for x in 19...21 { r[y * w + x] = 15 } }
        for x in 0..<w { r[40 * w + x] = 15 }
        let plane = r.map { curve.code(rayleighs: $0, .sulfur) }
        let out = SpeckTone.codes(plane, line: .sulfur, curve: curve, width: w)
        let flat = curve.code(rayleighs: 3, .sulfur)
        #expect(out[20 * w + 20] == flat)
        #expect((0..<w).allSatisfy { out[40 * w + $0] == plane[40 * w + $0] })
        // Guarded pixels stay; hydrogen-alpha and no data are left alone.
        var guarded = [Bool](repeating: false, count: w * w)
        guarded[20 * w + 20] = true
        #expect(SpeckTone.codes(plane, line: .sulfur, curve: curve, guarded: guarded, width: w)[20 * w + 20] == plane[20 * w + 20])
        #expect(SpeckTone.codes(plane, line: .hydrogen, curve: curve, width: w) == plane)
        var holed = plane
        holed[20 * w + 20] = 0
        #expect(SpeckTone.codes(holed, line: .oxygen, curve: curve, width: w)[20 * w + 20] == 0)
        #expect(SpeckTone.applies(order: 5, line: .oxygen) && SpeckTone.applies(order: 6, line: .sulfur))
        #expect(!SpeckTone.applies(order: 4, line: .sulfur) && !SpeckTone.applies(order: 6, line: .hydrogen))
    }

    @Test func dotClipUnchangedByTheWiderRing() throws {
        // The dot clip's defaults are still 1 and 2 pixels, both sides (acceptance test 4 covers its values).
        var a: [Float] = Array(repeating: 1, count: 25)
        a[12] = 9
        SpikeClip.clip(&a, width: 5, height: 5, threshold: 0.3)
        #expect(a[12] == 1)
    }

    @Test func settingOnByDefault() throws {
        #expect(SkyMapSettings().toneDownSpecks)
        let old = try JSONDecoder().decode(SkyMapSettings.self, from: Data(#"{"version":3}"#.utf8))
        #expect(old.toneDownSpecks)
        var s = SkyMapSettings()
        s.toneDownSpecks = false
        #expect(try !JSONDecoder().decode(SkyMapSettings.self, from: JSONEncoder().encode(s)).toneDownSpecks)
    }

    @Test func speedOfOneTile() {
        let w = HiPS.tileWidth
        var seed: UInt64 = 7
        let plane = (0..<w * w).map { _ -> UInt8 in
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return UInt8(40 + Int(seed >> 59))
        }
        let start = Date()
        _ = SpeckTone.codes(plane, line: .sulfur, curve: .nsns)
        _ = SpeckTone.codes(plane, line: .oxygen, curve: .nsns)
        print("SpeckTone: one 512 x 512 tile, two lines: \(Int(Date().timeIntervalSince(start) * 1000)) ms")
    }
}
