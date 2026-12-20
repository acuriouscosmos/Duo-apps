import Foundation
import Testing
@testable import PlannerCore

/// The dot clip (sky map v2): Swift against the Python reference (acceptance test 4, fixtures from
/// tools/skymap/dotclip_check.py probe), the guard list, and the order-6 survey route.
@Suite struct SkyDotClipTests {
    struct Fixtures: Decodable {
        struct Params: Decodable {
            var threshold_rayleighs: [String: Float]
            var relative: Float
            var reach: Int
            var passes: Int
        }

        struct Case: Decodable {
            var name: String
            var line: String
            var width: Int
            var input: [Float?]
            var guard_: [Int]
            var expected: [Float?]
            var expected_one_pass: [Float?]
            var changed: Int

            enum CodingKeys: String, CodingKey {
                case name, line, width, input, expected, expected_one_pass, changed
                case guard_ = "guard"
            }
        }

        var params: Params
        var cases: [Case]
    }

    private func fixtures() throws -> Fixtures {
        try JSONDecoder().decode(Fixtures.self, from: Fixture.data("sky/dotclip.json"))
    }

    @Test func parametersMatchTheBuild() throws {
        let p = try fixtures().params
        #expect(p.threshold_rayleighs["halpha"] == SpikeClip.threshold(.hydrogen))
        #expect(p.threshold_rayleighs["oiii"] == SpikeClip.threshold(.oxygen))
        #expect(p.threshold_rayleighs["sii"] == SpikeClip.threshold(.sulfur))
        #expect(p.relative == SpikeClip.relative && p.reach == SpikeClip.reach && p.passes == SpikeClip.passes)
    }

    /// Acceptance test 4: Swift equals Python within 0.001 rayleighs on every fixture, NaN where Python has NaN.
    @Test func matchesPythonReference() throws {
        for c in try fixtures().cases {
            let line = try #require(EmissionLine(packKey: c.line))
            for (passes, expected) in [(1, c.expected_one_pass), (SpikeClip.passes, c.expected)] {
                var v = c.input.map { $0 ?? .nan }
                var guarded: [Bool]? = nil
                if !c.guard_.isEmpty {
                    var g = [Bool](repeating: false, count: v.count)
                    for i in c.guard_ { g[i] = true }
                    guarded = g
                }
                SpikeClip.clip(&v, width: c.width, height: c.width, threshold: SpikeClip.threshold(line),
                               guarded: guarded, passes: passes)
                var worst: Float = 0
                var nanMismatch = 0
                for (a, b) in zip(v, expected) {
                    if let b {
                        if a.isFinite { worst = max(worst, abs(a - b)) } else { nanMismatch += 1 }
                    } else if a.isFinite {
                        nanMismatch += 1
                    }
                }
                #expect(worst <= 0.001, "\(c.name), \(passes) passes: worst difference \(worst) R")
                #expect(nanMismatch == 0, "\(c.name): \(nanMismatch) no-data mismatches")
            }
            var v = c.input.map { $0 ?? .nan }
            let before = v
            SpikeClip.clip(&v, width: c.width, height: c.width, threshold: SpikeClip.threshold(line),
                           guarded: c.guard_.isEmpty ? nil : {
                               var g = [Bool](repeating: false, count: before.count)
                               for i in c.guard_ { g[i] = true }
                               return g
                           }())
            let changed = zip(v, before).filter { $0.0.isFinite && $0.0 != $0.1 }.count
            #expect(changed == c.changed, "\(c.name): changed \(changed), Python \(c.changed)")
            for i in c.guard_ { #expect(v[i] == before[i] || (v[i].isNaN && before[i].isNaN)) }
        }
    }

    @Test func edgesAndMedians() {
        #expect(SpikeClip.reflect(-1, 10) == 1 && SpikeClip.reflect(-2, 10) == 2)
        #expect(SpikeClip.reflect(10, 10) == 8 && SpikeClip.reflect(11, 10) == 7 && SpikeClip.reflect(4, 10) == 4)
        #expect(SpikeClip.median4(4, 1, 3, 2) == 2.5)
        #expect(SpikeClip.median4(.nan, 1, 3, 2) == 2)
        #expect(SpikeClip.median4(.nan, 1, .nan, 2) == 1.5)
        #expect(SpikeClip.median4(.nan, .nan, 7, .nan) == 7)
        #expect(SpikeClip.median4(.nan, .nan, .nan, .nan) == nil)
    }

    @Test func removesADotAndKeepsALine() {
        let w = 32
        var v = [Float](repeating: 1, count: w * w)
        v[10 * w + 10] = 20                              // a star dot
        for x in 0..<w { v[20 * w + x] = 15 }            // a one-pixel filament along a row
        for k in 0..<12 { v[(4 + k) * w + 18 + k] = 9 }  // and one along a diagonal
        SpikeClip.clip(&v, width: w, height: w, threshold: 0.3)
        #expect(v[10 * w + 10] == 1)
        #expect((0..<w).allSatisfy { v[20 * w + $0] == 15 })
        // A line keeps its value; its ends shorten by up to two pixels over three passes (Python gives 4, 7, 8, 9 …).
        #expect((3..<9).allSatisfy { v[(4 + $0) * w + 18 + $0] == 9 })
        #expect(v[4 * w + 18] == 4 && v[5 * w + 19] == 7 && v[6 * w + 20] == 8)
        // A guarded dot stays; no data stays no data.
        var g = [Float](repeating: 1, count: w * w)
        g[5 * w + 5] = 20
        g[6 * w + 20] = .nan
        var mask = [Bool](repeating: false, count: w * w)
        mask[5 * w + 5] = true
        SpikeClip.clip(&g, width: w, height: w, threshold: 0.3, guarded: mask)
        #expect(g[5 * w + 5] == 20 && g[6 * w + 20].isNaN)
    }

    @Test func guardRule() throws {
        func t(_ kind: TargetKind, _ maj: Double) -> Target {
            Target(id: "x", kind: kind, raDeg: 0, decDeg: 0, majArcmin: maj)
        }
        #expect(ClipGuard.isGuarded(t(.galaxy, 0.9)) && !ClipGuard.isGuarded(t(.galaxy, 1.0)))
        #expect(ClipGuard.isGuarded(t(.pn, 1.9)) && !ClipGuard.isGuarded(t(.pn, 2.0)))
        #expect(!ClipGuard.isGuarded(t(.emission, 5)))
        #expect(ClipGuard.radiusArcsec(majorArcmin: 0.2) == 30 && abs(ClipGuard.radiusArcsec(majorArcmin: 1.27) - 57.15) < 1e-9)
        // The bundled catalog gives the same count as the pack build's guard list (dotclip.py guard_list).
        let all = try BundledCatalog.load()
        #expect(ClipGuard(targets: all.targets).discs.count == 4486)
    }

    /// The guard mask matches healpy's query_disc (pixel centres inside the disc) on two planetary nebulae:
    /// M57 in order-6 tile 14853 (249 pixels, centre at row 352, column 326) and M76 in tile 2887 (190, row 38, col 172).
    @Test func guardMaskMatchesHealpy() throws {
        let m57 = Target(id: "M57", kind: .pn, raDeg: 283.395875, decDeg: 33.028583, majArcmin: 1.27)
        let m76 = Target(id: "M76", kind: .pn, raDeg: 25.582042, decDeg: 51.575472, majArcmin: 1.12)
        let g = ClipGuard(targets: [m57, m76])
        for (tile, count, row, col) in [(Int64(14853), 249, 352, 326), (Int64(2887), 190, 38, 172)] {
            let mask = try #require(g.mask(for: TileKey(order: 6, pixel: tile)))
            #expect(abs(mask.filter { $0 }.count - count) <= 2, "tile \(tile): \(mask.filter { $0 }.count)")
            #expect(mask[row * HiPS.tileWidth + col])
        }
        #expect(g.mask(for: TileKey(order: 6, pixel: 100)) == nil)
    }

    @Test func surveyTileRoute() throws {
        let lut = try JSONDecoder().decode(SurveyLUT.self, from: Fixture.data("sky/survey-lut.json"))
        let table = try #require(lut.rayleigh["sii"])
        let remap = lut.remap(.sulfur, to: .nsns)
        let w = HiPS.tileWidth
        // Flat sky at survey code 40 with one star dot at code 120.
        var codes = [UInt8](repeating: 40, count: w * w)
        codes[200 * w + 300] = 120
        let out = SurveyTileClip.codes(codes, line: .sulfur, rayleigh: table, remap: remap, curve: .nsns, guarded: nil)
        #expect(out[200 * w + 300] == remap[40])
        #expect(out[0] == remap[40] && out.filter { $0 != remap[40] }.isEmpty)
        // Guarded, the dot stays exactly as the plain remap draws it.
        var mask = [Bool](repeating: false, count: w * w)
        mask[200 * w + 300] = true
        let kept = SurveyTileClip.codes(codes, line: .sulfur, rayleigh: table, remap: remap, curve: .nsns, guarded: mask)
        #expect(kept[200 * w + 300] == remap[120])
    }

    /// Time for one order-6 tile (three lines of 512 × 512, three passes). The framework's budget is 20 ms in a
    /// release build; this runs in the test build, so it is reported, not asserted.
    @Test func speedOfOneTile() {
        let w = HiPS.tileWidth
        // Faint sky like the survey's: 2 R with noise of about 0.25 R and a star dot every 400 pixels.
        var seed: UInt64 = 12345
        func next() -> Float {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return Float(seed >> 40) / Float(1 << 24)
        }
        let base = (0..<(w * w)).map { i -> Float in
            2 + 0.5 * (next() + next() + next() - 1.5) + (i % 400 == 0 ? 8 : 0)
        }
        let start = Date()
        for line in EmissionLine.allCases {
            var v = base
            SpikeClip.clip(&v, width: w, height: w, threshold: SpikeClip.threshold(line))
        }
        print("SpikeClip: one 512 x 512 tile, three lines: \(Int(Date().timeIntervalSince(start) * 1000)) ms")
    }
}
