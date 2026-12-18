import Foundation
import Testing
@testable import PlannerCore

/// Audit package 2 (catalog data pass), against the bundled catalog the sky-data job rebuilt.
@Suite struct CatalogDataPassTests {
    static let catalog = Result { try BundledCatalog.load() }

    private func target(_ id: String) throws -> Target {
        try #require(try Self.catalog.get().target(id: id), "\(id) missing")
    }

    /// B9: a merged nebula keeps the larger extent (IC 1396 had its 14′ cluster size, Sh2-131 is 170′).
    @Test func mergedNebulaeKeepTheirExtent() throws {
        let ic1396 = try target("IC1396")
        #expect(ic1396.majArcmin >= 100, "IC1396 \(ic1396.majArcmin)′")
        #expect(ic1396.kind != .reflection, "an H II region holding vdB 142 stays emission")
        #expect(try target("IC1805").majArcmin >= 100, "Heart Nebula")
        // B16 and the shape mix behind it: NGC 1980's 9.3′ cluster had LBN 977's 180′ minor axis.
        #expect(try target("NGC1980").minArcmin < 30)
    }

    /// B16: no row has its axes inverted.
    @Test func axesAreOrdered() throws {
        let bad = try Self.catalog.get().targets.filter { $0.minArcmin > $0.majArcmin + 1e-9 }
        #expect(bad.isEmpty, "\(bad.prefix(5).map(\.id))")
    }

    /// B10: van den Bergh reflection nebulae typed as emission. Faint in the survey: reflection, no line values;
    /// bright in it: keeps its lines and carries a broadband brightness too.
    @Test func reflectionNebulae() throws {
        let ghost = try target("Sh2-136")
        #expect(ghost.kind == .reflection && ghost.haR == nil && ghost.sbV != nil)
        let iris = try target("NGC7023")
        #expect(iris.hasContinuum && iris.sbV != nil)
    }

    /// D6: common names; D7: targets the catalogs missed.
    @Test func namesAndAddedTargets() throws {
        let c = try Self.catalog.get()
        #expect(c.search("Heart Nebula").contains { $0.id == "IC1805" })
        #expect(c.search("Squid").contains { $0.id == "Ou4" })
        #expect(c.search("Headphone").contains { $0.id == "JnEr1" })
        #expect(c.search("IC 1318").contains { $0.id == "Sh2-108" })
        #expect(c.search("Abell 85").contains { $0.id == "G116.9+0.2" })
        let squid = try target("Ou4")
        #expect(squid.kind == .emission && squid.majArcmin >= 60)
        #expect(c.target(id: "HFG1")?.kind == .pn)
    }

    /// D1/D2: the new survey columns load (outline fits and backgrounds come from the sky-data job).
    @Test func surveyColumnsLoad() throws {
        let c = try Self.catalog.get()
        let fitted = c.targets.filter { $0.fittedOutline != nil }
        #expect(fitted.count > 100, "fitted outlines \(fitted.count)")
        #expect(fitted.allSatisfy { $0.majArcmin >= 10 })
        #expect(c.targets.contains { $0.survey?.haBackgroundR != nil })
        #expect(c.targets.filter(\.isAngleFromSurvey).allSatisfy { $0.paDeg != nil && $0.fittedOutline?.quality == .good })
        let crescent = try target("NGC6888")
        #expect(crescent.survey?.haP90R ?? 0 >= crescent.survey?.haMedianR ?? .infinity)
    }
}
