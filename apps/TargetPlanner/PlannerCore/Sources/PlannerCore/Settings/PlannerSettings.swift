import Foundation

/// Everything the user sets (spec, Settings model), stored as JSON in Application Support.
/// Decoding tolerates missing keys so later versions can add fields.
public struct PlannerSettings: Codable, Sendable, Equatable {
    public var site: Site = .home
    public var rigs: [Rig] = Rig.defaults
    public var activeRigID: String = Rig.fra400.id
    public var darknessLimit: DarknessLimit = .astronomical
    public var minimumWindowMinutes: Double = 60
    /// History flags by target id.
    public var flags: [String: TargetFlag] = [:]
    /// Halve C for targets whose brightness is a type default (Jake, 2026-12-13: a toggle, default on).
    public var rankGuessesLower = true
    public var thresholds = Thresholds()
    /// Daily verdict notification (spec default 4:00 PM local).
    public var notificationsOn = true
    public var notifyHour = 16
    public var notifyMinute = 0
    /// Fraction of time on target that reaches the stack (spec 0.765; adjustable, Jake 2026-12-13).
    public var framesKept = SNRModel.defaultFramesKept
    /// Planner: a block that spans the target's transit loses 10 minutes to the meridian flip (CEM26).
    public var meridianFlipLoss = true
    /// Rigs with mosaics on (spec default off for both).
    public var mosaicRigIDs: Set<String> = []
    /// Filters in the wheel (Jake, 2026-12-16: UV/IR cut and IR pass in, L-Quad out for a while).
    public var filtersInWheel: Set<ImagingFilter> = PlannerSettings.defaultFilters
    public static let defaultFilters: Set<ImagingFilter> = [.d1, .d2, .uvIRCut, .irPass]
    /// Plans: share of the Moon's sky brightening that counts against D1 and D2 blocks.
    public var narrowbandMoonlight = Scorer.narrowbandMoonlight
    /// Hour estimates: Hα level of the faint structure a finished image should show (rayleighs).
    public var faintStructureR = SNRModel.defaultFaintStructureR

    public init() {}

    public var estimatePenalty: Double { rankGuessesLower ? Scorer.estimatePenalty : 1 }

    public var activeRig: Rig { rigs.first { $0.id == activeRigID } ?? rigs.first ?? .fra400 }

    enum CodingKeys: String, CodingKey {
        case site, rigs, activeRigID, darknessLimit, minimumWindowMinutes, flags, rankGuessesLower,
             thresholds, notificationsOn, notifyHour, notifyMinute, framesKept, meridianFlipLoss,
             mosaicRigIDs, filtersInWheel, narrowbandMoonlight, faintStructureR
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = PlannerSettings()
        site = try c.decodeIfPresent(Site.self, forKey: .site) ?? d.site
        rigs = try c.decodeIfPresent([Rig].self, forKey: .rigs) ?? d.rigs
        activeRigID = try c.decodeIfPresent(String.self, forKey: .activeRigID) ?? d.activeRigID
        darknessLimit = try c.decodeIfPresent(DarknessLimit.self, forKey: .darknessLimit) ?? d.darknessLimit
        minimumWindowMinutes = try c.decodeIfPresent(Double.self, forKey: .minimumWindowMinutes) ?? d.minimumWindowMinutes
        flags = try c.decodeIfPresent([String: TargetFlag].self, forKey: .flags) ?? d.flags
        rankGuessesLower = try c.decodeIfPresent(Bool.self, forKey: .rankGuessesLower) ?? d.rankGuessesLower
        thresholds = try c.decodeIfPresent(Thresholds.self, forKey: .thresholds) ?? d.thresholds
        notificationsOn = try c.decodeIfPresent(Bool.self, forKey: .notificationsOn) ?? d.notificationsOn
        notifyHour = try c.decodeIfPresent(Int.self, forKey: .notifyHour) ?? d.notifyHour
        notifyMinute = try c.decodeIfPresent(Int.self, forKey: .notifyMinute) ?? d.notifyMinute
        framesKept = try c.decodeIfPresent(Double.self, forKey: .framesKept) ?? d.framesKept
        meridianFlipLoss = try c.decodeIfPresent(Bool.self, forKey: .meridianFlipLoss) ?? d.meridianFlipLoss
        mosaicRigIDs = try c.decodeIfPresent(Set<String>.self, forKey: .mosaicRigIDs) ?? d.mosaicRigIDs
        narrowbandMoonlight = try c.decodeIfPresent(Double.self, forKey: .narrowbandMoonlight) ?? d.narrowbandMoonlight
        faintStructureR = try c.decodeIfPresent(Double.self, forKey: .faintStructureR) ?? d.faintStructureR
        // Unknown filter names (a later version's) are skipped rather than failing the whole file.
        if let names = try c.decodeIfPresent([String].self, forKey: .filtersInWheel) {
            filtersInWheel = Set(names.compactMap(ImagingFilter.init(rawValue:)))
        }
    }

    /// Defaults when the file is missing or unreadable.
    public static func load(from url: URL) -> PlannerSettings {
        guard let data = try? Data(contentsOf: url),
              let s = try? JSONDecoder().decode(PlannerSettings.self, from: data) else { return PlannerSettings() }
        return s
    }

    public func save(to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(self).write(to: url, options: .atomic)
    }
}
