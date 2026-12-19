import Foundation

/// "Also in this field" (audit F15): the catalog targets that share a frame with a target on a rig, and a recommended
/// centre that holds more of them whole (Jake, 2026-12-19: "also in this field with recommended framing"). The frame is
/// the rig's own at its fixed camera angle (long side at `angle`, north through east, against local north at the
/// frame's centre, as `Footprint` draws it), so the recommendation is a centre only, never a rotation.
public struct FieldNeighbour: Sendable, Identifiable {
    public var id: String { target.id }
    public let target: Target
    /// Centre to centre, arcminutes.
    public let separationArcmin: Double
    /// Direction from the framed target, degrees north through east.
    public let bearing: Double
    /// With the frame centred on the target.
    public let onTarget: FieldPlacement
    /// With the recommended centre; nil when there is none.
    public let recommended: FieldPlacement?
    /// How much it counts when choosing the centre (0: it never moves the frame).
    public let weight: Double
    /// How prominent it is on the rig (the weight it would have), for the order of the list.
    public let prominence: Double

    /// "38′ north-east"
    public var directionText: String {
        FieldGroup.arcText(separationArcmin) + " " + FieldGroup.compass(bearing)
    }
}

public enum FieldPlacement: String, Sendable {
    /// The whole outline is in the frame.
    case whole
    /// Part of it is.
    case partly
    /// It lies inside the framed target's own outline (a knot or a smaller entry of the same complex).
    case withinTarget
    /// It is larger than the target and around it (the complex the target belongs to).
    case around
    case outside

    public var isInFrame: Bool { self != .outside }

    public var label: String {
        switch self {
        case .whole: "In the frame"
        case .partly: "Partly in the frame"
        case .withinTarget: "Inside this target"
        case .around: "Around this target"
        case .outside: "Outside the frame"
        }
    }
}

public struct FieldGroup: Sendable {
    public let target: Target
    /// The frame's long side, degrees north through east (the rig's camera angle).
    public let angle: Double
    /// Neighbours in the frame centred on the target or with the recommended centre, most prominent first.
    public let neighbours: [FieldNeighbour]
    /// A centre that holds more neighbours whole while keeping the target and every neighbour the centred frame
    /// holds whole; nil when centring on the target is as good, or the target doesn't fit one frame.
    public let recommendedCentre: Equatorial?

    public var targetPosition: Equatorial { Equatorial(ra: target.raDeg, dec: target.decDeg) }

    /// How far the recommended centre is from the target, arcminutes.
    public var recommendedOffsetArcmin: Double? {
        recommendedCentre.map { FieldGroup.separationDeg(targetPosition, $0) * 60 }
    }

    /// Direction of the recommended centre from the target, degrees north through east.
    public var recommendedBearing: Double? {
        recommendedCentre.map { FieldGroup.bearing(from: targetPosition, to: $0) }
    }

    /// Neighbours whole in the frame centred on the target, and with the recommended centre.
    public var wholeOnTarget: [FieldNeighbour] { neighbours.filter { $0.onTarget == .whole } }
    public var wholeRecommended: [FieldNeighbour] { neighbours.filter { $0.recommended == .whole } }

    // MARK: Rules

    /// Kept in from each edge so a neighbour counted whole isn't on the frame's edge (plate-solve slop, vignetting),
    /// as a share of the short side.
    public static let margin = 0.03
    /// The recommended centre must add at least this much weight over the centred frame: about a 10′ nebula or
    /// galaxy on the FRA400, more than one small dark cloud.
    public static let minimumGain = 0.45
    public static let maxNeighbours = 15
    /// Grid steps across the room the target leaves in the frame, per axis.
    static let steps = 25
    /// Outline samples per neighbour (plus its centre).
    static let outlinePoints = 16

    /// The smallest neighbour worth listing: 1.5′, or 1.5% of the short side (a 3′ object on the FRA400).
    public static func minimumSize(_ rig: Rig) -> Double { max(1.5, 0.015 * rig.fovShortDeg * 60) }

    /// Whether a catalog row counts as a neighbour at all: big enough for the rig (a galaxy of magnitude 11.5 or
    /// brighter from 1.5′); galaxies to magnitude 13; dark nebulae only with moderate or dense dust (or, unmeasured,
    /// Lynds opacity 4 or more), so Taurus doesn't list every faint cloud.
    public static func isCandidate(_ t: Target, rig: Rig) -> Bool {
        switch t.kind {
        case .galaxy:
            guard let m = t.vmag ?? t.bmag.map({ $0 - 0.8 }), m <= 13 else { return false }
            return t.majArcmin >= (m <= 11.5 ? 1.5 : minimumSize(rig))
        default:
            break
        }
        guard t.majArcmin >= minimumSize(rig) else { return false }
        switch t.kind {
        case .dark:
            if let d = t.dust { return d.density != .thin }
            return (t.brightClass ?? 0) >= 4
        default:
            return true
        }
    }

    /// How much a neighbour counts: up to 1 as it grows to a quarter of the short side; dark nebulae and clusters
    /// count less, as they rarely decide a framing.
    public static func weight(_ t: Target, rig: Rig) -> Double {
        let size = min(1, t.majArcmin / (0.25 * rig.fovShortDeg * 60)).squareRoot()
        let kind: Double = switch t.kind {
        case .dark, .openCluster, .globular: 0.6
        default: 1
        }
        return size * kind
    }

    // MARK: Building

    /// The group for `target` on `rig` with the long side at `angle` (default the rig's camera angle), from
    /// `candidates` (usually the whole catalog).
    public static func build(for target: Target, rig: Rig, angle: Double? = nil, candidates: [Target]) -> FieldGroup {
        let angle = angle ?? rig.cameraAngle
        let centre = Equatorial(ra: target.raDeg, dec: target.decDeg)
        let frame = FrameBox(rig: rig, angle: angle)
        // Anything whose centre could reach a frame that still holds the target.
        let reachDeg = 2 * frame.halfDiagonal + target.majArcmin / 60
        let targetSamples = samples(target, angle: angle)

        var items: [Item] = []
        for c in candidates where c.id != target.id && abs(c.decDeg - centre.dec) <= reachDeg {
            let p = Equatorial(ra: c.raDeg, dec: c.decDeg)
            let sep = separationDeg(centre, p)
            guard sep <= reachDeg + c.majArcmin / 120, isCandidate(c, rig: rig) else { continue }
            let relation: FieldPlacement?
            if c.majArcmin > target.majArcmin, contains(c, centre) {
                relation = .around
            } else if c.majArcmin <= target.majArcmin, contains(target, p) {
                relation = .withinTarget
            } else if c.majArcmin > rig.fovLongDeg * 60 {
                continue   // can never be whole in the frame, and isn't the target's own complex
            } else {
                relation = nil
            }
            let w = weight(c, rig: rig)
            items.append(Item(target: c, separation: sep, relation: relation, weight: relation == nil ? w : 0, prominence: w,
                              samples: samples(c, angle: angle)))
        }
        // Only the most prominent decide the centre.
        let movers = items.filter { $0.weight > 0 }.sorted { $0.weight > $1.weight }.prefix(60)
        // A recommended centre never drops a neighbour the centred frame holds whole.
        let keep = items.filter { $0.weight > 0 && frame.fraction($0.samples, centre: centre) == 1 }
        func keepsAll(_ c: Equatorial) -> Bool { keep.allSatisfy { frame.fraction($0.samples, centre: c) == 1 } }

        func score(_ at: Equatorial) -> Double {
            movers.reduce(0) { sum, m in
                let f = frame.fraction(m.samples, centre: at)
                return sum + m.weight * f * f
            }
        }

        var recommended: Equatorial?
        if let room = frame.room(for: targetSamples, about: centre), !movers.isEmpty {
            let base = score(centre)
            var grid: [(u: Double, v: Double, c: Equatorial, s: Double)] = []
            for i in 0..<steps {
                for j in 0..<steps {
                    let u = room.u.lowerBound + (room.u.upperBound - room.u.lowerBound) * Double(i) / Double(steps - 1)
                    let v = room.v.lowerBound + (room.v.upperBound - room.v.lowerBound) * Double(j) / Double(steps - 1)
                    let c = frame.point(u: u, v: v, about: centre)
                    if keepsAll(c) { grid.append((u, v, c, score(c))) }
                }
            }
            if let best = grid.map(\.s).max(), best - base >= minimumGain {
                // The middle of the best region, so the group sits centred rather than on an edge of what works.
                let near = grid.filter { $0.s >= best - 0.02 }
                let mu = near.map(\.u).reduce(0, +) / Double(near.count)
                let mv = near.map(\.v).reduce(0, +) / Double(near.count)
                let mid = frame.point(u: mu, v: mv, about: centre)
                var pick = near.min { ($0.u - mu) * ($0.u - mu) + ($0.v - mv) * ($0.v - mv)
                    < ($1.u - mu) * ($1.u - mu) + ($1.v - mv) * ($1.v - mv) }!.c
                if score(mid) >= best - 0.02, frame.fraction(targetSamples, centre: mid) == 1, keepsAll(mid) { pick = mid }
                // The room was worked out on the target's plane; the frame turns slightly with local north off it.
                if frame.fraction(targetSamples, centre: pick) == 1,
                   wholeCount(movers, frame: frame, at: pick) > wholeCount(movers, frame: frame, at: centre) {
                    recommended = pick
                }
            }
        }

        let neighbours: [FieldNeighbour] = items.compactMap { item in
            let on = item.relation ?? frame.placement(item.samples, centre: centre)
            let rec = recommended.map { item.relation ?? frame.placement(item.samples, centre: $0) }
            guard on.isInFrame || rec?.isInFrame == true else { return nil }
            return FieldNeighbour(target: item.target, separationArcmin: item.separation * 60,
                                  bearing: bearing(from: centre, to: Equatorial(ra: item.target.raDeg, dec: item.target.decDeg)),
                                  onTarget: on, recommended: rec, weight: item.weight, prominence: item.prominence)
        }
        .sorted { a, b in
            let ra = rank(a), rb = rank(b)
            if ra != rb { return ra < rb }
            if a.prominence != b.prominence { return a.prominence > b.prominence }
            return a.separationArcmin < b.separationArcmin
        }
        return FieldGroup(target: target, angle: angle, neighbours: Array(neighbours.prefix(maxNeighbours)),
                          recommendedCentre: recommended)
    }

    /// Whole neighbours first (centred or recommended), then partly, then inside and around the target.
    static func rank(_ n: FieldNeighbour) -> Int {
        let p = [n.onTarget, n.recommended ?? .outside]
        if p.contains(.whole) { return 0 }
        if p.contains(.partly) { return 1 }
        return n.onTarget == .withinTarget ? 2 : 3
    }

    struct Item {
        let target: Target
        let separation: Double
        let relation: FieldPlacement?
        let weight: Double
        let prominence: Double
        let samples: [Equatorial]
    }

    static func wholeCount<S: Sequence>(_ items: S, frame: FrameBox, at c: Equatorial) -> Int where S.Element == Item {
        items.reduce(0) { $0 + (frame.fraction($1.samples, centre: c) == 1 ? 1 : 0) }
    }

    /// The outline (an unknown angle lies along the frame, as in the framing preview) and the centre, J2000.
    static func samples(_ t: Target, angle: Double) -> [Equatorial] {
        let c = Equatorial(ra: t.raDeg, dec: t.decDeg)
        let ring = Mosaic.ellipseOutline(t, gridAngle: angle, points: outlinePoints).dropLast()
        return [c] + ring.map { TangentPlane.deproject(xi: $0.xi, eta: $0.eta, center: c) }
    }

    /// Whether `p` lies inside `t`'s outline.
    static func contains(_ t: Target, _ p: Equatorial) -> Bool {
        guard let q = TangentPlane.project(p, center: Equatorial(ra: t.raDeg, dec: t.decDeg)) else { return false }
        let pa = Mosaic.outlineAngle(t, gridAngle: 0)
        let along = q.xi * AstroMath.sind(pa) + q.eta * AstroMath.cosd(pa)
        let across = q.xi * AstroMath.cosd(pa) - q.eta * AstroMath.sind(pa)
        let a = max(t.majArcmin / 120, 1e-6), b = max(t.minArcmin / 120, 1e-6)
        return (along / a) * (along / a) + (across / b) * (across / b) <= 1
    }

    // MARK: Geometry helpers

    public static func separationDeg(_ a: Equatorial, _ b: Equatorial) -> Double {
        let va = SkyFrames.vector(a), vb = SkyFrames.vector(b)
        return atan2(va.cross(vb).length, va.dot(vb)) * AstroMath.r2d
    }

    /// Position angle of `b` seen from `a`, degrees north through east.
    public static func bearing(from a: Equatorial, to b: Equatorial) -> Double {
        let da = (b.ra - a.ra) * AstroMath.d2r, d1 = a.dec * AstroMath.d2r, d2 = b.dec * AstroMath.d2r
        let y = sin(da) * cos(d2)
        let x = cos(d1) * sin(d2) - sin(d1) * cos(d2) * cos(da)
        return AstroMath.norm360(atan2(y, x) * AstroMath.r2d)
    }

    /// "north-east" for a position angle.
    public static func compass(_ pa: Double) -> String {
        let names = ["north", "north-east", "east", "south-east", "south", "south-west", "west", "north-west"]
        return names[Int((AstroMath.norm360(pa) + 22.5) / 45) % 8]
    }

    /// "38′", "1.4°"
    public static func arcText(_ arcmin: Double) -> String {
        arcmin < 90 ? String(format: "%.0f′", arcmin) : String(format: "%.1f°", arcmin / 60)
    }
}

/// The rig's frame as a box on the tangent plane of its centre: u along the long side, v along the short side.
struct FrameBox {
    let ax: (Double, Double)
    let ay: (Double, Double)
    /// Half sides less the margin, degrees.
    let hu: Double
    let hv: Double
    let halfDiagonal: Double

    init(rig: Rig, angle: Double) {
        let axes = Mosaic.axes(angle: angle)
        ax = axes.x
        ay = axes.y
        let m = FieldGroup.margin * rig.fovShortDeg
        hu = rig.fovLongDeg / 2 - m
        hv = rig.fovShortDeg / 2 - m
        halfDiagonal = (rig.fovLongDeg * rig.fovLongDeg + rig.fovShortDeg * rig.fovShortDeg).squareRoot() / 2
    }

    func uv(_ p: Equatorial, centre: Equatorial) -> (u: Double, v: Double)? {
        guard let q = TangentPlane.project(p, center: centre) else { return nil }
        return (q.xi * ax.0 + q.eta * ax.1, q.xi * ay.0 + q.eta * ay.1)
    }

    func inside(_ p: Equatorial, centre: Equatorial) -> Bool {
        guard let q = uv(p, centre: centre) else { return false }
        return abs(q.u) <= hu && abs(q.v) <= hv
    }

    /// Share of the samples inside the frame.
    func fraction(_ samples: [Equatorial], centre: Equatorial) -> Double {
        guard !samples.isEmpty else { return 0 }
        return Double(samples.reduce(0) { $0 + (inside($1, centre: centre) ? 1 : 0) }) / Double(samples.count)
    }

    func placement(_ samples: [Equatorial], centre: Equatorial) -> FieldPlacement {
        let f = fraction(samples, centre: centre)
        return f == 1 ? .whole : (f > 0 ? .partly : .outside)
    }

    /// The offsets (u, v) of a frame centre, about `centre`'s plane, that keep every sample inside; nil when the
    /// target is bigger than the frame.
    func room(for samples: [Equatorial], about centre: Equatorial) -> (u: ClosedRange<Double>, v: ClosedRange<Double>)? {
        let pts = samples.compactMap { uv($0, centre: centre) }
        guard pts.count == samples.count, let uMax = pts.map(\.u).max(), let uMin = pts.map(\.u).min(),
              let vMax = pts.map(\.v).max(), let vMin = pts.map(\.v).min() else { return nil }
        let u0 = uMax - hu, u1 = uMin + hu, v0 = vMax - hv, v1 = vMin + hv
        guard u0 <= u1, v0 <= v1 else { return nil }
        return (u0...u1, v0...v1)
    }

    /// The sky point at offset (u, v) on `centre`'s plane.
    func point(u: Double, v: Double, about centre: Equatorial) -> Equatorial {
        TangentPlane.deproject(xi: u * ax.0 + v * ay.0, eta: u * ax.1 + v * ay.1, center: centre)
    }
}
