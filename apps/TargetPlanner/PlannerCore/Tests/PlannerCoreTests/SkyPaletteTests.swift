import Foundation
import Testing
@testable import PlannerCore

/// Per-line brightness sliders and colour palettes (framework 2026-12-20): the mixing table, the Foraxx CPU twin
/// against the framework's reference rows, the stretch with two sliders, and the saved settings.
@Suite struct SkyPaletteTests {
    private let all = Set(EmissionLine.allCases)

    private func close(_ a: SIMD3<Double>, _ b: SIMD3<Double>, _ tolerance: Double = 1e-4) -> Bool {
        abs(a.x - b.x) <= tolerance && abs(a.y - b.y) <= tolerance && abs(a.z - b.z) <= tolerance
    }

    private func colour(_ p: EmissionPalette, _ h: Double, _ o: Double, _ s: Double,
                        on: Set<EmissionLine>? = nil) -> SIMD3<Double> {
        EmissionMixing.colour(p, on: on ?? p.lines, values: [.hydrogen: h, .oxygen: o, .sulfur: s])
    }

    /// The framework's reference table: stretched H, O, S to red, green, blue under each palette.
    @Test func referenceRows() {
        let rows: [(SIMD3<Double>, [EmissionPalette: SIMD3<Double>])] = [
            (SIMD3(0.8, 0.05, 0.4), [.hoo: SIMD3(0.8, 0.05, 0.05), .sho: SIMD3(0.4, 0.8, 0.05),
                                     .foraxx: SIMD3(0.7768, 0.0841, 0.05), .redTealYellow: SIMD3(0.98, 0.3525, 0.05)]),
            (SIMD3(0.8, 0.8, 0.5), [.hoo: SIMD3(0.8, 0.8, 0.8), .sho: SIMD3(0.5, 0.8, 0.8),
                                    .foraxx: SIMD3(0.5131, 0.8, 0.8), .redTealYellow: SIMD3(1, 0.9, 0.8)]),
            (SIMD3(0.1, 0.7, 0.05), [.hoo: SIMD3(0.1, 0.7, 0.7), .sho: SIMD3(0.05, 0.1, 0.7),
                                     .foraxx: SIMD3(0.0551, 0.6494, 0.7), .redTealYellow: SIMD3(0.1225, 0.495, 0.7)]),
            (SIMD3(0.3, 0, 0.9), [.hoo: SIMD3(0.3, 0, 0), .sho: SIMD3(0.9, 0.3, 0),
                                  .foraxx: SIMD3(0.3, 0, 0), .redTealYellow: SIMD3(0.705, 0.57, 0)]),
            (SIMD3(0, 0.6, 0.6), [.hoo: SIMD3(0, 0.6, 0.6), .sho: SIMD3(0.6, 0, 0.6),
                                  .foraxx: SIMD3(0.4891, 0.6, 0.6), .redTealYellow: SIMD3(0.27, 0.75, 0.6)]),
        ]
        for (v, expected) in rows {
            for (p, rgb) in expected {
                // HOO is asked with all three lines on too: sulfur must not change it.
                for on in [p.lines, all] {
                    let got = colour(p, v.x, v.y, v.z, on: on)
                    #expect(close(got, rgb), "\(p) \(v) on \(on): \(got) vs \(rgb)")
                }
            }
        }
    }

    @Test func fixedPalettesAreTheirColumns() {
        for p in [EmissionPalette.hoo, .sho, .redTealYellow] {
            for line in p.lines {
                // One line at 1, the others at 0, with every line on: that line's column.
                let v = Dictionary(uniqueKeysWithValues: EmissionLine.allCases.map { ($0, $0 == line ? 1.0 : 0) })
                let got = EmissionMixing.colour(p, on: all, values: v)
                #expect(close(got, p.fixedColumns[line]!))
            }
        }
    }

    @Test func aLineThatIsOffAddsNothing() {
        for p in EmissionPalette.allCases {
            for mask in 0..<8 {
                let on = Set(EmissionLine.allCases.enumerated().filter { mask & (1 << $0.offset) != 0 }.map(\.element))
                for off in all.subtracting(on) {
                    var lo: [EmissionLine: Double] = [.hydrogen: 0.4, .oxygen: 0.3, .sulfur: 0.6]
                    var hi = lo
                    lo[off] = 0
                    hi[off] = 1
                    #expect(EmissionMixing.colour(p, on: on, values: lo) == EmissionMixing.colour(p, on: on, values: hi))
                }
            }
        }
    }

    @Test func oneLineAloneKeepsItsOwnColour() {
        for p in EmissionPalette.allCases {
            for line in all where p != .hoo || line != .sulfur {
                #expect(close(colour(p, 1, 1, 1, on: [line]), EmissionDisplay.ownColour(line)))
            }
        }
        // HOO with hydrogen-alpha and sulfur on: sulfur is not drawn, so hydrogen-alpha is alone.
        #expect(close(colour(.hoo, 1, 1, 1, on: [.hydrogen, .sulfur]), EmissionDisplay.ownColour(.hydrogen)))
        #expect(colour(.hoo, 1, 1, 1, on: [.sulfur]) == .zero)
    }

    @Test func foraxxEdges() {
        #expect(colour(.foraxx, 0, 0, 0) == .zero)
        #expect(EmissionMixing.foraxx(h: 0, o: 0, s: 0, sulfurOn: false) == .zero)
        // Continuous as oxygen goes to 0 and to 1.
        for (h, s) in [(0.8, 0.4), (0.2, 0.9), (1.0, 1.0)] {
            let at0 = colour(.foraxx, h, 0, s)
            let near0 = colour(.foraxx, h, 1e-7, s)
            let at1 = colour(.foraxx, h, 1, s)
            let near1 = colour(.foraxx, h, 1 - 1e-7, s)
            #expect(close(at0, near0, 1e-4) && close(at1, near1, 1e-4))
            #expect(at0.x.isFinite && at1.x.isFinite)
        }
        // Two-line form: sulfur off gives red = hydrogen-alpha.
        for (h, o) in [(0.8, 0.05), (0.3, 0.9), (0.6, 0.6)] {
            #expect(abs(colour(.foraxx, h, o, 0.7, on: [.hydrogen, .oxygen]).x - h) < 1e-12)
        }
        // Hydrogen-alpha or oxygen off: the two lines left use their SHO channels.
        #expect(close(colour(.foraxx, 0.5, 0.2, 0.7, on: [.hydrogen, .sulfur]), SIMD3(0.7, 0.5, 0)))
        #expect(close(colour(.foraxx, 0.5, 0.2, 0.7, on: [.oxygen, .sulfur]), SIMD3(0.7, 0, 0.2)))
        #expect(EmissionMixing.mix(.foraxx, on: all) == EmissionMix(columns: [:], foraxx: true, foraxxSulfur: true))
        #expect(EmissionMixing.mix(.foraxx, on: [.hydrogen, .oxygen]).foraxxSulfur == false)
    }

    @Test func everyChannelIsClamped() {
        for p in EmissionPalette.allCases {
            let c = colour(p, 1, 1, 1)
            #expect(c.max() <= 1 && c.min() >= 0)
        }
        #expect(colour(.redTealYellow, 1, 1, 1) == SIMD3(1, 1, 1))
    }

    @Test func twoSlidersMultiply() {
        for line in all {
            #expect(EmissionDisplay.stretch(line, brightness: 0.5, level: 0.5) == EmissionDisplay.base[line])
            #expect(EmissionDisplay.stretch(line, brightness: 0.5) == EmissionDisplay.base[line])
            for b in stride(from: 0.0, through: 1.0, by: 0.25) {
                for l in stride(from: 0.0, through: 1.0, by: 0.25) {
                    let g = EmissionDisplay.totalGain(brightness: b, level: l)
                    #expect(abs(g - EmissionDisplay.gain(b) * EmissionDisplay.gain(l)) < 1e-12)
                    let s = EmissionDisplay.stretch(line, brightness: b, level: l)
                    let base = EmissionDisplay.base[line]!
                    #expect(abs(s.white - base.white / g) < 1e-9 && abs(s.black - base.black / g.squareRoot()) < 1e-9)
                    #expect(s.black < s.white)
                    // The order of the two sliders does not matter.
                    #expect(s == EmissionDisplay.stretch(line, brightness: l, level: b))
                }
            }
            // Black, white and soft fall as either slider rises.
            var last = EmissionDisplay.stretch(line, brightness: 0.5, level: 0)
            for l in stride(from: 0.1, through: 1.0, by: 0.1) {
                let s = EmissionDisplay.stretch(line, brightness: 0.5, level: l)
                #expect(s.white < last.white && s.black < last.black && s.soft < last.soft)
                last = s
            }
        }
        // Range one sixteenth to sixteen; out of range clamps.
        #expect(abs(EmissionDisplay.totalGain(brightness: 0, level: 0) - 1.0 / 16) < 1e-12)
        #expect(abs(EmissionDisplay.totalGain(brightness: 1, level: 1) - 16) < 1e-12)
        #expect(EmissionDisplay.stretch(.hydrogen, brightness: 0.5, level: 7) == EmissionDisplay.stretch(.hydrogen, brightness: 0.5, level: 1))
        #expect(EmissionDisplay.stretch(.oxygen, brightness: 0.5, level: .nan) == EmissionDisplay.base[.oxygen])
        // The framework's table: hydrogen-alpha at a total gain of 16 is 0.5 / 50 / 0.5.
        let h16 = EmissionDisplay.stretch(.hydrogen, brightness: 1, level: 1)
        #expect(abs(h16.black - 0.5) < 1e-9 && abs(h16.white - 50) < 1e-9 && abs(h16.soft - 0.5) < 1e-9)
    }

    @Test func rowCaption() {
        // Oxygen at x2 with Brightness in the middle: black 0.5 / sqrt 2.
        let v = 0.5 + 0.25   // gain 4^(0.5) = 2
        #expect(EmissionDisplay.caption(.oxygen, brightness: 0.5, level: v) == "×2.0, from 0.35 rayleighs")
        #expect(EmissionDisplay.caption(.hydrogen, brightness: 0.5, level: 0.5) == "×1.0, from 2.0 rayleighs")
        #expect(EmissionDisplay.caption(.hydrogen, brightness: 0, level: 0.25) == "×0.5, from 5.7 rayleighs")
    }

    @Test func pickingAPaletteSetsTheSwitches() {
        var s = SkyMapSettings()
        s.setLevel(.hydrogen, 0.2)
        s.pick(.sho)
        #expect(s.palette == .sho && s.lines == all)
        s.lines = [.hydrogen]
        s.pick(.foraxx)
        #expect(s.lines == all)
        s.pick(.hoo)
        #expect(s.palette == .hoo && s.lines == [.hydrogen, .oxygen])
        s.pick(.redTealYellow)
        #expect(s.lines == all)
        // Sliders never move with the palette.
        #expect(s.hydrogenLevel == 0.2 && s.oxygenLevel == 0.5)
        #expect(s.levelsMoved)
        s.resetLevels()
        #expect(!s.levelsMoved && s.hydrogenLevel == 0.5 && s.brightness == 0.5)
        s.setLevel(.sulfur, 9)
        #expect(s.sulfurLevel == 1)
    }

    @Test func savedPaletteFiles() throws {
        let f = try JSONDecoder().decode(SkyMapSettings.self, from: Fixture.data("saved/skymap-palette.json"))
        #expect(f.palette == .redTealYellow && f.oxygenLevel == 0.75 && f.sulfurLevel == 0.25 && f.hydrogenLevel == 0.5)
        #expect(f.brightness == 0.6 && f.lines == all)
        let again = try JSONDecoder().decode(SkyMapSettings.self, from: JSONEncoder().encode(f))
        #expect(again == f)
        // Unknown palette name: derived from the sulfur switch. Line value 7 clamps; not a number falls back.
        let odd = try JSONDecoder().decode(SkyMapSettings.self, from: Data(
            #"{"palette":"hso","showSulfur":true,"hydrogenLevel":7,"oxygenLevel":-2,"sulfurLevel":"x"}"#.utf8))
        #expect(odd.palette == .sho && odd.hydrogenLevel == 1 && odd.oxygenLevel == 0 && odd.sulfurLevel == 0.5)
        let hoo = try JSONDecoder().decode(SkyMapSettings.self, from: Data(#"{"palette":"nope"}"#.utf8))
        #expect(hoo.palette == .hoo)
        // Every palette round-trips by name.
        for p in EmissionPalette.allCases {
            var s = SkyMapSettings()
            s.pick(p)
            let back = try JSONDecoder().decode(SkyMapSettings.self, from: JSONEncoder().encode(s))
            #expect(back.palette == p && back.lines == p.lines)
        }
    }

    @Test func descriptionsAndDots() {
        for p in EmissionPalette.allCases {
            #expect(p.dots.count == 3 && p.dots.allSatisfy { $0.max() <= 1 && $0.min() >= 0 })
            #expect(!p.name.isEmpty)
        }
        #expect(EmissionMixing.description(.hoo, on: all).contains("not drawn in HOO"))
        #expect(EmissionMixing.description(.foraxx, on: [.hydrogen, .sulfur]).contains("SHO channels"))
        #expect(EmissionMixing.description(.redTealYellow, on: all).hasPrefix("Hydrogen-alpha red, oxygen bluish teal, sulfur yellow"))
        #expect(EmissionMixing.description(.redTealYellow, on: [.oxygen, .sulfur]) == "Oxygen bluish teal, sulfur yellow.")
        #expect(EmissionMixing.description(.sho, on: []) == "Every line is off.")
    }
}
