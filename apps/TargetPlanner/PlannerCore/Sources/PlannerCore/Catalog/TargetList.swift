import Foundation

/// The Targets list's search and line sorts, kept here so they can be tested.
public enum TargetList {
    public enum Line: Sendable { case hydrogen, oxygen, sulfur }

    /// Rows that pass `include`; hidden rows only with `showHidden`, or whenever there is a search term
    /// (audit B5: searching M31 on a night it isn't up found nothing). The list dims hidden rows and shows why.
    public static func filter(_ rows: [ScoredTarget], query: String, showHidden: Bool,
                              include: (ScoredTarget) -> Bool) -> [ScoredTarget] {
        let q = Catalog.fold(query.trimmingCharacters(in: .whitespaces))
        if q.isEmpty { return rows.filter { (showHidden || $0.hidden == nil) && include($0) } }
        return rows.filter { row in include(row) && row.target.searchNames.contains { Catalog.fold($0).contains(q) } }
    }

    /// Brightest first by one line. Each key is worked out once (audit B20); survey upper limits sort below
    /// every value (audit B18), and targets without line values go last. `sulfurPeak` (Jake, 2026-12-20: a toggle
    /// between peak and mean) sorts sulfur on its brightest tenth where the survey measured it, else on the mean.
    public static func sorted(_ rows: [ScoredTarget], by line: Line, sulfurPeak: Bool = false) -> [ScoredTarget] {
        let keyed = rows.map { row -> (row: ScoredTarget, tier: Int, value: Double) in
            guard let l = row.target.lineIntensities else { return (row, 0, 0) }
            switch line {
            case .hydrogen: return (row, l.haIsLimit ? 1 : 2, l.haR)
            case .oxygen: return (row, l.oiiiIsLimit ? 1 : 2, l.oiiiR)
            case .sulfur:
                let peak = sulfurPeak ? row.target.sulfurPeakR : nil
                return (row, l.siiIsLimit ? 1 : 2, peak ?? l.siiR)
            }
        }
        return keyed.sorted { a, b in a.tier != b.tier ? a.tier > b.tier : a.value > b.value }.map(\.row)
    }
}
