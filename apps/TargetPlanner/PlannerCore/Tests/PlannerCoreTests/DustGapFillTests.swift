import Foundation
import Testing
@testable import PlannerCore

/// AKARI gap fill (framework "Dust layer gaps", tests 1–6): Swift against the Python reference
/// (tools/skymap/dust_gap_fill.py, fixture Fixtures/sky/dust-gap-fill.json from a real Elnath tile), plus synthetic
/// tiles with a known truth.
@Suite struct DustGapFillTests {
    struct Reference: Decodable {
        struct Params: Decodable {
            var missing_below: Int
            var gap_grow: Int
            var partial_grow: Int
            var ring: Int
            var ratio_windows: [Int]
            var ratio_cover: Double
            var level_windows: [Int]
            var level_cover: Double
            var attenuated: Double
        }

        struct Report: Decodable {
            var gap: Int
            var filled: Int
            var repaired: Int
        }

        struct Patch: Decodable {
            var width: Int
            var planck_pixel_width: Double
            var rgb: String
            var planck_rgb: String
            var planck_ok: String
            var expected: String
            var expected_no_planck: String
            var report: Report
            var report_no_planck: Report
        }

        struct Lookup: Decodable {
            var order: Int
            var pixel: Int64
            var tiles: [Int64]
            var samples: [[Int64]]
        }

        var params: Params
        var patch: Patch
        var lookup: Lookup
    }

    private func fixture() throws -> Reference {
        try JSONDecoder().decode(Reference.self, from: Fixture.data("sky/dust-gap-fill.json"))
    }

    private func bytes(_ b64: String) throws -> [UInt8] { [UInt8](try #require(Data(base64Encoded: b64))) }

    /// RGB (3 bytes a pixel) to RGBA, as the loader's buffer holds it.
    private func rgba(_ rgb: [UInt8]) -> [UInt8] {
        var out = [UInt8](repeating: 255, count: rgb.count / 3 * 4)
        for i in 0..<(rgb.count / 3) {
            out[4 * i] = rgb[3 * i]
            out[4 * i + 1] = rgb[3 * i + 1]
            out[4 * i + 2] = rgb[3 * i + 2]
        }
        return out
    }

    @Test func parametersMatchTheReference() throws {
        let p = try fixture().params
        #expect(p.missing_below == Int(DustGapFill.missingBelow))
        #expect(p.gap_grow == DustGapFill.gapGrow && p.partial_grow == DustGapFill.partialGrow)
        #expect(p.ring == DustGapFill.ringWidth)
        #expect(p.ratio_windows == DustGapFill.ratioWindows && p.ratio_cover == DustGapFill.ratioCover)
        #expect(p.level_windows == DustGapFill.levelWindows && p.level_cover == DustGapFill.levelCover)
        #expect(p.attenuated == DustGapFill.attenuated)
        #expect(ImageDisplay.akariDust == ImageDisplay.DustStretch(black: 0.12, white: 0.6, gamma: 0.85))
        #expect(ImageDisplay.dust == ImageDisplay.DustStretch(black: 0.06, white: 1.0, gamma: 0.6))
    }

    /// Test 1: a tile with nothing missing comes back as it was (no plan at all).
    @Test func wholeTileUntouched() {
        let w = 64
        var tile = [UInt8](repeating: 0, count: w * w * 4)
        for i in 0..<(w * w) {
            tile[4 * i] = UInt8(40 + i % 50)
            tile[4 * i + 1] = UInt8(60 + (i / w) % 70)
            tile[4 * i + 2] = UInt8(30 + (i * 7) % 40)
            tile[4 * i + 3] = 255
        }
        #expect(!DustGapFill.needsRepair(tile))
        #expect(DustGapFill.plan(tile, width: w) == nil)
    }

    /// Tests 2 and 4: the real Elnath patch equals Python's, and whole pixels are unchanged bit for bit.
    @Test func matchesPythonReference() throws {
        let f = try fixture().patch
        let w = f.width
        let input = rgba(try bytes(f.rgb))
        let planckRGB = try bytes(f.planck_rgb), ok = try bytes(f.planck_ok)
        let planck = (0..<(w * w)).map { i in
            ok[i] == 1 ? DustGapFill.brightness(planckRGB[3 * i], planckRGB[3 * i + 1], planckRGB[3 * i + 2]) : .nan
        }
        let expected = rgba(try bytes(f.expected))
        let plan = try #require(DustGapFill.plan(input, width: w))
        var tile = input
        let report = DustGapFill.fill(&tile, plan: plan, planck: planck, planckPixelWidth: f.planck_pixel_width)
        #expect(report.gapPixels == f.report.gap)
        #expect(report.filled == f.report.filled)
        #expect(abs(report.repaired - f.report.repaired) <= 2)
        #expect(report.complete)
        var worst = 0, off = 0, touchedWhole = 0
        for i in 0..<(w * w) {
            let d = (0..<3).map { abs(Int(tile[4 * i + $0]) - Int(expected[4 * i + $0])) }.max()!
            worst = max(worst, d)
            if d > 1 { off += 1 }
            if !plan.gap[i] && plan.partial[i] == 0 && (0..<4).contains(where: { tile[4 * i + $0] != input[4 * i + $0] }) {
                touchedWhole += 1
            }
        }
        #expect(touchedWhole == 0, "whole pixels changed: \(touchedWhole)")
        #expect(off <= w * w / 1000, "pixels off by more than one level: \(off)")
        #expect(worst <= 3, "worst difference \(worst) levels")
        // The black strip is gone: no gap pixel is left below AKARI's black point.
        let stillBlack = (0..<(w * w)).filter { plan.gap[$0] && DustGapFill.brightness(tile[4 * $0], tile[4 * $0 + 1], tile[4 * $0 + 2]) < 0.12 }
        #expect(stillBlack.count <= plan.gapCount / 100)
    }

    /// Test 6: with no Planck the partial repair still runs and the gaps stay as they were.
    @Test func noPlanckLeavesGaps() throws {
        let f = try fixture().patch
        let w = f.width
        let input = rgba(try bytes(f.rgb))
        let expected = rgba(try bytes(f.expected_no_planck))
        let plan = try #require(DustGapFill.plan(input, width: w))
        var tile = input
        let report = DustGapFill.fill(&tile, plan: plan, planck: nil, planckPixelWidth: f.planck_pixel_width)
        #expect(report.filled == 0 && report.gapPixels == f.report_no_planck.gap)
        #expect(!report.complete)
        #expect(abs(report.repaired - f.report_no_planck.repaired) <= 2)
        for i in 0..<(w * w) where plan.gap[i] {
            #expect(tile[(4 * i)..<(4 * i + 4)] == input[(4 * i)..<(4 * i + 4)])
        }
        let off = (0..<(w * w * 4)).filter { abs(Int(tile[$0]) - Int(expected[$0])) > 1 }.count
        #expect(off <= 4)
    }

    /// Test 5: the Planck tiles listed for AKARI order 4 pixel 1530 match the reference, and sampled pixels land
    /// on the same Planck pixel.
    @Test func planckLookupMatchesReference() throws {
        let l = try fixture().lookup
        let key = TileKey(.akari, order: l.order, pixel: l.pixel)
        var tiles = Set<Int64>(), same = 0
        for s in l.samples {
            let v = DustGapFill.direction(key: key, row: Int(s[0]), col: Int(s[1]))
            let p = DustGapFill.planckPixel(v)
            tiles.insert(p.tile)
            if p.tile == s[2] && Int64(p.offset) == s[3] { same += 1 }
        }
        // FK5 against ICRS differs by milliarcseconds; a pixel exactly on a boundary may go either way.
        #expect(same >= l.samples.count * 99 / 100, "\(same) of \(l.samples.count) samples on the same Planck pixel")
        #expect(tiles.isSubset(of: Set(l.tiles)))
        #expect(DustGapFill.planckPixelWidth(order: 4) == 4)
        #expect(DustGapFill.planckPixelWidth(order: 1) == 0.5)
    }

    /// The lookup reads Planck brightness from decoded tiles at the listed offsets.
    @Test func lookupReadsTiles() {
        let lookup = DustGapFill.PlanckLookup(width: 2, pixels: [1, 3], tiles: [7, 9], offsets: [0, 1])
        var t7 = [UInt8](repeating: 0, count: 256 * 256 * 4)
        t7[0] = 255; t7[1] = 255; t7[2] = 255
        let b = lookup.brightness(from: [7: t7])
        #expect(b[0].isNaN && b[2].isNaN && b[3].isNaN)
        #expect(abs(b[1] - 1) < 1e-12)
        #expect(lookup.neededTiles == [7, 9])
    }

    /// Test 3: a synthetic tile with a known truth: a diagonal black band and a blue-missing strip over a smooth
    /// field, Planck a scaled copy of the truth. Filled dust strength within 0.02 of the truth.
    @Test func syntheticBandsRecoverTheTruth() {
        let w = 256
        let ak = ImageDisplay.akariDust, ps = ImageDisplay.dust
        func truth(_ row: Int, _ col: Int) -> Double {
            0.45 + 0.15 * sin(Double(row) / 40) * cos(Double(col) / 55) + 0.1 * Double(col) / Double(w)
        }
        var tile = [UInt8](repeating: 255, count: w * w * 4)
        var planck = [Double](repeating: .nan, count: w * w)
        var band = [Bool](repeating: false, count: w * w), strip = band
        var trueStrength = [Double](repeating: 0, count: w * w)
        for row in 0..<w {
            for col in 0..<w {
                let i = row * w + col
                let t = truth(row, col)
                trueStrength[i] = t
                let l = DustGapFill.brightness(strength: t, ak)
                // A slightly warm colour whose weighted brightness is l.
                let r = l * 1.1, g = l, b = (l - 0.3 * r - 0.5 * g) / 0.2
                tile[4 * i] = UInt8((r * 255).rounded())
                tile[4 * i + 1] = UInt8((g * 255).rounded())
                tile[4 * i + 2] = UInt8((b * 255).rounded())
                trueStrength[i] = DustGapFill.strength(DustGapFill.brightness(tile[4 * i], tile[4 * i + 1], tile[4 * i + 2]), ak)
                planck[i] = DustGapFill.brightness(strength: min(1, 0.9 * t + 0.03), ps)
                let d = row - col
                if abs(d - 20) <= 5 { band[i] = true }
                if abs(row + col - 300) <= 3 && !band[i] { strip[i] = true }
            }
        }
        for i in 0..<(w * w) {
            if band[i] {
                tile[4 * i] = 3; tile[4 * i + 1] = 0; tile[4 * i + 2] = 0
            } else if strip[i] {
                tile[4 * i + 2] = 0
            }
        }
        let plan = DustGapFill.plan(tile, width: w)!
        #expect(plan.hasGaps && plan.partialCount > 0)
        DustGapFill.fill(&tile, plan: plan, planck: planck, planckPixelWidth: 4)
        var worstGap = 0.0, worstStrip = 0.0
        for i in 0..<(w * w) where plan.gap[i] || plan.partial[i] != 0 {
            let row = i / w, col = i % w
            // Away from the tile edge (the level boxes clip there).
            guard row >= 8, row < w - 8, col >= 8, col < w - 8 else { continue }
            let got = DustGapFill.strength(DustGapFill.brightness(tile[4 * i], tile[4 * i + 1], tile[4 * i + 2]), ak)
            let e = abs(got - trueStrength[i])
            if plan.gap[i] { worstGap = max(worstGap, e) } else { worstStrip = max(worstStrip, e) }
        }
        #expect(worstGap <= 0.02, "gap: worst \(worstGap)")
        #expect(worstStrip <= 0.02, "blue-missing strip: worst \(worstStrip)")
    }

    /// Strips missing both red and blue beside a present green are filled as gaps (their green runs low).
    @Test func bothMissingIsAGap() {
        let w = 32
        var tile = [UInt8](repeating: 100, count: w * w * 4)
        for row in 14...16 {
            for col in 0..<w {
                let i = row * w + col
                tile[4 * i] = 0
                tile[4 * i + 2] = 0
            }
        }
        let plan = DustGapFill.plan(tile, width: w)!
        #expect(plan.gap[15 * w + 5] && plan.gap[(15 + DustGapFill.partialGrow) * w + 5])
        #expect(!plan.gap[(16 + DustGapFill.partialGrow + 1) * w + 5])
        #expect(plan.partial.allSatisfy { $0 == 0 })
    }

    /// The city-block grow and the box sums agree with brute force.
    @Test func dilationAndBoxSums() {
        let w = 20
        var m = [Bool](repeating: false, count: w * w)
        m[5 * w + 7] = true
        m[15 * w + 2] = true
        let d = DustGapFill.dilate(m, width: w, by: 3)
        for row in 0..<w {
            for col in 0..<w {
                let near = abs(row - 5) + abs(col - 7) <= 3 || abs(row - 15) + abs(col - 2) <= 3
                #expect(d[row * w + col] == near)
            }
        }
        let sums = BoxSums(width: w) { Double($0 % 7) }
        for (row, col, r) in [(0, 0, 2), (10, 10, 3), (19, 5, 4), (3, 18, 8)] {
            var brute = 0.0
            for y in max(0, row - r)...min(w - 1, row + r) {
                for x in max(0, col - r)...min(w - 1, col + r) { brute += Double((y * w + x) % 7) }
            }
            #expect(abs(sums.sum(row: row, col: col, radius: r) - brute) < 1e-9)
        }
    }

    /// Sub-pixel (x, y) and (row, column) are inverses for every orientation.
    @Test func orientationRoundTrip() {
        for o in [TileOrientation.pack, TileOrientation(swap: false, flipColumns: true, flipRows: false),
                  TileOrientation(swap: true, flipColumns: true, flipRows: true)] {
            for (x, y) in [(0, 0), (3, 9), (511, 2), (100, 400)] {
                let rc = o.rowCol(x: x, y: y)
                let back = o.subPixel(row: rc.row, col: rc.col)
                #expect(back.x == x && back.y == y)
            }
        }
    }

    /// Time per gapped tile (the framework asks for it): the whole Elnath tile is not in the fixture, so a 512-pixel
    /// tile with three diagonal strips stands in. Printed for the CI log; the bound only catches a runaway.
    @Test func timePerGappedTile() {
        let w = 512
        var tile = [UInt8](repeating: 0, count: w * w * 4)
        var planck = [Double](repeating: 0.3, count: w * w)
        for i in 0..<(w * w) {
            let row = i / w, col = i % w
            let v = UInt8(60 + (row * 3 + col) % 40)
            tile[4 * i] = v; tile[4 * i + 1] = v; tile[4 * i + 2] = v; tile[4 * i + 3] = 255
            planck[i] = 0.2 + 0.1 * Double(col) / Double(w)
            for c in [100, 260, 420] where abs(row + col / 2 - c) <= 6 {
                tile[4 * i] = 0; tile[4 * i + 1] = 0; tile[4 * i + 2] = 0
            }
        }
        let start = Date()
        let plan = DustGapFill.plan(tile, width: w)!
        let lookup = DustGapFill.planckLookup(plan, key: TileKey(.akari, order: 4, pixel: 1530))
        DustGapFill.fill(&tile, plan: plan, planck: planck, planckPixelWidth: 4)
        let seconds = Date().timeIntervalSince(start)
        print("DustGapFill: one gapped 512-pixel tile (\(plan.gapCount) gap, \(lookup.pixels.count) Planck lookups) in \(Int(seconds * 1000)) ms")
        #expect(seconds < 20)
    }
}
