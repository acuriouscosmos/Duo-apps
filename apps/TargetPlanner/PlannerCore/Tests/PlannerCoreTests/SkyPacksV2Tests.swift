import Foundation
import Testing
@testable import PlannerCore

/// Cleaned v2 packs (2026-12-20): order 6 in the region files, the order-5-then-6 queue, moving from v1 files
/// without a blank map, and the raw survey switch turned off once on saved maps.
@Suite struct SkyPacksV2Tests {
    private func v2() throws -> PackManifest {
        try JSONDecoder().decode(PackManifest.self, from: Fixture.data("sky/manifest-v2.json"))
    }

    private func v1() throws -> PackManifest {
        try JSONDecoder().decode(PackManifest.self, from: Fixture.data("sky/manifest.json"))
    }

    @Test func releaseAndManifest() throws {
        #expect(SkyTileRelease.tag == "skytiles-nsns-dr0.2-v2")
        #expect(SkyTileRelease.legacyTags == ["skytiles-nsns-dr0.2-v1"])
        let m = try v2()
        #expect(m.cleaning != nil && m.deepestOrder == 6)
        #expect(try v1().cleaning == nil)
        #expect(DetailPlan.files(m, order: 5).count == 36 && DetailPlan.files(m, order: 6).count == 36)
        #expect(DetailPlan.fineFiles(m).count == 72 && DetailPlan.detailFiles(m).count == 36)
        // The first download stays orders 0 to 4.
        #expect(m.files.filter(\.firstDownload).allSatisfy { ($0.orders.max() ?? 9) <= 4 })
    }

    @Test func orderSixCoverage() throws {
        let m = try v2()
        let inRegion = TileKey(order: 6, pixel: Int64(m.coverageOrder3.first { $0 >> 4 == 0 }!) << 6)
        let to5 = PackCoverage(manifest: m, verified: ["base.sqlite", "region-00.sqlite", "region-00-o5.sqlite"])
        #expect(to5.deepestOrder(for: inRegion) == 5 && to5.deepestAnywhere == 5)
        let to6 = PackCoverage(manifest: m, verified: ["base.sqlite", "region-00.sqlite", "region-00-o5.sqlite",
                                                       "region-00-o6.sqlite"])
        #expect(to6.deepestOrder(for: inRegion) == 6 && to6.deepestAnywhere == 6)
        // Order 6 without order 5 (a deleted or failed order-5 file) still draws order 6, and order 5 from the
        // detail file's order 4.
        let only6 = PackCoverage(manifest: m, verified: ["base.sqlite", "region-00.sqlite", "region-00-o6.sqlite"])
        #expect(only6.deepestOrder(for: inRegion) == 6 && only6.deepestOrder(for: inRegion.ancestor(at: 5)) == 4)
    }

    @Test func fineQueueOrderFiveThenSix() throws {
        let m = try v2()
        let size = SIMD2(466.0, 678.0)
        let near = SkyCamera(ra: 314.1, dec: 31.7, degreesPerPoint: 2.0 / 466).view(size: size)
        let home = DetailPlan.region(of: SkyFrames.vector(ra: 314.1, dec: 31.7))
        let at5 = DetailPlan.fineQueue(m, verified: [], view: near, order: 5)
        #expect(!at5.isEmpty && at5.allSatisfy { $0.orders == [5] })
        let at6 = DetailPlan.fineQueue(m, verified: [], view: near, order: 6)
        #expect(at6.count == 2 * at5.count)
        #expect(at6[0].orders == [5] && at6[1].orders == [6])
        #expect(Int64(at6[0].regionOrder1Pixel!) == home && Int64(at6[1].regionOrder1Pixel!) == home)
        let after5 = DetailPlan.fineQueue(m, verified: Set(at5.map(\.name)), view: near, order: 6)
        #expect(after5.allSatisfy { $0.orders == [6] } && after5.count == at5.count)
        // "Finest everywhere" queues the order-6 files too, each after its region's order-5 file.
        let all = DetailPlan.queue(m, verified: [], near: SkyFrames.vector(ra: 314.1, dec: 31.7), fine: true)
        #expect(all.count == 36 + 72)
        let fine = Array(all.dropFirst(36))
        for r in Set(fine.compactMap(\.regionOrder1Pixel)) {
            let i5 = fine.firstIndex { $0.regionOrder1Pixel == r && $0.orders == [5] }!
            let i6 = fine.firstIndex { $0.regionOrder1Pixel == r && $0.orders == [6] }!
            #expect(i5 < i6)
        }
        #expect(DetailPlan.files(m, region: home, fine: true).map(\.orders) == [[5], [6]])
    }

    @Test func legacyFilesStandInUntilReplaced() throws {
        let m = try v2()
        let legacy: Set = ["base.sqlite", "region-00.sqlite", "region-00-o5.sqlite", "region-99.sqlite"]
        // Nothing of v2 yet: every legacy file the new release also names stands in.
        #expect(PackMigration.standIns(m, verified: [], legacy: legacy)
                == ["base.sqlite", "region-00.sqlite", "region-00-o5.sqlite"])
        #expect(PackMigration.toDelete(m, verified: [], legacy: legacy) == ["region-99.sqlite"])
        // The v2 base verified: the v1 base goes, the region files still stand in.
        let v = Set(["base.sqlite"])
        #expect(PackMigration.standIns(m, verified: v, legacy: legacy) == ["region-00.sqlite", "region-00-o5.sqlite"])
        #expect(PackMigration.toDelete(m, verified: v, legacy: legacy) == ["base.sqlite", "region-99.sqlite"])
        // Replacements: what was on the phone before is fetched again, detail before fine.
        let r = PackMigration.replacements(m, standIns: ["region-00-o5.sqlite", "region-00.sqlite", "base.sqlite"])
        #expect(r.map(\.name) == ["base.sqlite", "region-00.sqlite", "region-00-o5.sqlite"])
        // Coverage from v2 files and stand-ins together (same names, same orders).
        let cov = PackCoverage(manifest: m, verified: v.union(PackMigration.standIns(m, verified: v, legacy: legacy)))
        let inRegion = TileKey(order: 6, pixel: Int64(m.coverageOrder3.first { $0 >> 4 == 0 }!) << 6)
        #expect(cov.deepestOrder(for: inRegion) == 5)
    }

    @Test func rawSurveySwitchOffOnce() throws {
        #expect(!SkyMapSettings().surveyDetail && SkyMapSettings.currentVersion == 3)
        // A version 2 map with the survey route on: turned off once; its camera and other switches stay.
        let v2 = Data(#"{"surveyDetail":true,"version":2,"cellularPacks":true,"showEquatorialGrid":false,"camera":{"degreesPerPoint":0.005,"latitude":31.7,"longitude":314.1,"mode":"equatorial"}}"#.utf8)
        let a = try JSONDecoder().decode(SkyMapSettings.self, from: v2)
        #expect(!a.surveyDetail && a.cellularPacks && !a.showEquatorialGrid && a.version == 3)
        #expect(a.camera == SkyCamera(ra: 314.1, dec: 31.7, degreesPerPoint: 0.005))
        // Switched on again after the update: it stays on.
        let v3 = Data(#"{"surveyDetail":true,"version":3}"#.utf8)
        #expect(try JSONDecoder().decode(SkyMapSettings.self, from: v3).surveyDetail)
        var s = SkyMapSettings()
        s.surveyDetail = true
        #expect(try JSONDecoder().decode(SkyMapSettings.self, from: JSONEncoder().encode(s)).surveyDetail)
    }
}
