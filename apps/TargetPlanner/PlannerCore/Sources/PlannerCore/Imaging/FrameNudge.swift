import Foundation

/// The target page's one framing (Jake, 2026-12-21: the framing and the group framing "can be condensed into one
/// section", and "the ability to move the framing slightly without having to go back to the big map"): a single
/// frame that starts centred on the target, on the group's recommended centre or on its trade-off centre, and can
/// be moved from there in small steps. Its centre is what Frame on map, Add to plan and the ASIAIR coordinates use.
public struct FramingChoice: Sendable, Equatable {
    public enum Base: String, Sendable, CaseIterable, Identifiable {
        case target, group, tradeOff

        public var id: String { rawValue }

        public var label: String {
            switch self {
            case .target: "Target"
            case .group: "Group"
            case .tradeOff: "Trade-off"
            }
        }
    }

    public var base: Base
    /// Moved from the base centre, in arcminutes east and north on the sky.
    public var eastArcmin: Double
    public var northArcmin: Double

    public init(base: Base = .target, eastArcmin: Double = 0, northArcmin: Double = 0) {
        self.base = base
        self.eastArcmin = eastArcmin
        self.northArcmin = northArcmin
    }

    public var isMoved: Bool { abs(eastArcmin) > 1e-9 || abs(northArcmin) > 1e-9 }

    public mutating func nudge(east: Double = 0, north: Double = 0) {
        eastArcmin += east
        northArcmin += north
    }

    public mutating func reset() {
        eastArcmin = 0
        northArcmin = 0
    }

    /// "8′ north-east", or nil when the frame sits on its base centre.
    public var movedText: String? {
        guard isMoved else { return nil }
        let distance = (eastArcmin * eastArcmin + northArcmin * northArcmin).squareRoot()
        let bearing = AstroMath.norm360(atan2(eastArcmin, northArcmin) * AstroMath.r2d)
        return "\(FieldGroup.arcText(distance)) \(FieldGroup.compass(bearing))"
    }
}

/// What a single frame on some centre holds.
public struct FramingContents: Sendable {
    public let centre: Equatorial
    /// Where the target's own outline falls: whole, partly or outside.
    public let target: FieldPlacement
    /// The group's neighbours whole in the frame, most prominent first.
    public let whole: [Target]
    /// Neighbours the frame cuts.
    public let partly: [Target]
    /// The centre's distance and direction from the target.
    public let offsetArcmin: Double
    public let bearing: Double

    /// True when the centre is the target's own position (to a fifth of an arcminute).
    public var isOnTarget: Bool { offsetArcmin < 0.2 }

    /// "Holds all of M42 and 3 neighbours whole: NGC 1977, M43 and NGC 1981." The loss comes first when the frame
    /// cuts the target.
    public func summary(targetName: String) -> String {
        let lead: String
        switch target {
        case .whole, .withinTarget, .around: lead = "Holds all of \(targetName)"
        case .partly: lead = "Cuts \(targetName): part of its outline is outside the frame"
        case .outside: lead = "\(targetName) is outside the frame"
        }
        guard !whole.isEmpty else { return lead + (target == .whole ? "." : ". No neighbour is whole in it.") }
        let names = whole.prefix(4).map { $0.commonName ?? $0.displayName }
        var list = names.joined(separator: ", ")
        if whole.count > names.count { list += " and \(whole.count - names.count) more" }
        let count = "\(whole.count) \(whole.count == 1 ? "neighbour" : "neighbours") whole"
        return target == .whole ? "\(lead) and \(count): \(list)." : "\(lead). \(count.prefix(1).uppercased() + count.dropFirst()): \(list)."
    }
}

public enum FrameNudge {
    /// One press of a nudge arrow: 2% of the frame's short side as a whole number of arcminutes, at least 1′
    /// (4′ on the FRA400 with its reducer, 1′ on the RC6).
    public static func step(_ rig: Rig) -> Double {
        max(1, (0.02 * rig.fovShortDeg * 60).rounded())
    }

    /// `base` moved east and north on its tangent plane.
    public static func centre(base: Equatorial, eastArcmin: Double, northArcmin: Double) -> Equatorial {
        TangentPlane.deproject(xi: eastArcmin / 60, eta: northArcmin / 60, center: base)
    }

    /// How far `centre` sits east and north of `base`, in arcminutes (the inverse of `centre(base:…)`).
    public static func offset(of centre: Equatorial, from base: Equatorial) -> (east: Double, north: Double) {
        guard let q = TangentPlane.project(centre, center: base) else { return (0, 0) }
        return (q.xi * 60, q.eta * 60)
    }

    /// The centres a framing can start from: always the target, then the group's centres when it has them.
    public static func bases(group: FieldGroup?) -> [FramingChoice.Base] {
        var out: [FramingChoice.Base] = [.target]
        if group?.recommendedCentre != nil { out.append(.group) }
        if group?.tradeOffCentre != nil { out.append(.tradeOff) }
        return out
    }

    public static func baseCentre(_ base: FramingChoice.Base, target: Target, group: FieldGroup?) -> Equatorial? {
        switch base {
        case .target: Equatorial(ra: target.raDeg, dec: target.decDeg)
        case .group: group?.recommendedCentre
        case .tradeOff: group?.tradeOffCentre
        }
    }

    /// The frame centre of a choice; the target's position when the group has no such centre (any more).
    public static func centre(_ choice: FramingChoice, target: Target, group: FieldGroup?) -> Equatorial {
        let base = baseCentre(choice.base, target: target, group: group) ?? Equatorial(ra: target.raDeg, dec: target.decDeg)
        return choice.isMoved ? centre(base: base, eastArcmin: choice.eastArcmin, northArcmin: choice.northArcmin) : base
    }

    /// A saved centre (a plan entry's) as a choice: the base it sits on when it is one of the three, otherwise the
    /// target moved by the difference.
    public static func choice(for saved: Equatorial?, target: Target, group: FieldGroup?) -> FramingChoice {
        guard let saved else { return FramingChoice() }
        for base in bases(group: group).reversed() {
            if let c = baseCentre(base, target: target, group: group), FieldGroup.separationDeg(c, saved) * 60 < 0.2 {
                return FramingChoice(base: base)
            }
        }
        let o = offset(of: saved, from: Equatorial(ra: target.raDeg, dec: target.decDeg))
        return FramingChoice(base: .target, eastArcmin: o.east, northArcmin: o.north)
    }

    /// What the rig's single frame holds on `centre`, with the long side at `angle` (default the rig's camera angle):
    /// the target's own outline, and the group's neighbours. Whole keeps the same small margin from the edges as the
    /// group centres do. Only the group's listed neighbours are checked, which is enough for small moves.
    public static func contents(target: Target, rig: Rig, angle: Double? = nil, centre: Equatorial,
                                group: FieldGroup?) -> FramingContents {
        let angle = angle ?? group?.angle ?? rig.cameraAngle
        let frame = FrameBox(rig: rig, angle: angle)
        let position = Equatorial(ra: target.raDeg, dec: target.decDeg)
        var whole: [FieldNeighbour] = [], partly: [FieldNeighbour] = []
        for n in group?.neighbours ?? [] where n.onTarget != .around && n.onTarget != .withinTarget {
            switch frame.placement(FieldGroup.samples(n.target, angle: angle), centre: centre) {
            case .whole: whole.append(n)
            case .partly: partly.append(n)
            default: break
            }
        }
        whole.sort { $0.prominence > $1.prominence }
        return FramingContents(centre: centre,
                               target: frame.placement(FieldGroup.samples(target, angle: angle), centre: centre),
                               whole: whole.map(\.target), partly: partly.map(\.target),
                               offsetArcmin: FieldGroup.separationDeg(position, centre) * 60,
                               bearing: FieldGroup.bearing(from: position, to: centre))
    }
}
