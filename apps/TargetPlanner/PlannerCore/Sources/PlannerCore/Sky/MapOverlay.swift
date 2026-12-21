import Foundation

/// Which targets the map draws (Layers, Targets). The selected target and the active plan's targets always draw.
public enum MapTargetSet: String, Sendable, Codable, CaseIterable {
    /// Only the selected target and the active plan.
    case off
    /// Tonight's top 40 for the active rig, from the ranked list.
    case tonightsBest
    /// Every target at least `MapOverlay.minimumOutlinePoints` across at this zoom, of the chosen kinds.
    case all
}

/// Why a target is on the map: colour, label priority and the horizon rule follow it.
public enum MapTargetTier: Int, Sendable, Comparable {
    /// `mine`: shortlisted or in progress (feature audit FS3); drawn whatever the target set, like the plan's.
    case selected = 0, planned, mine, ranked, other

    public static func < (a: MapTargetTier, b: MapTargetTier) -> Bool { a.rawValue < b.rawValue }
}

/// The catalog laid out for the map once: unit vectors and sizes, largest first, so "All" stops at the first target
/// too small to show at this zoom.
public struct MapTargetIndex: Sendable {
    public struct Entry: Sendable {
        public let target: Target
        public let vector: SkyVector
        public let majDeg: Double
    }

    public let entries: [Entry]
    /// How many targets it was built from (the app rebuilds it when the catalog changes).
    public let sourceCount: Int

    public init(_ targets: [Target]) {
        entries = targets.map { Entry(target: $0, vector: SkyFrames.vector(ra: $0.raDeg, dec: $0.decDeg),
                                      majDeg: $0.majArcmin / 60) }
            .sorted { $0.majDeg > $1.majDeg }
        sourceCount = targets.count
    }

    /// Entries whose major axis is at least `degrees`.
    public func atLeast(_ degrees: Double) -> ArraySlice<Entry> {
        var lo = 0, hi = entries.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if entries[mid].majDeg >= degrees { lo = mid + 1 } else { hi = mid }
        }
        return entries[..<lo]
    }
}

/// A rectangle in screen points (y down).
public struct ScreenRect: Sendable, Equatable {
    public var x: Double, y: Double, width: Double, height: Double

    public init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }

    public var maxX: Double { x + width }
    public var maxY: Double { y + height }

    public func intersects(_ o: ScreenRect) -> Bool {
        x < o.maxX && o.x < maxX && y < o.maxY && o.y < maxY
    }

    public func contains(_ o: ScreenRect) -> Bool {
        o.x >= x && o.y >= y && o.maxX <= maxX && o.maxY <= maxY
    }

    /// Distance from a point to the rectangle (0 inside).
    public func distance(to p: SIMD2<Double>) -> Double {
        let dx = max(x - p.x, 0, p.x - maxX), dy = max(y - p.y, 0, p.y - maxY)
        return (dx * dx + dy * dy).squareRoot()
    }
}

/// A bright star's proper name (Resources/Sky/sky-star-names.json, from HYG).
public struct NamedStar: Sendable, Equatable, Decodable {
    public let name: String
    public let ra: Double
    public let dec: Double
    public let mag: Double

    public init(name: String, ra: Double, dec: Double, mag: Double) {
        self.name = name
        self.ra = ra
        self.dec = dec
        self.mag = mag
    }

    public var vector: SkyVector { SkyFrames.vector(ra: ra, dec: dec) }

    /// The bundled file's rows, brightest first.
    public static func decode(_ data: Data) throws -> [NamedStar] {
        struct File: Decodable { let stars: [NamedStar] }
        return try JSONDecoder().decode(File.self, from: data).stars.sorted { $0.mag < $1.mag }
    }
}

/// Constellation stick figures (Resources/Sky/sky-constellation-lines.json, d3-celestial) as J2000 polylines.
public enum ConstellationLines {
    public static func decode(_ data: Data) throws -> [[SkyVector]] {
        struct File: Decodable { let constellations: [String: [[[Double]]]] }
        let file = try JSONDecoder().decode(File.self, from: data)
        return file.constellations.keys.sorted().flatMap { key in
            file.constellations[key]!.map { line in
                line.compactMap { p in p.count >= 2 ? SkyFrames.vector(ra: p[0], dec: p[1]) : nil }
            }
        }
    }
}

/// Everything the overlay draws over the Metal map for one view: target outlines with their labels, bright star
/// names and constellation lines, all in screen points. The app draws it as is; `MapHitTest` reads the same frame.
public struct OverlayFrame: Sendable {
    public struct Item: Sendable, Identifiable {
        public let id: String
        public let label: String
        /// The label is a proper name ("Pelican Nebula"): named targets are labelled before unnamed ones of a tier.
        public let named: Bool
        public let kind: TargetKind
        public let tier: MapTargetTier
        /// Closed outline (the first point repeated at the end).
        public let outline: [SIMD2<Double>]
        /// No position angle: a dashed circle at the major diameter.
        public let dashed: Bool
        public let centre: SIMD2<Double>
        /// Major axis on screen, points.
        public let sizePoints: Double
        /// Area inside the outline on screen, points².
        public let area: Double
        /// Under `MapOverlay.markerBelow` points across: drawn with a centre marker, which also takes taps.
        public var hasMarker: Bool { sizePoints < MapOverlay.markerBelow }
        public var labelRect: ScreenRect?
    }

    public struct StarLabel: Sendable {
        public let name: String
        public let star: SIMD2<Double>
        public let rect: ScreenRect
    }

    public var items: [Item] = []
    public var starLabels: [StarLabel] = []
    public var constellationLines: [[SIMD2<Double>]] = []

    public init() {}
}

/// Builds the overlay frame (framework "Which targets show (MapOverlay)").
public enum MapOverlay {
    /// "All" draws a target when its outline is at least this many points across.
    public static let minimumOutlinePoints = 24.0
    /// Tonight's best: the top of the ranked list.
    public static let bestCount = 40
    /// Outlines drawn at most (selected and planned first, then rank, then size).
    public static let maxItems = 300
    /// Names placed at most, targets and stars together.
    public static let maxLabels = 60
    public static let maxStarLabels = 25
    /// Outlines smaller than this many points also draw a centre marker.
    public static let markerBelow = 12.0
    /// Label size estimate for the caption font: points per character and line height.
    public static let labelCharWidth = 6.6
    public static let labelHeight = 15.0
    /// "All" starts with every kind but dark nebulae: their outlines come with the photo and dust layers (Phase E,
    /// `Input.darkNebulae`).
    public static let defaultKinds: Set<TargetKind> = Set(TargetKind.allCases).subtracting([.dark])

    public struct Input: Sendable {
        public var set: MapTargetSet
        public var kinds: Set<TargetKind>
        public var selected: Target?
        /// The active plan's targets.
        public var planned: [Target]
        /// Shortlisted and in-progress targets (feature audit FS3): always drawn, after the plan's.
        public var mine: [Target]
        /// Tonight's ranked list for the active rig, best first, hidden rows left out.
        public var ranked: [Target]
        /// J2000 → horizon. When set, targets below the horizon are left out (the selected one stays).
        public var toHorizon: SkyMatrix?
        /// Bright star names to label; empty when star names are off.
        public var starNames: [NamedStar]
        public var constellationLines: [[SkyVector]]
        /// Dark nebulae at least `minimumOutlinePoints` across, whatever the target set (on while the photo or the
        /// dust shows, SkyMapSettings.showsDarkNebulae).
        public var darkNebulae: Bool

        public init(set: MapTargetSet = .tonightsBest, kinds: Set<TargetKind> = MapOverlay.defaultKinds,
                    selected: Target? = nil, planned: [Target] = [], ranked: [Target] = [],
                    toHorizon: SkyMatrix? = nil, starNames: [NamedStar] = [], constellationLines: [[SkyVector]] = [],
                    darkNebulae: Bool = false, mine: [Target] = []) {
            self.darkNebulae = darkNebulae
            self.mine = mine
            self.set = set
            self.kinds = kinds
            self.selected = selected
            self.planned = planned
            self.ranked = ranked
            self.toHorizon = toHorizon
            self.starNames = starNames
            self.constellationLines = constellationLines
        }
    }

    /// A target chosen for this view, before it is laid out.
    public struct Candidate: Sendable {
        public let target: Target
        public let vector: SkyVector
        public let tier: MapTargetTier
        /// Place in tonight's list (0 = best), when ranked.
        public let rank: Int?
    }

    /// The map label: the common name when it names this object, otherwise the catalog name spelled out
    /// ("NGC 7000", "G73.9+0.9"). Descriptions shared by many rows ("Supernova remnant", "Uncatalogued
    /// hydrogen-alpha region") don't tell targets apart on a map, so they give way to the catalog name.
    public static func label(_ t: Target) -> String { properName(t) ?? t.displayName }

    /// The common name when it is a real name, not a description.
    public static func properName(_ t: Target) -> String? {
        guard let n = t.commonName, !n.isEmpty, n != t.kind.label, !n.hasPrefix("Uncatalogued"),
              n != "Supernova remnant" else { return nil }
        return n
    }

    /// Targets to draw in this view, in priority order: selected, planned, ranked, then the rest of "All" by size.
    public static func candidates(_ input: Input, index: MapTargetIndex?, view: ViewState) -> [Candidate] {
        let cone = view.cone
        var seen = Set<String>()
        var out: [Candidate] = []

        func visible(_ v: SkyVector, majDeg: Double) -> Bool {
            let reach = min(Double.pi, cone.radius + majDeg / 2 * AstroMath.d2r)
            return reach >= .pi || cone.centre.dot(v) >= cos(reach)
        }
        func above(_ v: SkyVector) -> Bool {
            guard let h = input.toHorizon else { return true }
            return (h * v).z > 0
        }
        func add(_ t: Target, _ tier: MapTargetTier, rank: Int? = nil, vector: SkyVector? = nil) {
            guard out.count < maxItems, !seen.contains(t.id) else { return }
            let v = vector ?? SkyFrames.vector(ra: t.raDeg, dec: t.decDeg)
            guard visible(v, majDeg: t.majArcmin / 60), tier == .selected || above(v) else { return }
            seen.insert(t.id)
            out.append(Candidate(target: t, vector: v, tier: tier, rank: rank))
        }

        if let s = input.selected { add(s, .selected) }
        for t in input.planned { add(t, .planned) }
        for t in input.mine { add(t, .mine) }
        if input.set != .off {
            for (i, t) in input.ranked.prefix(bestCount).enumerated() { add(t, .ranked, rank: i) }
        }
        if input.set == .all, let index {
            let minDeg = minimumOutlinePoints * view.degreesPerPoint
            for e in index.atLeast(minDeg) where input.kinds.contains(e.target.kind) {
                if out.count >= maxItems { break }
                add(e.target, .other, vector: e.vector)
            }
        }
        if input.darkNebulae, let index {
            let minDeg = minimumOutlinePoints * view.degreesPerPoint
            for e in index.atLeast(minDeg) where e.target.kind == .dark {
                if out.count >= maxItems { break }
                add(e.target, .other, vector: e.vector)
            }
        }
        return out
    }

    /// The outline of a target on screen: an ellipse at its position angle (north through east), or a circle at the
    /// major diameter without one. Nil when part of it falls behind the projection.
    public static func outline(_ t: Target, vector v: SkyVector, view: ViewState) -> (points: [SIMD2<Double>], dashed: Bool)? {
        let a = t.majArcmin / 120, b = t.paDeg == nil ? a : t.minArcmin / 120
        let pa = t.paDeg ?? 0
        let sizePoints = 2 * a / view.degreesPerPoint
        let n = min(72, max(16, Int(sizePoints / 4)))
        // Local east and north at the target; the outline is drawn on its tangent plane (as Mosaic.ellipseOutline).
        var east = SkyVector(0, 0, 1).cross(v)
        if east.length < 1e-12 { east = SkyVector(0, 1, 0) }
        east = east.normalized
        let north = v.cross(east)
        let m = (AstroMath.sind(pa), AstroMath.cosd(pa)), w = (AstroMath.cosd(pa), -AstroMath.sind(pa))
        var points: [SIMD2<Double>] = []
        points.reserveCapacity(n + 1)
        for i in 0...n {
            let u = Double(i) / Double(n) * 2 * .pi
            let xi = (a * cos(u) * m.0 + b * sin(u) * w.0) * AstroMath.d2r
            let eta = (a * cos(u) * m.1 + b * sin(u) * w.1) * AstroMath.d2r
            let p = (v + east * xi + north * eta).normalized
            guard view.matrix.r2.dot(p) > -0.9, let s = view.screen(of: p), s.x.isFinite, s.y.isFinite else { return nil }
            points.append(s)
        }
        return (points, t.paDeg == nil)
    }

    /// Area inside a closed polyline (shoelace), points².
    static func area(_ p: [SIMD2<Double>]) -> Double {
        guard p.count > 2 else { return 0 }
        var s = 0.0
        for i in 0..<(p.count - 1) { s += p[i].x * p[i + 1].y - p[i + 1].x * p[i].y }
        return abs(s) / 2
    }

    static func bounds(_ p: [SIMD2<Double>]) -> ScreenRect {
        let xs = p.map(\.x), ys = p.map(\.y)
        let x0 = xs.min() ?? 0, y0 = ys.min() ?? 0
        return ScreenRect(x: x0, y: y0, width: (xs.max() ?? 0) - x0, height: (ys.max() ?? 0) - y0)
    }

    public static func labelSize(_ text: String) -> SIMD2<Double> {
        SIMD2(Double(text.count) * labelCharWidth + 4, labelHeight)
    }

    /// Bright star names show to this magnitude for a field (degrees across): about 1.5 for the whole sky, 3 at 3°.
    public static func starNameMagnitude(fieldDegrees: Double) -> Double {
        min(3, max(1.5, 3.5 - log10(max(fieldDegrees, 0.1))))
    }

    /// The overlay for a view: outlines, labels placed without overlap in priority order (selected, planned, rank,
    /// size on screen), then star names in the space left, and constellation lines.
    public static func build(_ input: Input, index: MapTargetIndex?, view: ViewState) -> OverlayFrame {
        var frame = OverlayFrame()
        let screen = ScreenRect(x: 0, y: 0, width: view.size.x, height: view.size.y)
        for c in candidates(input, index: index, view: view) {
            guard let o = outline(c.target, vector: c.vector, view: view),
                  let centre = view.screen(of: c.vector) else { continue }
            let box = bounds(o.points)
            guard box.intersects(screen) || screen.distance(to: centre) == 0 else { continue }
            frame.items.append(OverlayFrame.Item(
                id: c.target.id, label: label(c.target), named: properName(c.target) != nil, kind: c.target.kind, tier: c.tier, outline: o.points,
                dashed: o.dashed, centre: centre, sizePoints: 2 * (c.target.majArcmin / 120) / view.degreesPerPoint,
                area: area(o.points), labelRect: nil))
        }

        // Labels, greedy in priority order.
        let ranks = Dictionary(uniqueKeysWithValues: input.ranked.prefix(bestCount).enumerated().map { ($1.id, $0) })
        let order = frame.items.indices.sorted { i, j in
            let a = frame.items[i], b = frame.items[j]
            if a.tier != b.tier { return a.tier < b.tier }
            let ra = ranks[a.id] ?? Int.max, rb = ranks[b.id] ?? Int.max
            if ra != rb { return ra < rb }
            if a.named != b.named { return a.named }
            return a.sizePoints > b.sizePoints
        }
        let inset = ScreenRect(x: 2, y: 2, width: view.size.x - 4, height: view.size.y - 4)
        var placed: [ScreenRect] = []
        func free(_ r: ScreenRect) -> Bool { inset.contains(r) && !placed.contains { $0.intersects(r) } }

        func labelTargets(_ indices: ArraySlice<Int>) {
            for i in indices where placed.count < maxLabels {
                let item = frame.items[i]
                let size = labelSize(item.label)
                let box = bounds(item.outline)
                let c = item.centre
                let inside = ScreenRect(x: c.x - size.x / 2, y: c.y - size.y / 2, width: size.x, height: size.y)
                var spots = [
                    ScreenRect(x: box.maxX + 4, y: c.y - size.y / 2, width: size.x, height: size.y),
                    ScreenRect(x: box.x - 4 - size.x, y: c.y - size.y / 2, width: size.x, height: size.y),
                    // Below and above clear the side spots too, so a small target can carry four names around it.
                    ScreenRect(x: c.x - size.x / 2, y: max(box.maxY + 2, c.y + size.y / 2 + 2), width: size.x,
                               height: size.y),
                    ScreenRect(x: c.x - size.x / 2, y: min(box.y - 2, c.y - size.y / 2 - 2) - size.y, width: size.x,
                               height: size.y),
                ]
                // A large outline (or one running off screen) carries its name inside, at its centre.
                if item.sizePoints > 120 || !inset.contains(box) { spots.insert(inside, at: 0) }
                if let spot = spots.first(where: free) {
                    frame.items[i].labelRect = spot
                    placed.append(spot)
                }
            }
        }

        // Selected, planned and ranked names first, then bright star names, then the rest of "All".
        let split = order.firstIndex { frame.items[$0].tier == .other } ?? order.count
        labelTargets(order[..<split])
        let limit = starNameMagnitude(fieldDegrees: view.degreesPerPoint * view.size.x)
        for star in input.starNames where star.mag <= limit && frame.starLabels.count < maxStarLabels {
            let v = star.vector
            guard view.matrix.r2.dot(v) > 0, let p = view.screen(of: v), screen.distance(to: p) == 0 else { continue }
            let size = labelSize(star.name)
            let spots = [ScreenRect(x: p.x + 6, y: p.y - size.y / 2, width: size.x, height: size.y),
                         ScreenRect(x: p.x - 6 - size.x, y: p.y - size.y / 2, width: size.x, height: size.y)]
            if let spot = spots.first(where: free) {
                frame.starLabels.append(OverlayFrame.StarLabel(name: star.name, star: p, rect: spot))
                placed.append(spot)
            }
        }
        labelTargets(order[split...])

        frame.constellationLines = lines(input.constellationLines, view: view)
        return frame
    }

    /// Great-circle polylines on screen: each segment is cut into steps short enough to follow the stereographic
    /// curve, and a line breaks where it leaves the near side of the sky.
    public static func lines(_ polylines: [[SkyVector]], view: ViewState) -> [[SIMD2<Double>]] {
        let screen = ScreenRect(x: 0, y: 0, width: view.size.x, height: view.size.y)
        let far = ScreenRect(x: -3 * view.size.x, y: -3 * view.size.y, width: 7 * view.size.x, height: 7 * view.size.y)
        let cone = view.cone
        let stepDeg = max(0.5, view.degreesPerPoint * view.size.x / 40)
        var out: [[SIMD2<Double>]] = []
        for line in polylines where line.count > 1 {
            // Skip a figure wholly outside the view cone (with a margin of its own extent).
            if !line.contains(where: { SkyFrames.angle($0, cone.centre) * AstroMath.d2r < cone.radius + 0.6 }) { continue }
            var run: [SIMD2<Double>] = []
            func flush() {
                if run.count > 1, bounds(run).intersects(screen) { out.append(run) }
                run = []
            }
            for k in 0..<(line.count - 1) {
                let a = line[k], b = line[k + 1]
                let n = max(1, Int((SkyFrames.angle(a, b) / stepDeg).rounded(.up)))
                for j in (k == 0 ? 0 : 1)...n {
                    let t = Double(j) / Double(n)
                    let p = slerp(a, b, t)
                    if view.matrix.r2.dot(p) > -0.3, let s = view.screen(of: p), s.x.isFinite, s.y.isFinite,
                       far.distance(to: s) == 0 {
                        run.append(s)
                    } else {
                        flush()
                    }
                }
            }
            flush()
        }
        return out
    }

    static func slerp(_ a: SkyVector, _ b: SkyVector, _ t: Double) -> SkyVector {
        (a * (1 - t) + b * t).normalized
    }
}

/// The tap rule (framework "Tap rule (MapHitTest)"): only targets drawn now are candidates. A label or centre marker
/// within 22 points wins, the nearest first; otherwise the outlines that contain the tap, the smallest on screen
/// first, so an inner patch beats the complex around it. A second tap in the same place moves to the next candidate.
public enum MapHitTest {
    public static let reach = 22.0

    /// What the last tap chose, so a second tap in the same place moves on.
    public struct Memory: Sendable, Equatable {
        public let point: SIMD2<Double>
        public let candidates: [String]
        public let index: Int
    }

    /// Every target the tap could mean, in the rule's order.
    public static func candidates(at p: SIMD2<Double>, in frame: OverlayFrame) -> [String] {
        var near: [(id: String, distance: Double)] = []
        for item in frame.items {
            var d = Double.infinity
            if let r = item.labelRect { d = r.distance(to: p) }
            if item.hasMarker { d = min(d, ((item.centre - p) * (item.centre - p)).sum().squareRoot()) }
            if d <= reach { near.append((item.id, d)) }
        }
        let byLabel = near.sorted { $0.distance < $1.distance }.map(\.id)
        let containing = frame.items.filter { contains($0.outline, p) }.sorted { $0.area < $1.area }.map(\.id)
        var seen = Set<String>()
        return (byLabel + containing).filter { seen.insert($0).inserted }
    }

    /// The target a tap selects (nil: empty sky, which clears the selection) and the memory for the next tap.
    public static func pick(at p: SIMD2<Double>, in frame: OverlayFrame,
                            after memory: Memory?) -> (id: String?, memory: Memory?) {
        let list = candidates(at: p, in: frame)
        guard !list.isEmpty else { return (nil, nil) }
        var index = 0
        if let m = memory, m.candidates == list, ((m.point - p) * (m.point - p)).sum().squareRoot() <= reach {
            index = (m.index + 1) % list.count
        }
        return (list[index], Memory(point: p, candidates: list, index: index))
    }

    /// Even-odd point in polygon.
    public static func contains(_ poly: [SIMD2<Double>], _ p: SIMD2<Double>) -> Bool {
        guard poly.count > 2 else { return false }
        var inside = false
        var j = poly.count - 1
        for i in 0..<poly.count {
            let a = poly[i], b = poly[j]
            if (a.y > p.y) != (b.y > p.y), p.x < (b.x - a.x) * (p.y - a.y) / (b.y - a.y) + a.x { inside.toggle() }
            j = i
        }
        return inside
    }
}

extension SkyCamera {
    /// A camera centred on a target, the target about a third of the narrow side (fields from 1° to 60°), in the
    /// same mode as `self`.
    public func showing(_ t: Target, size: SIMD2<Double>, viewpoint: SkyViewpoint) -> SkyCamera {
        let narrow = max(1, min(size.x, size.y))
        let field = min(60, max(1, 3 * t.majArcmin / 60))
        let v = SkyFrames.vector(ra: t.raDeg, dec: t.decDeg)
        var c: SkyCamera
        switch mode {
        case .equatorial:
            c = SkyCamera(ra: t.raDeg, dec: t.decDeg, degreesPerPoint: field / narrow)
        case .horizon:
            let h = viewpoint.horizontal(v)
            c = SkyCamera(azimuth: h.az, altitude: h.alt, degreesPerPoint: field / narrow)
        }
        return c.clamped(size: SIMD2(max(size.x, 1), max(size.y, 1)))
    }
}
