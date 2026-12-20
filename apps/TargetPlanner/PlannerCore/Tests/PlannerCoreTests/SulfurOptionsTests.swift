import Foundation
import Testing
@testable import PlannerCore

/// Sulfur options A + C (2026-12-20; options review https://claude.ai/artifact/UaaC7fsGrMCgtMPkawSkpq): sulfur in
/// rayleighs in its own right, the ratio above the surroundings, peak sulfur, published values for the south.
@Suite struct SulfurOptionsTests {
    /// CTB 1 (G116.9+0.2) as the catalog has it: a radio remnant whose Hα excess the survey can't separate (S/N 2.6),
    /// so Hα keeps the 10 R guess, but whose sulfur excess is measured at S/N 7.8.
    static func ctb1() -> Target {
        let s = SurveyEmission(source: .nsns, haR: 17.9, oiiiR: 1, siiR: 16.66, haSNR: 2.64, oiiiSNR: 0.5, siiSNR: 7.81,
                               haMedianR: 15, haBackgroundR: 33.58, oiiiBackgroundR: 2, siiBackgroundR: 10.37,
                               haP90R: 40, siiMedianR: 14, siiP90R: 32.8)
        return Target(id: "G116.9+0.2", commonName: "CTB 1", kind: .snr, raDeg: 359.8, decDeg: 62.4, majArcmin: 34,
                      haR: 10, confidence: "default", survey: s)
    }

    /// An optical nebula with Hα and sulfur well measured, and a ring around it.
    static func nebula(ha: Double, haBg: Double, sii: Double, siiBg: Double, id: String = "N") -> Target {
        let s = SurveyEmission(source: .nsns, haR: ha, oiiiR: 1, siiR: sii, haSNR: 50, oiiiSNR: 1, siiSNR: 20,
                               haMedianR: ha * 0.9, haBackgroundR: haBg, oiiiBackgroundR: 1, siiBackgroundR: siiBg,
                               haP90R: ha * 2, siiMedianR: sii * 0.9, siiP90R: sii * 3)
        return Target(id: id, kind: .snr, raDeg: 312, decDeg: 30.7, majArcmin: 60, haR: ha, oiiiRatio: 0.1,
                      confidence: "measured", survey: s)
    }

    // A: sulfur counts without a ratio against Hα.
    @Test func sulfurMeasuredWithoutHydrogenRatio() throws {
        let t = Self.ctb1()
        #expect(t.survey?.siiRatio == nil)
        #expect(t.surveySulfurR == 16.66)
        let resolved = SIIRatio.resolve(t)
        #expect(resolved.source == .survey && !resolved.isLimit && abs(resolved.ratio - 1.666) < 1e-9)
        let l = try #require(t.lineIntensities)
        #expect(abs(l.siiR - 16.66) < 1e-9 && l.kind(.sulfur) == .measured && l.kind(.hydrogen) == .estimate)
        // The model sees the measured sulfur too.
        #expect(abs(t.signal(options: EstimateOptions()).siiRatio - 1.666) < 1e-9)
        // The ratio is the least it can be: sulfur over Hα's 3σ ceiling (3 × 17.9 / 2.64 = 20.3).
        let r = try #require(t.sulfurRatio)
        #expect(r.basis == .atLeast && abs(r.value - 16.66 / (3 * 17.9 / 2.64)) < 1e-9)
        #expect(r.text == "at least 0.82")
        #expect(t.lineTags == [.sulfurRich])
        #expect(t.lineSummary?.hasPrefix("Hydrogen-alpha very faint (estimate), oxygen about") == true
                && t.lineSummary?.hasSuffix(" of it, sulfur 17 rayleighs") == true, "\(t.lineSummary ?? "")")
        // The target page shows its numbers, peak sulfur included.
        let stats = t.lineStatistics
        #expect(stats.count == 3 && stats[2].kind == .measured && stats[2].brightParts == 32.8)
        #expect(stats[0].kind == .estimate)
    }

    // A: Hα detected but under S/N 5: its ceiling is the mean plus 2σ.
    @Test func hydrogenCeilingBetweenThreeAndFiveSigma() throws {
        let s = SurveyEmission(source: .nsns, haR: 47.16, siiR: 14.42, haSNR: 3.02, siiSNR: 5.42)
        let expected: Double = 47.16 + 2 * 47.16 / 3.02
        let ceiling = try #require(s.haCeilingR)
        #expect(abs(ceiling - expected) < 1e-9)
        #expect(s.siiDetectedR == 14.42)
    }

    // A: lone sulfur above Hα's ceiling is a star-removal artefact; small planetaries keep catalog values.
    @Test func implausibleLoneSulfurDropped() {
        // Sh2-186: Hα 1.2 R at S/N 0.8 (ceiling 4.5 R), sulfur 24.6 R at S/N 22.
        let s = SurveyEmission(source: .nsns, haR: 1.214, siiR: 24.58, haSNR: 0.81, siiSNR: 22.44)
        let sh2 = Target(id: "Sh2-186", kind: .emission, raDeg: 75, decDeg: 39, majArcmin: 1, haR: 4.5,
                         confidence: "measured", survey: s)
        #expect(s.siiDetectedR == nil && sh2.surveySulfurR == nil)
        #expect(SIIRatio.resolve(sh2).source == .typeDefault && sh2.sulfurRatio == nil && sh2.lineTags.isEmpty)
        // A planetary under 1′ whose Hα the survey doesn't set: its lone sulfur doesn't count, even when plausible.
        let pnSurvey = SurveyEmission(source: .nsns, haR: 13.1, siiR: 5, haSNR: 0.32, siiSNR: 3.3)
        let pn = Target(id: "NGC6741", kind: .pn, raDeg: 287, decDeg: -0.5, majArcmin: 0.1, haR: 74_000,
                        confidence: "derived", survey: pnSurvey)
        #expect(pnSurvey.siiDetectedR == 5 && pn.surveySulfurR == nil)
    }

    // A: the ratio above the surroundings where Hα stands out; the outline ratio elsewhere.
    @Test func ratioAboveSurroundings() throws {
        // Western Veil-like: outline 35 / 100 = 0.35, above the ring 30 / 50 = 0.60.
        let veil = Self.nebula(ha: 100, haBg: 50, sii: 35, siiBg: 5)
        let r = try #require(veil.sulfurRatio)
        #expect(r.basis == .aboveSurroundings && abs(r.value - 0.6) < 1e-9 && abs((r.outlineValue ?? 0) - 0.35) < 1e-9)
        #expect(r.ownSulfurR == 30 && r.text == "0.60 above the surroundings (0.35 over the outline)")
        #expect(veil.lineTags.contains(.sulfurRich))
        #expect(veil.lineSummary?.hasSuffix("sulfur 60% above the surroundings") == true, "\(veil.lineSummary ?? "")")
        // Rows, sorts and the model keep the outline mean in rayleighs.
        #expect(abs((veil.lineIntensities?.siiR ?? 0) - 35) < 1e-9)
        #expect(abs(SIIRatio.resolve(veil).ratio - 0.35) < 1e-9)
        // Hα only 20% over its ring: the outline ratio stands.
        let flat = Self.nebula(ha: 60, haBg: 50, sii: 35, siiBg: 30)
        let f = try #require(flat.sulfurRatio)
        #expect(f.basis == .outline && abs(f.value - 35.0 / 60) < 1e-9)
        // ...and with under 3 rayleighs of its own sulfur it isn't Sulfur-rich (LBN 769, Sh2-91 on the old rule).
        #expect(f.ownSulfurR == 5)
        #expect(Self.nebula(ha: 12, haBg: 10, sii: 5, siiBg: 3.5).lineTags.isEmpty)
        // A radio remnant's values are already the excess: no second subtraction.
        let radioSurvey = SurveyEmission(source: .nsns, haR: 20, siiR: 10, haSNR: 10, siiSNR: 8, haBackgroundR: 30,
                                         siiBackgroundR: 6)
        let radio = Target(id: "G65.3+5.7", kind: .snr, raDeg: 290, decDeg: 31, majArcmin: 300, haR: 20,
                           confidence: "measured", survey: radioSurvey)
        let rr = try #require(radio.sulfurRatio)
        #expect(rr.basis == .aboveSurroundings && abs(rr.value - 0.5) < 1e-9 && rr.outlineValue == nil && rr.ownSulfurR == 10)
    }

    // A: Hα a class guess earns no sulfur tag (a planetary under 1′), as before.
    @Test func noTagOnGuessedHydrogen() {
        let s = SurveyEmission(source: .nsns, haR: 141, siiR: 64, haSNR: 40, siiSNR: 20, haBackgroundR: 3, siiBackgroundR: 2)
        let pn = Target(id: "Abell14", kind: .pn, raDeg: 82, decDeg: 10.5, majArcmin: 0.5, haR: 30, confidence: "default",
                        survey: s)
        #expect(pn.isSulfurRich && pn.lineTags.isEmpty)
    }

    // The Sulfur II sort on peak or mean (Jake, 2026-12-20: a toggle).
    @Test func sulfurSortPeakOrMean() {
        // Broad: mean 40, peak 120. Filamentary: mean 30, peak 200. Lagoon: published 0.13 × 1000 = 130, no peak.
        let broad = Self.nebula(ha: 200, haBg: 20, sii: 40, siiBg: 5, id: "Broad")
        let filament = Self.nebula(ha: 150, haBg: 20, sii: 30, siiBg: 5, id: "Filament")
        let filamentPeak = SurveyEmission(source: .nsns, haR: 150, siiR: 30, haSNR: 50, siiSNR: 20, haBackgroundR: 20,
                                          siiBackgroundR: 5, siiP90R: 200)
        let fil = Target(id: "Filament", kind: .snr, raDeg: 312, decDeg: 30.7, majArcmin: 60, haR: 150,
                         confidence: "measured", survey: filamentPeak)
        // A published value has no peak: it sorts on its mean.
        let lagoon = Target(id: "M8", kind: .emission, raDeg: 270.9, decDeg: -24.4, majArcmin: 45, haR: 1000,
                            confidence: "measured", survey: SurveyEmission(source: .finkbeiner, haR: 1000))
        #expect(broad.sulfurPeakR == 120 && fil.sulfurPeakR == 200 && lagoon.sulfurPeakR == nil)
        #expect(filament.sulfurPeakR == 90)
        let rows = [broad, fil, lagoon].map {
            Scorer.score($0, track: ScorerFactorTests.track(), rig: .fra400, flag: nil, moonIllumination: 0)
        }
        #expect(TargetList.sorted(rows, by: .sulfur).map(\.target.id) == ["M8", "Broad", "Filament"])
        #expect(TargetList.sorted(rows, by: .sulfur, sulfurPeak: true).map(\.target.id) == ["Filament", "M8", "Broad"])
    }

    // C: published values south of the survey.
    @Test func southernPublishedValues() throws {
        let lagoon = Target(id: "M8", aliases: ["NGC6523", "Sh2-25"], kind: .emission, raDeg: 270.9, decDeg: -24.4,
                            majArcmin: 45, haR: 3573, confidence: "measured",
                            survey: SurveyEmission(source: .finkbeiner, haR: 3573))
        let r = SIIRatio.resolve(lagoon)
        #expect(r.source == .literature && r.ratio == 0.13)
        #expect(lagoon.sulfurRatio == SulfurRatio(value: 0.13, basis: .published))
        #expect(lagoon.lineTags.isEmpty)
        for id in ["M20", "NGC2467", "NGC7293"] {
            #expect(SIILiterature.value(for: Target(id: id, kind: .emission, raDeg: 0, decDeg: -25, majArcmin: 20)) != nil, "\(id)")
        }
        // W28: a radio remnant with a published ratio of 0.7 is Sulfur-rich though its Hα is the 10 R guess.
        let w28 = Target(id: "G6.4-0.1", aliases: ["W28"], kind: .snr, raDeg: 270.3, decDeg: -23.4, majArcmin: 48,
                         haR: 10, confidence: "default")
        #expect(SIIRatio.resolve(w28).source == .literature && w28.lineTags == [.sulfurRich])
        #expect(w28.sulfurRatio?.text == "0.70 (published)")
    }
}
