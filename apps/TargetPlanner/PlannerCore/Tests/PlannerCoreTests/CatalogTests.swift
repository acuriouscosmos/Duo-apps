import Foundation
import Testing
@testable import PlannerCore

/// The app's bundled catalog, read from the repo (apps/TargetPlanner/Resources/targets.sqlite).
enum BundledCatalog {
    static let url = URL(filePath: #filePath)
        .deletingLastPathComponent()      // PlannerCoreTests
        .deletingLastPathComponent()      // Tests
        .deletingLastPathComponent()      // PlannerCore
        .deletingLastPathComponent()      // TargetPlanner
        .appending(path: "Resources/targets.sqlite")

    /// Home site's declination cut (spec: latitude − 90° + 30°).
    static let minDec = Site.home.observer.latitude - 90 + Site.home.horizon.minimum

    static func load(minDec: Double = -90) throws -> Catalog { try Catalog(url: url, minDec: minDec) }
}

@Suite struct CatalogTests {
    @Test func loadsWithAttribution() throws {
        let all = try BundledCatalog.load()
        #expect(all.targets.count > 14_000 && all.targets.count < 16_000, "rows \(all.targets.count)")
        #expect(all.attribution?.contains("OpenNGC by Mattia Verga") == true)
        #expect(Set(all.targets.map(\.id)).count == all.targets.count, "ids are unique")
    }

    @Test func declinationCut() throws {
        let cut = try BundledCatalog.load(minDec: BundledCatalog.minDec)
        #expect(cut.targets.allSatisfy { $0.decDeg >= BundledCatalog.minDec })
        #expect(cut.targets.count > 11_000 && cut.targets.count < 12_000, "rows \(cut.targets.count)")
    }

    @Test func crossMatches() throws {
        let c = try BundledCatalog.load()
        let crescent = try #require(c.target(id: "NGC6888"))
        #expect(crescent.aliases.contains("Sh2-105"))
        #expect(crescent.kind == .emission)
        // Sharpless Bright 3 (300 R) in the catalog; the survey measures about 336 R inside the outline.
        #expect(crescent.isSurveyMeasured)
        #expect(crescent.survey?.catalogHaR == 300)
        #expect(crescent.survey?.source == .nsns)
        #expect(try #require(crescent.haR) > 250 && (try #require(crescent.haR)) < 450)
        let m45 = try #require(c.target(id: "M45"))
        #expect(m45.aliases.contains("Mel22"))
        #expect(m45.commonName == "Pleiades")
        #expect(c.target(id: "M40") != nil)
        let veil = try #require(c.target(id: "NGC7000"))
        #expect(veil.aliases.contains("LBN373"))             // merged by catalog cross-reference
        let taurus = try #require(c.target(id: "LDN1495"))
        #expect(taurus.aliases.contains("B7") && taurus.aliases.contains("B211"))
        #expect(c.target(id: "B33")?.kind == .dark)
        #expect(c.targets.filter { $0.id.hasPrefix("M") && $0.id.dropFirst().allSatisfy(\.isNumber) }.count == 109)
    }

    @Test func surveyMeasurements() throws {
        let c = try BundledCatalog.load()
        let measured = c.targets.filter(\.isSurveyMeasured)
        #expect(measured.count > 900, "measured \(measured.count)")
        // Every measured target carries its survey row, and NSNS rows sit north of about -16 deg.
        #expect(measured.allSatisfy { $0.survey != nil })
        #expect(c.targets.filter { $0.survey?.source == .nsns }.allSatisfy { $0.decDeg > -20 })
        // The Veil (western arc) is [SII]-strong: the survey ratio is well measured and above HII-region levels.
        let veil = try #require(c.target(id: "NGC6960"))
        #expect(SIIRatio.resolve(veil).source == .survey)
        #expect(SIIRatio.resolve(veil).ratio > 0.25)
        // NSNS uncatalogued objects are in the catalog.
        #expect(c.target(id: "NSNS-H010.5")?.kind == .emission)
        #expect(c.attribution?.contains("Northern Sky Narrowband Survey") == true)
    }

    @Test func greenRemnants() throws {
        let c = try BundledCatalog.load()
        // Green's remnants merge into their optical entries and turn those into remnants.
        #expect(c.target(id: "IC443")?.kind == .snr)
        #expect(c.target(id: "Sh2-240")?.kind == .snr)
        #expect(c.search("cygnus loop").contains { $0.id == "Sh2-103" })
        // A radio-only remnant on the plane's glow keeps the guess instead of the plane's brightness.
        let radio = try #require(c.target(id: "G83.0-0.3"))
        #expect(radio.isRadioRemnant && !radio.isSurveyMeasured && (radio.haR ?? 0) <= 10)
        // One with its own light (the Monoceros Loop) is measured above its surroundings.
        let mono = try #require(c.target(id: "G205.5+0.5"))
        #expect(mono.isRadioRemnant && mono.isSurveyMeasured && (mono.haR ?? 0) > 20)
        #expect(c.targets.filter(\.isRadioRemnant).count > 250)
        #expect(c.attribution?.contains("Green") == true)
    }

    @Test func searchFindsAliasesAndCommonNames() throws {
        let c = try BundledCatalog.load()
        #expect(c.search("sh2 105").contains { $0.id == "NGC6888" })
        #expect(c.search("california").contains { $0.id == "NGC1499" })
        #expect(c.search("NGC 7000").first?.id == "NGC7000")
        #expect(Target.display("NGC6888") == "NGC 6888")
        #expect(Target.display("Sh2-105") == "Sh2-105")
    }
}
