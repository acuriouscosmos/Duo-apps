import Foundation

/// A mosaic layout (spec, Phase 5): rows × columns of the rig's field, with overlap and a camera angle,
/// laid out on the tangent plane at the mosaic centre so panels stay square on the sky.
public struct MosaicSpec: Codable, Sendable, Equatable, Hashable {
    public var rows: Int
    public var columns: Int
    /// Fraction of a panel shared with its neighbour (spec default 15%).
    public var overlap: Double
    /// Position angle of each panel's long side, degrees from north through east.
    public var angle: Double
    /// A centre moved off the target on the map (sky map Phase F), J2000 degrees; nil = the target's own position.
    /// Optional, so plans saved before it still load (fixture `saved/userlog-skymap-f.json`).
    public var centreRA: Double?
    public var centreDec: Double?

    public static let defaultOverlap = 0.15

    public init(rows: Int, columns: Int, overlap: Double = MosaicSpec.defaultOverlap, angle: Double = 90,
                centre: Equatorial? = nil) {
        self.rows = max(1, rows)
        self.columns = max(1, columns)
        self.overlap = min(max(overlap, 0), 0.5)
        self.angle = angle
        self.centreRA = centre?.ra
        self.centreDec = centre?.dec
    }

    /// The moved centre, if the grid was framed off the target on the map.
    public var centre: Equatorial? {
        get { centreRA.flatMap { ra in centreDec.map { Equatorial(ra: ra, dec: $0) } } }
        set {
            centreRA = newValue?.ra
            centreDec = newValue?.dec
        }
    }

    /// Where the grid is laid out: the moved centre, else the target's position (J2000).
    public func centre(for target: Target) -> Equatorial {
        centre ?? Equatorial(ra: target.raDeg, dec: target.decDeg)
    }

    public var panels: Int { rows * columns }

    /// "2x3" (rows x columns): which grid a logged panel index counts in (`HourLog.grid`).
    public var gridKey: String { "\(rows)x\(columns)" }

    /// The grid as a rig shoots it: a fixed camera can only lay panels at its own angle, so a saved grid at
    /// another angle (an older default, or a different rig) is turned to the camera.
    public func shot(by rig: Rig) -> MosaicSpec {
        guard !rig.canRotate else { return self }
        var s = self
        s.angle = rig.cameraAngle
        return s
    }
    public var label: String { "\(columns) × \(rows)" }

    /// Covered size along the panels' long and short sides, degrees.
    public func coverage(rig: Rig) -> (long: Double, short: Double) {
        (rig.fovLongDeg * (1 + Double(columns - 1) * (1 - overlap)),
         rig.fovShortDeg * (1 + Double(rows - 1) * (1 - overlap)))
    }
}

/// One panel: its grid place, tangent-plane offset (degrees, ξ east, η north) and J2000 centre.
public struct MosaicPanel: Sendable, Equatable, Identifiable {
    public var id: Int { index }
    public let index: Int
    public let row: Int
    public let column: Int
    public let xi: Double
    public let eta: Double
    public let center: Equatorial

    /// "Row 1, column 2" (1-based, rows from the top of the long-side-horizontal grid).
    public var label: String { "Row \(row + 1), column \(column + 1)" }
}

public enum Mosaic {
    /// Unit vectors of the panel's long side (x) and short side (y) in (ξ east, η north).
    static func axes(angle: Double) -> (x: (Double, Double), y: (Double, Double)) {
        let s = AstroMath.sind(angle), c = AstroMath.cosd(angle)
        return ((s, c), (c, -s))
    }

    /// Panel centres: gnomonic projection about `center` (J2000 degrees).
    public static func panels(_ spec: MosaicSpec, rig: Rig, center: Equatorial) -> [MosaicPanel] {
        let dx = rig.fovLongDeg * (1 - spec.overlap), dy = rig.fovShortDeg * (1 - spec.overlap)
        let (ax, ay) = axes(angle: spec.angle)
        var out: [MosaicPanel] = []
        for r in 0..<spec.rows {
            for c in 0..<spec.columns {
                let x = (Double(c) - Double(spec.columns - 1) / 2) * dx
                let y = (Double(r) - Double(spec.rows - 1) / 2) * dy
                let xi = x * ax.0 + y * ay.0, eta = x * ax.1 + y * ay.1
                out.append(MosaicPanel(index: out.count, row: r, column: c, xi: xi, eta: eta,
                                       center: deproject(xi: xi, eta: eta, center: center)))
            }
        }
        return out
    }

    /// Inverse gnomonic projection (degrees); the one implementation is `TangentPlane.deproject`.
    public static func deproject(xi: Double, eta: Double, center: Equatorial) -> Equatorial {
        TangentPlane.deproject(xi: xi, eta: eta, center: center)
    }

    /// Order to shoot: western panels first (they set first), i.e. by ascending RA offset from the centre.
    public static func shootingOrder(_ panels: [MosaicPanel], center: Equatorial) -> [MosaicPanel] {
        panels.sorted { a, b in
            let da = (a.center.ra - center.ra + 540).truncatingRemainder(dividingBy: 360) - 180
            let db = (b.center.ra - center.ra + 540).truncatingRemainder(dividingBy: 360) - 180
            return abs(da - db) > 1e-9 ? da < db : a.center.dec > b.center.dec
        }
    }

    /// Panel index → its 1-based number in shooting order, so the drawing and the list agree (audit B2).
    public static func shootingNumbers(_ panels: [MosaicPanel], center: Equatorial) -> [Int: Int] {
        Dictionary(uniqueKeysWithValues: shootingOrder(panels, center: center).enumerated().map { ($1.index, $0 + 1) })
    }

    /// The angle a target's outline is drawn and tested at: its position angle, or, when the catalog has
    /// none, the grid's own angle (audit B3: one rule everywhere; the view says "orientation unknown").
    public static func outlineAngle(_ target: Target, gridAngle: Double) -> Double { target.paDeg ?? gridAngle }

    /// Whether the grid covers the target ellipse (with a 5% margin) at this angle.
    public static func covers(_ spec: MosaicSpec, rig: Rig, target: Target) -> Bool {
        let cov = spec.coverage(rig: rig)
        // Half-extents of the ellipse along the panel axes.
        let a = target.majArcmin / 120 * 1.05, b = target.minArcmin / 120 * 1.05
        let phi = outlineAngle(target, gridAngle: spec.angle) - spec.angle   // major axis relative to the long side
        let cp = AstroMath.cosd(phi), sp = AstroMath.sind(phi)
        let halfLong = (a * a * cp * cp + b * b * sp * sp).squareRoot()
        let halfShort = (a * a * sp * sp + b * b * cp * cp).squareRoot()
        return halfLong * 2 <= cov.long + 1e-9 && halfShort * 2 <= cov.short + 1e-9
    }

    /// The smallest grid that covers the target at the chosen overlap. With a fixed camera (Jake, 2026-12-17:
    /// no rotator, camera at 90°) every grid is at the rig's camera angle; with `canRotate`, the long side may
    /// also lie along or across the target's major axis (the spec's rule). Nil above `maxPanels`.
    /// `canRotate` nil: the rig's own "Camera can rotate" switch (audit F14, package 7).
    public static func suggest(for target: Target, rig: Rig, overlap: Double = MosaicSpec.defaultOverlap,
                               maxPanels: Int = 9, canRotate: Bool? = nil) -> MosaicSpec? {
        let canRotate = canRotate ?? rig.canRotate
        let pa = target.paDeg ?? rig.cameraAngle
        let angles = canRotate ? [pa, pa + 90] : [rig.cameraAngle]
        var best: MosaicSpec?
        for n in 1...maxPanels {
            for columns in 1...n where n % columns == 0 {
                for angle in angles {
                    let spec = MosaicSpec(rows: n / columns, columns: columns, overlap: overlap,
                                          angle: AstroMath.norm360(angle).truncatingRemainder(dividingBy: 180))
                    if covers(spec, rig: rig, target: target) {
                        // Among equal counts, prefer the squarer coverage.
                        if best == nil || spec.panels < best!.panels { best = spec }
                    }
                }
            }
            if best != nil { return best }
        }
        return nil
    }

    /// Fill of the mosaic: major axis over the covered short side (for the F factor).
    public static func fill(_ spec: MosaicSpec, rig: Rig, target: Target) -> (fill: Double, longSideFill: Double) {
        let cov = spec.coverage(rig: rig)
        return (target.majArcmin / (cov.short * 60), target.majArcmin / (cov.long * 60))
    }
}

extension Mosaic {
    /// Panels to shoot tonight (audit F13, package 7): the one or two with the fewest hours (`hours` by panel
    /// index; ties go western first), as many as the block holds at `minimumHours` each, at least one. Returned in
    /// shooting order. A 3 × 2 mosaic in a six-hour block gets two panels, not six slivers.
    public static func panelsTonight(_ panels: [MosaicPanel], center: Equatorial, hours: [Int: Double],
                                     blockHours: Double, minimumHours: Double, maxPanels: Int = 2) -> [MosaicPanel] {
        let order = shootingOrder(panels, center: center)
        guard !order.isEmpty else { return [] }
        let fit = minimumHours > 0 ? Int((blockHours / minimumHours + 1e-9).rounded(.down)) : maxPanels
        let count = min(max(fit, 1), max(maxPanels, 1), order.count)
        let rank = Dictionary(uniqueKeysWithValues: order.enumerated().map { ($1.index, $0) })
        let chosen = Set(order.sorted { a, b in
            let ha = hours[a.index] ?? 0, hb = hours[b.index] ?? 0
            return abs(ha - hb) > 1e-9 ? ha < hb : rank[a.index]! < rank[b.index]!
        }.prefix(count).map(\.index))
        return order.filter { chosen.contains($0.index) }
    }

    /// Spec, Phase 5: each panel gets its own hand-off. The entry's block is shared equally between the
    /// panels given (tonight's, from `panelsTonight`), western first.
    public static func schedule(start: Date, end: Date, panels: [MosaicPanel], center: Equatorial)
        -> [(panel: MosaicPanel, start: Date, end: Date)] {
        let order = shootingOrder(panels, center: center)
        guard !order.isEmpty, end > start else { return [] }
        let share = end.timeIntervalSince(start) / Double(order.count)
        return order.enumerated().map { i, p in
            (p, start.addingTimeInterval(Double(i) * share), start.addingTimeInterval(Double(i + 1) * share))
        }
    }
}

extension Mosaic {
    /// Outline of the target ellipse on the tangent plane, (ξ east, η north) in degrees. Without a position
    /// angle it lies along the grid (`gridAngle`), the same rule `covers` uses (audit B3).
    public static func ellipseOutline(_ t: Target, gridAngle: Double, points: Int = 72) -> [(xi: Double, eta: Double)] {
        let pa = outlineAngle(t, gridAngle: gridAngle)
        let m = (AstroMath.sind(pa), AstroMath.cosd(pa)), n = (AstroMath.cosd(pa), -AstroMath.sind(pa))
        let a = t.majArcmin / 120, b = t.minArcmin / 120
        return (0...points).map { i in
            let u = Double(i) / Double(points) * 2 * .pi
            return (a * cos(u) * m.0 + b * sin(u) * n.0, a * cos(u) * m.1 + b * sin(u) * n.1)
        }
    }

    /// The four corners of a panel on the tangent plane, degrees, as if the frame kept the grid's axes
    /// (square panels; the layout the overlap is set on). `frameCorners` gives the frame the camera really takes.
    public static func corners(_ p: MosaicPanel, spec: MosaicSpec, rig: Rig) -> [(xi: Double, eta: Double)] {
        let (x, y) = axes(angle: spec.angle)
        let hw = rig.fovLongDeg / 2, hh = rig.fovShortDeg / 2
        return [(-1.0, -1.0), (1, -1), (1, 1), (-1, 1)].map { sx, sy in
            (p.xi + sx * hw * x.0 + sy * hh * y.0, p.eta + sx * hw * x.1 + sy * hh * y.1)
        }
    }
}

// MARK: True frames (audit B17, package 7)

/// How far the real frames' overlap shrinks at high declination.
public struct MosaicOverlapCheck: Sendable, Equatable {
    /// The overlap the grid was laid out with, as a fraction of a panel.
    public var nominal: Double
    /// The smallest overlap between neighbouring true frames, as a fraction of a panel (negative = a gap).
    public var worst: Double
    /// Largest turn between any two panels' frames, degrees.
    public var maxTurn: Double

    /// The turn eats more than half the overlap (the audit's warning rule).
    public var isShort: Bool { worst < nominal / 2 - 1e-9 }
}

extension Mosaic {
    /// The frame the camera takes at a panel: a fixed camera keeps its position angle against local north at
    /// each pointing, so at high declination neighbouring frames turn against each other (audit B17: about 7° at
    /// declination 60° on the FRA400). Corners in the same order as `corners`, on the mosaic centre's tangent
    /// plane, degrees.
    public static func frameCorners(_ p: MosaicPanel, spec: MosaicSpec, rig: Rig, center: Equatorial) -> [(xi: Double, eta: Double)] {
        Footprint.corners(centre: p.center, angle: spec.angle, rig: rig).map {
            TangentPlane.project($0, center: center) ?? (p.xi, p.eta)
        }
    }

    /// The turn of a panel's frame against the grid, degrees (positive = counterclockwise on the sky chart,
    /// north up and east left): local north at the panel centre against the tangent plane's north.
    public static func frameTurn(_ p: MosaicPanel, center: Equatorial) -> Double {
        let step = 0.01
        let north = Equatorial(ra: p.center.ra, dec: min(p.center.dec + step, 90))
        guard let a = TangentPlane.project(p.center, center: center),
              let b = TangentPlane.project(north, center: center) else { return 0 }
        return atan2(b.xi - a.xi, b.eta - a.eta) * AstroMath.r2d
    }

    /// The smallest overlap between neighbouring true frames along the grid's axes, and the largest turn.
    public static func overlapCheck(_ spec: MosaicSpec, rig: Rig, center: Equatorial) -> MosaicOverlapCheck {
        let panels = Mosaic.panels(spec, rig: rig, center: center)
        let frames = Dictionary(uniqueKeysWithValues: panels.map { ($0.index, frameCorners($0, spec: spec, rig: rig, center: center)) })
        let byPlace = Dictionary(uniqueKeysWithValues: panels.map { ("\($0.row),\($0.column)", $0.index) })
        let (ax, ay) = axes(angle: spec.angle)
        func along(_ q: (xi: Double, eta: Double), _ u: (Double, Double)) -> Double { q.xi * u.0 + q.eta * u.1 }
        var worst = spec.overlap
        for p in panels {
            let a = frames[p.index]!
            // Neighbour along the long side: this frame's +x edge (corners 1, 2) against its −x edge (0, 3).
            if let j = byPlace["\(p.row),\(p.column + 1)"], let b = frames[j] {
                let w = min(along(a[1], ax) - along(b[0], ax), along(a[2], ax) - along(b[3], ax))
                worst = min(worst, w / rig.fovLongDeg)
            }
            // Neighbour along the short side: +y edge (corners 2, 3) against its −y edge (1, 0).
            if let j = byPlace["\(p.row + 1),\(p.column)"], let b = frames[j] {
                let w = min(along(a[3], ay) - along(b[0], ay), along(a[2], ay) - along(b[1], ay))
                worst = min(worst, w / rig.fovShortDeg)
            }
        }
        let turns = panels.map { frameTurn($0, center: center) }
        let maxTurn = (turns.max() ?? 0) - (turns.min() ?? 0)
        return MosaicOverlapCheck(nominal: spec.overlap, worst: worst, maxTurn: maxTurn)
    }

    /// The smallest overlap, in whole percent up to 50%, at which the true frames keep at least half of it; nil
    /// when the grid is already fine or no overlap up to 50% is enough.
    public static func overlapNeeded(_ spec: MosaicSpec, rig: Rig, center: Equatorial) -> Double? {
        guard overlapCheck(spec, rig: rig, center: center).isShort else { return nil }
        var s = spec
        var percent = Int((spec.overlap * 100).rounded(.up))
        while percent <= 50 {
            s.overlap = Double(percent) / 100
            if !overlapCheck(s, rig: rig, center: center).isShort { return s.overlap }
            percent += 1
        }
        return nil
    }
}
