import Foundation
import Testing
@testable import PlannerCore

@Suite struct SNRModelTests {
    struct Row {
        let rig: Rig, filter: ImagingFilter, maj: Double, sky: Double, signal: TargetSignal
        let spec: [Double]          // spec table (rounded to 0.1 h)
        let exact: [Double]         // the Python reproduction, unrounded
    }

    static func em(_ ha: Double, _ oiii: Double) -> TargetSignal { TargetSignal(haR: ha, oiiiRatio: oiii / ha) }

    /// Spec, Integration-time estimator: reference outputs (Bortle 7, no moon, 600 s subs).
    static let rows: [Row] = [
        Row(rig: .fra400, filter: .d1, maj: 120, sky: 18.7, signal: em(800, 120), spec: [0.0, 0.1, 0.4], exact: [0.00477, 0.10536, 0.39348]),
        Row(rig: .fra400, filter: .d1, maj: 20, sky: 18.7, signal: em(300, 100), spec: [0.1, 2.9, 11.2], exact: [0.12444, 2.90783, 11.22481]),
        Row(rig: .rc6, filter: .d1, maj: 20, sky: 18.7, signal: em(300, 100), spec: [0.1, 3.0, 11.7], exact: [0.12958, 3.03204, 11.71348]),
        Row(rig: .fra400, filter: .d1, maj: 30, sky: 18.7, signal: em(120, 15), spec: [1.4, 34.8, 137.9], exact: [1.42584, 34.92961, 138.28542]),
        Row(rig: .fra400, filter: .d1, maj: 100, sky: 18.7, signal: em(40, 5), spec: [1.7, 42.4, 168.9], exact: [1.71117, 42.48610, 169.35804]),
        Row(rig: .fra400, filter: .lQuad, maj: 13.7, sky: 18.7, signal: TargetSignal(muV: 22.1), spec: [0.1, 2.1, 8.2], exact: [0.08477, 2.06616, 8.15836]),
        Row(rig: .rc6, filter: .lQuad, maj: 13.7, sky: 18.7, signal: TargetSignal(muV: 22.1), spec: [0.2, 4.5, 17.8], exact: [0.18468, 4.50145, 17.77475]),
        Row(rig: .rc6, filter: .lQuad, maj: 13, sky: 18.7, signal: TargetSignal(muV: 23.4), spec: [2.2, 54.2, 215.8], exact: [2.18345, 54.16130, 215.79555]),
        Row(rig: .rc6, filter: .lQuad, maj: 13.7, sky: 18.1, signal: TargetSignal(muV: 22.1), spec: [0.3, 7.8, 30.8], exact: [0.31485, 7.75572, 30.79183]),
        Row(rig: .fra400, filter: .d1, maj: 20, sky: 18.1, signal: em(300, 100), spec: [0.2, 4.9, 19.3], exact: [0.20545, 4.93296, 19.32533]),
    ]

    @Test(arguments: 0..<10) func referenceRow(_ i: Int) throws {
        let r = Self.rows[i]
        for (j, level) in ResultLevel.allCases.enumerated() {
            let h = try #require(SNRModel.hours(level: level, rig: r.rig, filter: r.filter, majorArcmin: r.maj,
                                                signal: r.signal, skyMu: r.sky))
            #expect(abs(h / r.exact[j] - 1) < 0.002, "row \(i) \(level): \(h) vs \(r.exact[j])")
            if r.spec[j] >= 0.5 {                                   // spec acceptance: within 5%
                #expect(abs(h / r.spec[j] - 1) < 0.05, "row \(i) \(level): \(h) vs spec \(r.spec[j])")
            } else {
                #expect(abs(h - r.spec[j]) <= 0.051, "row \(i) \(level): \(h) vs spec \(r.spec[j])")
            }
        }
    }

    @Test func elementSizes() {
        #expect(abs(SNRModel.elementArcsec(majorArcmin: 1, rig: .fra400) - 4 * Rig.fra400.pixelScale) < 1e-9)
        #expect(abs(Rig.fra400.pixelScale - 2.77) < 0.005)
        #expect(abs(Rig.rc6.pixelScale - 0.83) < 0.005)
        #expect(SNRModel.elementArcsec(majorArcmin: 200, rig: .rc6) == 30)
        #expect(abs(Rig.fra400.fovLongDeg - 4.81) < 0.01 && abs(Rig.fra400.fovShortDeg - 3.21) < 0.01)
        #expect(abs(Rig.rc6.fovLongDeg - 1.44) < 0.01 && abs(Rig.rc6.fovShortDeg - 0.96) < 0.01)
    }

    @Test func filterChoice() throws {
        // Hα-dominant HII: D1 wins. SII-rich, OIII-poor object: D2 can't beat D1 without OIII, still D1.
        let hii = TargetSignal(haR: 120, oiiiRatio: 0.15, siiRatio: 0.1)
        #expect(try #require(SNRModel.bestFilter(level: .clean, rig: .fra400, majorArcmin: 30, signal: hii, skyMu: 18.7)).filter == .d1)
        // A galaxy only has the broadband filters; the wider UV/IR cut wins.
        let galaxy = TargetSignal(muV: 22.1)
        #expect(SNRModel.candidateFilters(emission: false) == [.uvIRCut, .lQuad])
        #expect(try #require(SNRModel.bestFilter(level: .clean, rig: .rc6, majorArcmin: 13.7, signal: galaxy, skyMu: 18.7)).filter == .uvIRCut)
        // No light in the band: nil rather than infinity.
        #expect(SNRModel.hours(level: .clean, rig: .rc6, filter: .d1, majorArcmin: 10, signal: galaxy, skyMu: 18.7) == nil)
    }

    @Test func transparencyAndMoonCostTime() throws {
        let sig = TargetSignal(haR: 300, oiiiRatio: 1.0 / 3)
        let clear = try #require(SNRModel.hours(level: .clean, rig: .fra400, filter: .d1, majorArcmin: 20, signal: sig, skyMu: 18.7))
        let hazy = try #require(SNRModel.hours(level: .clean, rig: .fra400, filter: .d1, majorArcmin: 20, signal: sig, skyMu: 18.7,
                                               signalTransmission: 0.8))
        let moon = try #require(SNRModel.hours(level: .clean, rig: .fra400, filter: .d1, majorArcmin: 20, signal: sig, skyMu: 18.1))
        #expect(hazy > clear && moon > clear)
    }
}

/// Jake, 2026-12-16: UV/IR cut and IR pass in the wheel, L-Quad out for a while.
@Suite struct FilterWheelTests {
    @Test func newFilters() throws {
        let galaxy = TargetSignal(muV: 22.1)
        let lq = try #require(SNRModel.hours(level: .clean, rig: .fra400, filter: .lQuad, majorArcmin: 13.7, signal: galaxy, skyMu: 18.7))
        let uv = try #require(SNRModel.hours(level: .clean, rig: .fra400, filter: .uvIRCut, majorArcmin: 13.7, signal: galaxy, skyMu: 18.7))
        // Signal and sky both grow with the band (300 against 170 nm): fewer hours, by about that ratio.
        #expect(uv < lq && uv > lq * 170 / 300 * 0.95)
        // The IR pass has no estimate, for any target; it isn't narrowband and never a candidate.
        let hii = TargetSignal(haR: 120, oiiiRatio: 0.15, siiRatio: 0.1)
        #expect(SNRModel.hours(level: .clean, rig: .fra400, filter: .irPass, majorArcmin: 30, signal: hii, skyMu: 18.7) == nil)
        #expect(SNRModel.hours(level: .clean, rig: .fra400, filter: .irPass, majorArcmin: 30, signal: galaxy, skyMu: 18.7) == nil)
        #expect(!ImagingFilter.irPass.isNarrowband && !ImagingFilter.uvIRCut.isNarrowband && ImagingFilter.d2.isNarrowband)
        #expect(!ImagingFilter.irPass.hasModel)
        #expect(SNRModel.candidateFilters(emission: true) == [.d1, .d2, .uvIRCut, .lQuad])
        // Only what's in the wheel.
        let wheel = PlannerSettings.defaultFilters
        #expect(!wheel.contains(.lQuad) && wheel.contains(.irPass) && wheel.contains(.uvIRCut))
        #expect(SNRModel.candidateFilters(emission: true, available: wheel) == [.d1, .d2, .uvIRCut])
        #expect(SNRModel.candidateFilters(emission: false, available: wheel) == [.uvIRCut])
        #expect(SNRModel.candidateFilters(emission: false, available: [.d1]) == [])
    }

    @Test func wheelLimitsEstimatesAndRanking() throws {
        let m33 = Target(id: "M33", kind: .galaxy, raDeg: 23.5, decDeg: 30.7, majArcmin: 60, sbV: 23)
        let options = EstimateOptions(filters: PlannerSettings.defaultFilters)
        let byFilter = SNRModel.hoursByFilter(level: .clean, rig: .fra400, target: m33, skyMu: 18.7, options: options)
        #expect(Set(byFilter.keys) == [.uvIRCut])
        let all = SNRModel.hoursByFilter(level: .clean, rig: .fra400, target: m33, skyMu: 18.7, options: EstimateOptions())
        #expect(Set(all.keys) == [.uvIRCut, .lQuad])
    }

    @Test func settingsKeepTheWheel() throws {
        #expect(PlannerSettings().filtersInWheel == [.d1, .d2, .uvIRCut, .irPass])
        var s = PlannerSettings()
        s.filtersInWheel = [.d1, .lQuad]
        let round = try JSONDecoder().decode(PlannerSettings.self, from: JSONEncoder().encode(s))
        #expect(round.filtersInWheel == [.d1, .lQuad])
        // Older files get the default; unknown names are skipped.
        #expect(try JSONDecoder().decode(PlannerSettings.self, from: Data("{}".utf8)).filtersInWheel == PlannerSettings.defaultFilters)
        let odd = try JSONDecoder().decode(PlannerSettings.self, from: Data(#"{"filtersInWheel":["D1","Hydrogen beta"]}"#.utf8))
        #expect(odd.filtersInWheel == [.d1])
    }
}
