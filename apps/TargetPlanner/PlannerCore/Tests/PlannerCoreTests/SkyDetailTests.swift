import Foundation
import Testing
@testable import PlannerCore

/// Sky map Phase C: pack coverage, the detail download order, the order-6 lookup tables, the cache, the line
/// switches and Brightness, and the Phase C settings file (palettes and line sliders: SkyPaletteTests).
@Suite struct SkyDetailTests {
    private func manifest() throws -> PackManifest {
        try JSONDecoder().decode(PackManifest.self, from: Fixture.data("sky/manifest.json"))
    }

    @Test func coverageFollowsInstalledPacks() throws {
        let m = try manifest()
        let none = PackCoverage(manifest: m, verified: [])
        #expect(none.deepestOrder(for: TileKey(order: 5, pixel: 0)) == -1)
        let baseOnly = PackCoverage(manifest: m, verified: ["base.sqlite"])
        #expect(baseOnly.deepestOrder(for: TileKey(order: 5, pixel: 0)) == 2)
        #expect(baseOnly.deepestOrder(for: TileKey(order: 1, pixel: 7)) == 1)
        #expect(baseOnly.deepestAnywhere == 2)

        // Region 0 at orders 3–4, then order 5 too.
        let withRegion = PackCoverage(manifest: m, verified: ["base.sqlite", "region-00.sqlite"])
        let inRegion = TileKey(order: 6, pixel: Int64(m.coverageOrder3.first { $0 >> 4 == 0 }!) << 6)
        #expect(withRegion.deepestOrder(for: inRegion) == 4)
        #expect(withRegion.deepestOrder(for: inRegion.ancestor(at: 3)) == 3)
        let fine = PackCoverage(manifest: m, verified: ["base.sqlite", "region-00.sqlite", "region-00-o5.sqlite"])
        #expect(fine.deepestOrder(for: inRegion) == 5)
        #expect(fine.deepestAnywhere == 5)
        // Another region stays at the base pack's order 2.
        let elsewhere = TileKey(order: 5, pixel: Int64(m.coverageOrder3.first { $0 >> 4 == 5 }!) << 4)
        #expect(fine.deepestOrder(for: elsewhere) == 2)
        // Outside the survey's footprint the base pack is all there is.
        let outside = (0..<Int64(768)).first { !m.coverageOrder3.contains($0) && $0 >> 4 == 0 }
        if let outside {
            #expect(fine.deepestOrder(for: TileKey(order: 5, pixel: outside << 4)) == 2)
            #expect(!fine.surveyCovers(TileKey(order: 6, pixel: outside << 6)))
        }
    }

    @Test func detailQueueNearestFirstSkipsVerified() throws {
        let m = try manifest()
        let detail = DetailPlan.detailFiles(m)
        let fine = DetailPlan.fineFiles(m)
        #expect(detail.count == 36 && fine.count == 36)
        #expect(detail.allSatisfy { $0.orders == [3, 4] } && fine.allSatisfy { $0.orders == [5] })
        #expect(DetailPlan.bytes(detail) == m.bytesToOrder4 - m.baseFile!.bytes)

        // Centre on the North America Nebula: its region comes first, then nearer regions before farther ones.
        let nan = SkyFrames.vector(ra: 314.75, dec: 44.3)
        let q = DetailPlan.queue(m, verified: [], near: nan)
        #expect(q.count == 36)
        #expect(Int64(q[0].regionOrder1Pixel!) == DetailPlan.region(of: nan))
        let angles = q.dropFirst().map { HEALPix.cap(pixel: Int64($0.regionOrder1Pixel!), order: 1).angle(to: nan) }
        #expect(zip(angles, angles.dropFirst()).allSatisfy { $0 <= $1 + 1e-12 })

        // Verified files drop out; fine adds the order-5 files after the detail ones.
        let done = Set(q.prefix(5).map(\.name))
        let rest = DetailPlan.queue(m, verified: done, near: nan, fine: true)
        #expect(rest.count == 31 + 36)
        #expect(rest.prefix(31).allSatisfy { $0.firstDownload } && rest.dropFirst(31).allSatisfy { !$0.firstDownload })
        #expect(Set(rest.map(\.name)).isDisjoint(with: done))
    }

    @Test func fineQueueOnlyWhenZoomedIn() throws {
        let m = try manifest()
        let size = SIMD2(466.0, 678.0)
        let near = SkyCamera(ra: 314.1, dec: 31.7, degreesPerPoint: 2.0 / 466).view(size: size)
        let wide = SkyCamera(ra: 314.1, dec: 31.7, degreesPerPoint: 40.0 / 466).view(size: size)
        #expect(DetailPlan.fineQueue(m, verified: [], view: wide, order: 4).isEmpty)
        let q = DetailPlan.fineQueue(m, verified: [], view: near, order: 6)
        #expect(!q.isEmpty && q.allSatisfy { !$0.firstDownload })
        #expect(Int64(q[0].regionOrder1Pixel!) == DetailPlan.region(of: SkyFrames.vector(ra: 314.1, dec: 31.7)))
        #expect(DetailPlan.fineQueue(m, verified: Set(q.map(\.name)), view: near, order: 6).isEmpty)
    }

    @Test func surveyURLsAndLookupTables() throws {
        let url = SurveyTiles.url(.oxygen, pixel: 12_345)
        #expect(url.absoluteString == "https://dc.g-vo.org/nsns/q/oiii8/hips/Norder6/Dir10000/Npix12345.png")
        #expect(SurveyTiles.url(.sulfur, pixel: 7, host: 1).absoluteString
                == "https://www.simg.de/nebulae3/dr0_2/sii8/Norder6/Dir0/Npix7.png")

        let lut = try JSONDecoder().decode(SurveyLUT.self, from: Fixture.data("sky/survey-lut.json"))
        for line in EmissionLine.allCases {
            let table = try #require(lut.rayleigh[line.packKey])
            #expect(table.count == 256)
            #expect(zip(table, table.dropFirst()).allSatisfy { $0 <= $1 })
            let codes = lut.remap(line, to: .nsns)
            #expect(codes.count == 256)
            #expect(zip(codes, codes.dropFirst()).allSatisfy { $0 <= $1 })
            #expect(codes.allSatisfy { $0 >= 1 })      // never "no data"
            // Mid-table: the pack code decodes back to within one pack step of the survey's rayleighs.
            for code in stride(from: 40, to: 200, by: 20) {
                let r = table[code]
                let back = EmissionCurve.nsns.rayleighs(code: codes[code], line)!
                let step = EmissionCurve.nsns.rayleighs(code: codes[code] &+ 1, line)! - back
                #expect(abs(back - r) <= step)
            }
        }
        // A short table gives "no data" rather than a crash.
        #expect(SurveyLUT(rayleigh: ["halpha": [1, 2]]).remap(.hydrogen, to: .nsns).allSatisfy { $0 == 0 })
    }

    @Test func cacheEvictsOldestUsedFirst() {
        let t = Date(timeIntervalSince1970: 1_000_000)
        let entries = (0..<10).map { TileCache.Entry(name: "t\($0)", bytes: 100, lastUsed: t.addingTimeInterval(Double(10 - $0))) }
        #expect(TileCache.victims(entries, cap: 1_000).isEmpty)
        let v = TileCache.victims(entries, cap: 750)
        #expect(v.map(\.name) == ["t9", "t8", "t7"])
        #expect(TileCache.victims(entries, cap: 0).count == 10)
    }

    @Test func paletteFollowsTheLineSwitches() {
        // Palettes are chosen now (SkyPaletteTests); the switches still decide which lines add colour.
        #expect(EmissionMixing.mix(.hoo, on: [.hydrogen, .oxygen]).columns == [.hydrogen: SIMD3(1, 0, 0), .oxygen: SIMD3(0, 1, 1)])
        let sho = EmissionMixing.mix(.sho, on: Set(EmissionLine.allCases)).columns
        #expect(sho[.sulfur] == SIMD3(1, 0, 0) && sho[.hydrogen] == SIMD3(0, 1, 0) && sho[.oxygen] == SIMD3(0, 0, 1))
        for palette in EmissionPalette.allCases {
            for line in EmissionLine.allCases where palette != .hoo || line != .sulfur {
                let one = EmissionMixing.mix(palette, on: [line]).columns
                #expect(one.count == 1 && one[line] == EmissionDisplay.ownColour(line))
            }
            #expect(EmissionMixing.mix(palette, on: []).drawn.isEmpty)
            // Every combination: only lines that are on add colour, and every one that is on does (HOO: no sulfur).
            for mask in 1..<8 {
                let on = Set(EmissionLine.allCases.enumerated().filter { mask & (1 << $0.offset) != 0 }.map(\.element))
                let expected = palette == .hoo ? on.subtracting([.sulfur]) : on
                #expect(EmissionMixing.mix(palette, on: on).drawn == expected)
                #expect(!EmissionMixing.description(palette, on: on).isEmpty)
            }
        }
    }

    @Test func brightnessMovesBlackAndGain() {
        for line in EmissionLine.allCases {
            let mid = EmissionDisplay.stretch(line, brightness: 0.5)
            #expect(mid == EmissionDisplay.base[line])
            var last = EmissionDisplay.stretch(line, brightness: 0)
            for b in stride(from: 0.1, through: 1.0, by: 0.1) {
                let s = EmissionDisplay.stretch(line, brightness: b)
                #expect(s.white < last.white && s.black < last.black && s.soft < last.soft)
                #expect(s.black < s.white)
                last = s
            }
        }
        #expect(abs(EmissionDisplay.gain(0) - 0.25) < 1e-12 && abs(EmissionDisplay.gain(1) - 4) < 1e-12)
        #expect(EmissionDisplay.gain(-3) == EmissionDisplay.gain(0))
    }

    @Test func settingsFilesOldAndNew() throws {
        let c = try JSONDecoder().decode(SkyMapSettings.self, from: Fixture.data("saved/skymap-c.json"))
        #expect(c.lines == [.oxygen, .sulfur] && c.brightness == 0.8 && c.detailDownload == .accepted)
        #expect(c.cellularPacks && !c.surveyDetail && c.cacheCapMB == 1000)
        #expect(c.camera == SkyCamera(ra: 314.1, dec: 31.7, degreesPerPoint: 0.005))
        // From before palettes: sulfur on gives SHO, every line slider at the middle.
        #expect(c.palette == .sho && EmissionLine.allCases.allSatisfy { c.level($0) == 0.5 })
        // Phase B files: HOO, middle Brightness, not asked about detail.
        let b2 = try JSONDecoder().decode(SkyMapSettings.self, from: Fixture.data("saved/skymap-b2.json"))
        #expect(b2.lines == [.hydrogen, .oxygen] && b2.brightness == 0.5 && b2.detailDownload == .notAsked)
        #expect(!b2.cellularPacks && b2.surveyDetail && b2.cacheCapMB == TileCache.defaultCapMB)
        #expect(b2.palette == .hoo && !b2.levelsMoved)
        let off = try JSONDecoder().decode(SkyMapSettings.self, from: Data(#"{"showEmission":false,"version":2}"#.utf8))
        #expect(off.lines.isEmpty)
        let clamp = try JSONDecoder().decode(SkyMapSettings.self, from: Data(#"{"brightness":7,"cacheCapMB":-1}"#.utf8))
        #expect(clamp.brightness == 1 && clamp.cacheCapMB == TileCache.defaultCapMB)
        var s = SkyMapSettings()
        s.lines = [.sulfur]
        s.detailDownload = .everything
        s.brightness = 0.3
        let again = try JSONDecoder().decode(SkyMapSettings.self, from: JSONEncoder().encode(s))
        #expect(again == s && again.detailDownload.downloads && !SkyMapSettings.DetailChoice.declined.downloads)
    }
}

extension PackManifest {
    /// Base plus the first-download region files (orders 0–4 on this release).
    var bytesToOrder4: Int64 { files.filter(\.firstDownload).reduce(0) { $0 + $1.bytes } }
}
