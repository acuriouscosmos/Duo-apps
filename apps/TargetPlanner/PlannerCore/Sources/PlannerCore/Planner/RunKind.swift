import Foundation

/// The kinds of target a run is planned for (run planner, Phase C). A kind is more than the catalog's type: the three
/// line kinds read measured or published brightness, and a dark nebula must hold enough dust to show.
public enum RunKind: String, Sendable, Codable, CaseIterable, Identifiable {
    case hydrogenRich, oxygenRich, sulfurRich, remnant, planetary, dark, reflection, galaxy, cluster

    public var id: String { rawValue }

    /// Measured or published hydrogen-alpha, in rayleighs, from which a target counts as rich in it.
    public static let hydrogenRichR = 50.0
    /// Magnitudes of extinction from which a dark nebula counts: the "moderate" class of the target page.
    public static let darkMinimumExtinction = 1.2

    public var label: String {
        switch self {
        case .hydrogenRich: "Hydrogen-alpha rich"
        case .oxygenRich: "Oxygen rich"
        case .sulfurRich: "Sulfur rich"
        case .remnant: "Supernova remnants"
        case .planetary: "Planetary nebulae"
        case .dark: "Dark nebulae"
        case .reflection: "Reflection nebulae"
        case .galaxy: "Galaxies"
        case .cluster: "Clusters"
        }
    }

    /// The catalog type whose icon stands for the kind.
    public var iconKind: TargetKind {
        switch self {
        case .hydrogenRich, .oxygenRich, .sulfurRich: .emission
        case .remnant: .snr
        case .planetary: .pn
        case .dark: .dark
        case .reflection: .reflection
        case .galaxy: .galaxy
        case .cluster: .openCluster
        }
    }

    public func contains(_ t: Target) -> Bool {
        switch self {
        case .hydrogenRich: (t.lineIntensities?.countedValue(.hydrogen) ?? 0) >= Self.hydrogenRichR
        case .oxygenRich: t.lineTags.contains(.oxygenRich)
        case .sulfurRich: t.lineTags.contains(.sulfurRich)
        case .remnant: t.kind == .snr
        case .planetary: t.kind == .pn
        case .dark: t.kind == .dark && (t.dust?.rankingExtinction ?? 0) >= Self.darkMinimumExtinction
        case .reflection: t.kind == .reflection || t.hasContinuum
        case .galaxy: t.kind == .galaxy
        case .cluster: t.kind.isCluster
        }
    }

    private var preferred: [ImagingFilter] {
        switch self {
        case .hydrogenRich, .oxygenRich, .remnant, .planetary: [.d1, .d2]
        case .sulfurRich: [.d2, .d1]
        case .dark, .reflection, .galaxy, .cluster: [.uvIRCut, .lQuad, .irPass]
        }
    }

    /// The filter a run starts the kind with: the framework's, else the nearest one in the wheel; nil with an empty wheel.
    public func standardFilter(available: Set<ImagingFilter>) -> ImagingFilter? {
        (preferred + SNRModel.displayOrder).first { available.contains($0) }
    }

    /// Which of the ticked kinds a target is listed under, once: its own type, then the rarer line, so a remnant rich in
    /// sulfur is a row under Supernova remnants and not also under Sulfur rich and Hydrogen-alpha rich.
    public static let listingOrder: [RunKind] = [.remnant, .planetary, .dark, .galaxy, .cluster, .sulfurRich, .oxygenRich,
                                                 .hydrogenRich, .reflection]
}

extension [ImagingFilter] {
    /// "D1", "D1 and D2", "D1, D2 and IR pass".
    public var words: String {
        let names = map(\.rawValue)
        guard names.count > 1 else { return names.first ?? "" }
        return names.dropLast().joined(separator: ", ") + " and " + names.last!
    }
}
