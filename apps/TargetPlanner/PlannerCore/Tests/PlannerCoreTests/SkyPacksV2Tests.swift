import Foundation
import Testing
@testable import PlannerCore

/// v2 packs (2026-12-20, star specks removed): same file names and orders as v1, moving from v1 files without a
/// blank map, and the speck switch arriving on once.
@Suite struct SkyPacksV2Tests {
    /// v2 names the same files as v1 (base.sqlite, region-NN.sqlite, region-NN-o5.sqlite), so v1's manifest serves.
    private func manifest() throws -> PackManifest {
        try JSONDecoder().decode(PackManifest.self, from: Fixture.data("sky/manifest.json"))
    }

    @Test func release() {
        #expect(SkyTileRelease.tag == "skytiles-nsns-dr0.2-v2")
        #expect(SkyTileRelease.legacyTags == ["skytiles-nsns-dr0.2-v1"])
        #expect(!SkyTileRelease.legacyTags.contains(SkyTileRelease.tag))
    }

    @Test func legacyFilesStandInUntilReplaced() throws {
        let m = try manifest()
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
        let inRegion = TileKey(order: 5, pixel: Int64(m.coverageOrder3.first { $0 >> 4 == 0 }!) << 4)
        #expect(cov.deepestOrder(for: inRegion) == 5)
        // Everything replaced: nothing stands in, every legacy file goes.
        let all = Set(m.files.map(\.name))
        #expect(PackMigration.standIns(m, verified: all, legacy: legacy).isEmpty)
        #expect(PackMigration.toDelete(m, verified: all, legacy: legacy) == legacy)
    }

    @Test func speckSwitchOnOnce() throws {
        #expect(SkyMapSettings().removeStarSpecks && SkyMapSettings.currentVersion == 3)
        // A version 2 map: the switch arrives on; its camera and other switches stay.
        let v2 = Data(#"{"surveyDetail":false,"version":2,"cellularPacks":true,"showEquatorialGrid":false,"camera":{"degreesPerPoint":0.005,"latitude":31.7,"longitude":314.1,"mode":"equatorial"}}"#.utf8)
        let a = try JSONDecoder().decode(SkyMapSettings.self, from: v2)
        #expect(a.removeStarSpecks && !a.surveyDetail && a.cellularPacks && !a.showEquatorialGrid && a.version == 3)
        #expect(a.camera == SkyCamera(ra: 314.1, dec: 31.7, degreesPerPoint: 0.005))
        // Switched off after the update: it stays off.
        let v3 = Data(#"{"removeStarSpecks":false,"version":3}"#.utf8)
        #expect(try !JSONDecoder().decode(SkyMapSettings.self, from: v3).removeStarSpecks)
        var s = SkyMapSettings()
        s.removeStarSpecks = false
        #expect(try !JSONDecoder().decode(SkyMapSettings.self, from: JSONEncoder().encode(s)).removeStarSpecks)
    }
}
