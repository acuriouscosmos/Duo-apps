import Foundation
import Testing
@testable import PlannerCore

/// Code audit speed items (C12 to C15): each must give exactly what the slower code gave.
@Suite struct AuditSpeedTests {
    // MARK: C12 search

    /// The matching the app used before: fold every name of every target for each search.
    private func slowSearch(_ targets: [Target], _ query: String) -> [String] {
        let q = Catalog.foldGeneral(query)
        return targets.filter { t in t.searchNames.contains { Catalog.foldGeneral($0).contains(q) } }.map(\.id)
    }

    @Test func foldIsTheSameBothWays() throws {
        let odd = ["", " ", "-", "NGC 7000", "Sh2-240", "sh 2 - 240", "Tab\tand\r\nbreaks\u{0B}\u{0C}", "Barnard’s Loop",
                   "Étoile – nébuleuse", "IC\u{00A0}1805", "ǅungla", "STRASSE ẞ", "İstanbul", "π-1 Gruis", "M 31 🌌"]
        for s in odd { #expect(Catalog.fold(s) == Catalog.foldGeneral(s), "\(s)") }
        let all = try BundledCatalog.load()
        for t in all.targets {
            for name in t.searchNames where Catalog.fold(name) != Catalog.foldGeneral(name) {
                Issue.record("fold differs for \(name)")
            }
        }
    }

    @Test func searchFindsExactlyWhatItDid() throws {
        let all = try BundledCatalog.load()
        let queries = ["m31", "M 31", "NGC 7000", "ngc70", "sh2 105", "Sh2-1", "california", "Heart Nebula", "veil",
                       "cygnus loop", "IC 1318", "abell 85", "squid", "g116.9+0.2", "ldn", "barnard", "7", "x", "zzzz",
                       "north america", "é", "’s"]
        for q in queries {
            #expect(all.search(q).map(\.id) == slowSearch(all.targets, q), "\(q)")
        }
        // A term never matches across two names of one target.
        let t = Target(id: "NGC1", aliases: ["Abc"], commonName: "Def", kind: .emission, raDeg: 0, decDeg: 0, majArcmin: 10)
        #expect(t.matches(SearchTerm("ABC")) && t.matches(SearchTerm("d e-f")) && t.matches(SearchTerm("ngc 1")))
        #expect(!t.matches(SearchTerm("abcdef")) && !t.matches(SearchTerm("ngc1abc")) && !t.matches(SearchTerm("é")))
        // Names outside ASCII are compared as text, as before.
        let accented = Target(id: "X1", commonName: "Étoile e\u{301}clat", kind: .emission, raDeg: 0, decDeg: 0, majArcmin: 10)
        for q in ["étoile", "éclat", "e", "clat", "toile", "x1", "zz"] {
            #expect(accented.matches(SearchTerm(q))
                    == accented.searchNames.contains { Catalog.foldGeneral($0).contains(Catalog.foldGeneral(q)) }, "\(q)")
        }
    }
}
