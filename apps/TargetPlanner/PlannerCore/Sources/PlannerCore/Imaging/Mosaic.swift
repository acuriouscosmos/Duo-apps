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

    public static let defaultOverlap = 0.15

    public init(rows: Int, columns: Int, overlap: Double = MosaicSpec.defaultOverlap, angle: Double = 90) {
        self.rows = max(1, rows)
        self.columns = max(1, columns)
        self.overlap = min(max(overlap, 0), 0.5)
        self.angle = angle
    }

    public var panels: Int { rows * columns }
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

    /// Inverse gnomonic projection: standard coordinates (degrees) → RA/Dec (degrees).
    public static func deproject(xi: Double, eta: Double, center: Equatorial) -> Equatorial {
        let x = xi * .pi / 180, y = eta * .pi / 180
        let d0 = center.dec * .pi / 180
        let rho = (x * x + y * y).squareRoot()
        guard rho > 0 else { return center }
        let c = atan(rho)
        let dec = asin(cos(c) * sin(d0) + y * sin(c) * cos(d0) / rho)
        let ra = center.ra * .pi / 180 + atan2(x * sin(c), rho * cos(d0) * cos(c) - y * sin(d0) * sin(c))
        return Equatorial(ra: AstroMath.norm360(ra * 180 / .pi), dec: dec * 180 / .pi)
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
    public static func suggest(for target: Target, rig: Rig, overlap: Double = MosaicSpec.defaultOverlap,
                               maxPanels: Int = 9, canRotate: Bool = false) -> MosaicSpec? {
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
    /// Spec, Phase 5: each panel gets its own hand-off. The entry's block is shared equally between the
    /// panels, western first.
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

    /// The four corners of a panel on the tangent plane, degrees.
    public static func corners(_ p: MosaicPanel, spec: MosaicSpec, rig: Rig) -> [(xi: Double, eta: Double)] {
        let (x, y) = axes(angle: spec.angle)
        let hw = rig.fovLongDeg / 2, hh = rig.fovShortDeg / 2
        return [(-1.0, -1.0), (1, -1), (1, 1), (-1, 1)].map { sx, sy in
            (p.xi + sx * hw * x.0 + sy * hh * y.0, p.eta + sx * hw * x.1 + sy * hh * y.1)
        }
    }
}
