import Foundation

/// One frame of a framing or mosaic on the sky (sky map Phase F; carries audit B17): the frame the camera really
/// takes, its long side at the grid's position angle against local north at its own centre.
public struct FrameFootprint: Sendable, Equatable, Identifiable {
    public var id: Int { panel.index }
    /// The grid panel (index, row, column, centre).
    public let panel: MosaicPanel
    /// 1-based number in shooting order (western first), as the lists and the ASIAIR rows number it.
    public let number: Int
    /// Corners in the order of `Mosaic.corners`, J2000 degrees.
    public let corners: [Equatorial]
    /// The edges as a closed ring of unit vectors: each edge is a straight line on the frame's own tangent plane,
    /// so a great circle on the sky, sampled so the stereographic map can bend it.
    public let ring: [SkyVector]
}

/// True frame footprints on the sky. The one place a frame's corners are worked out: `Mosaic.frameCorners` (the
/// mosaic editor's drawing and the overlap check) projects these onto the mosaic's tangent plane.
public enum Footprint {
    /// Points per edge in `ring` (an FRA400 edge bends well under a point at any zoom the map allows).
    public static let samplesPerEdge = 8

    /// Corner offsets on the frame's own tangent plane, (ξ east, η north) degrees, for a long side at `angle`.
    static func localCorners(angle: Double, rig: Rig) -> [(xi: Double, eta: Double)] {
        let (x, y) = Mosaic.axes(angle: angle)
        let hw = rig.fovLongDeg / 2, hh = rig.fovShortDeg / 2
        return [(-1.0, -1.0), (1, -1), (1, 1), (-1, 1)].map { sx, sy in
            (sx * hw * x.0 + sy * hh * y.0, sx * hw * x.1 + sy * hh * y.1)
        }
    }

    /// The corners of a frame centred on `centre` with its long side at position angle `angle` (north through
    /// east, against local north at `centre`), J2000 degrees.
    public static func corners(centre: Equatorial, angle: Double, rig: Rig) -> [Equatorial] {
        localCorners(angle: angle, rig: rig).map { TangentPlane.deproject(xi: $0.xi, eta: $0.eta, center: centre) }
    }

    /// The frame's edges as a closed ring of unit vectors (first point repeated at the end).
    public static func ring(centre: Equatorial, angle: Double, rig: Rig, samplesPerEdge: Int = Footprint.samplesPerEdge) -> [SkyVector] {
        let c = localCorners(angle: angle, rig: rig)
        let n = max(1, samplesPerEdge)
        var out: [SkyVector] = []
        out.reserveCapacity(4 * n + 1)
        for i in 0..<4 {
            let a = c[i], b = c[(i + 1) % 4]
            for k in 0..<n {
                let t = Double(k) / Double(n)
                let p = TangentPlane.deproject(xi: a.xi + (b.xi - a.xi) * t, eta: a.eta + (b.eta - a.eta) * t, center: centre)
                out.append(SkyFrames.vector(p))
            }
        }
        out.append(out[0])
        return out
    }

    /// Every frame of a grid about `centre`: one for a 1 × 1 spec (a single framing), numbered in shooting order.
    public static func frames(_ spec: MosaicSpec, rig: Rig, centre: Equatorial) -> [FrameFootprint] {
        let panels = Mosaic.panels(spec, rig: rig, center: centre)
        let numbers = Mosaic.shootingNumbers(panels, center: centre)
        return panels.map { p in
            FrameFootprint(panel: p, number: numbers[p.index] ?? p.index + 1,
                           corners: corners(centre: p.center, angle: spec.angle, rig: rig),
                           ring: ring(centre: p.center, angle: spec.angle, rig: rig))
        }
    }

    /// The degrees per point that show a grid's coverage across `fill` of the narrow side of `size` (any
    /// orientation fits, since horizon mode turns the frame on screen).
    public static func fit(_ spec: MosaicSpec, rig: Rig, size: SIMD2<Double>, fill: Double = 0.6) -> Double {
        let cov = spec.coverage(rig: rig)
        let extent = (cov.long * cov.long + cov.short * cov.short).squareRoot()
        let narrow = max(1, min(size.x, size.y))
        return extent / (max(0.1, fill) * narrow)
    }
}

/// The framing on the map (sky map Phase F, framework "Framing and mosaics on the map"): the active rig's frame, or
/// a mosaic of them, at a fixed point of the map view (the anchor) while the sky moves beneath it.
public struct MapFraming: Sendable, Equatable {
    /// The target framed; nil for a framing from a long press (coordinates only, nothing to add to a plan).
    public var targetID: String?
    /// The target's J2000 position (Recentre and the moved-centre offset).
    public var targetPosition: Equatorial?
    /// The grid: 1 × 1 is a single frame. Its angle is the rig's camera angle unless the rig can rotate.
    public var spec: MosaicSpec
    /// A panel tapped on the map (grid index); its row shows on the card.
    public var selectedPanel: Int?

    public init(targetID: String? = nil, targetPosition: Equatorial? = nil, spec: MosaicSpec, selectedPanel: Int? = nil) {
        self.targetID = targetID
        self.targetPosition = targetPosition
        self.spec = spec
        self.selectedPanel = selectedPanel
    }

    public var isMosaic: Bool { spec.panels > 1 }

    /// A tap inside a frame on a target (audit F15, Jake on 197.1: M81 inside an NSNS frame could not be picked):
    /// the target becomes the framing's target and the frame stays put, when it is another target that fits in one
    /// frame (major axis no longer than the frame's long side). Otherwise (empty sky, the framing's own target, or a
    /// large region the frames lie inside) the tap picks the panel, as before.
    public func retargets(to hit: Target?, rig: Rig) -> Bool {
        guard let hit, hit.id != targetID else { return false }
        return hit.majArcmin <= rig.fovLongDeg * 60
    }

    /// The framing taking `hit` as its target, its frames where they are (Recentre then moves onto it).
    public mutating func retarget(to hit: Target) {
        targetID = hit.id
        targetPosition = Equatorial(ra: hit.raDeg, dec: hit.decDeg)
        selectedPanel = nil
    }

    /// Below this offset (arcminutes) the framing counts as on the target and no moved centre is saved.
    public static let movedThresholdArcmin = 0.1

    /// The framing's centre: the sky under the anchor point of the view.
    public static func centre(view: ViewState, anchor: SIMD2<Double>) -> Equatorial {
        SkyFrames.equatorial(view.sky(at: anchor))
    }

    /// How far `centre` is from the target, arcminutes; nil without a target.
    public func offsetArcmin(_ centre: Equatorial) -> Double? {
        guard let t = targetPosition else { return nil }
        let a = SkyFrames.vector(t), b = SkyFrames.vector(centre)
        return atan2(a.cross(b).length, a.dot(b)) * AstroMath.r2d * 60
    }

    /// The centre a plan keeps with the mosaic: nil while the framing is on the target.
    public func savedCentre(_ centre: Equatorial) -> Equatorial? {
        guard let d = offsetArcmin(centre), d >= Self.movedThresholdArcmin else { return nil }
        return centre
    }

    /// The grid as it goes into a plan: the moved centre (if any) on the spec.
    public func planSpec(centre: Equatorial) -> MosaicSpec {
        var s = spec
        s.centre = savedCentre(centre)
        return s
    }
}

/// The framing in screen points, as the map draws it and the tap rule tests it.
public struct FramingOverlay: Sendable {
    public struct Panel: Sendable, Identifiable {
        public var id: Int { index }
        public let index: Int
        public let number: Int
        /// The closed outline in screen points.
        public let polygon: [SIMD2<Double>]
        /// The panel centre on screen.
        public let centre: SIMD2<Double>
    }

    public var panels: [Panel] = []
    /// The framing centre on screen (the anchor).
    public var anchor: SIMD2<Double> = .zero

    public init(panels: [Panel] = [], anchor: SIMD2<Double> = .zero) {
        self.panels = panels
        self.anchor = anchor
    }

    /// Frames projected for a view; a frame with any point behind the projection is left out.
    public static func build(_ frames: [FrameFootprint], view: ViewState, anchor: SIMD2<Double>) -> FramingOverlay {
        var out = FramingOverlay(anchor: anchor)
        for f in frames {
            var poly: [SIMD2<Double>] = []
            poly.reserveCapacity(f.ring.count)
            var ok = true
            for v in f.ring {
                guard view.matrix.r2.dot(v) > -0.9, let s = view.screen(of: v), s.x.isFinite, s.y.isFinite else { ok = false; break }
                poly.append(s)
            }
            guard ok, let c = view.screen(of: SkyFrames.vector(f.panel.center)) else { continue }
            out.panels.append(Panel(index: f.panel.index, number: f.number, polygon: poly, centre: c))
        }
        return out
    }

    /// The panel under a tap: of the frames that contain it, the one whose centre is nearest (neighbours overlap).
    public func panel(at point: SIMD2<Double>) -> Int? {
        func distance(_ q: Panel) -> Double {
            let d: SIMD2<Double> = q.centre - point
            return (d * d).sum()
        }
        let hits: [Panel] = panels.filter { Self.contains($0.polygon, point) }
        return hits.min { distance($0) < distance($1) }?.index
    }

    /// Even-odd point in polygon.
    static func contains(_ poly: [SIMD2<Double>], _ p: SIMD2<Double>) -> Bool {
        guard poly.count > 2 else { return false }
        var inside = false
        var j = poly.count - 1
        for i in 0..<poly.count {
            let a = poly[i], b = poly[j]
            if (a.y > p.y) != (b.y > p.y) {
                let t: Double = (p.y - a.y) / (b.y - a.y)
                let x: Double = a.x + (b.x - a.x) * t
                if p.x < x { inside.toggle() }
            }
            j = i
        }
        return inside
    }
}

extension SkyCamera {
    /// The same mode and zoom with `position` (J2000) under `anchor`, the framing's place in a view of `size`.
    public func placing(_ position: Equatorial, at anchor: SIMD2<Double>, size: SIMD2<Double>,
                        viewpoint: SkyViewpoint) -> SkyCamera {
        let v = SkyFrames.vector(position)
        let frame = mode == .horizon ? viewpoint.toHorizon : .identity
        let centred = SkyCamera.centred(on: frame * v, mode: mode, degreesPerPoint: degreesPerPoint).clamped(size: size)
        return centred.panned(keeping: v, at: anchor, size: size, viewpoint: viewpoint)
    }
}
