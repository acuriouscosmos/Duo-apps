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
    /// Planner: a block that spans the target's transit loses 10 minutes to the meridian flip (CEM26).
    public var meridianFlipLoss = true
    /// Rigs with mosaics on (spec default off for both).
    public var mosaicRigIDs: Set<String> = []
    /// Filters in the wheel (Jake, 2026-12-16: UV/IR cut and IR pass in, L-Quad out for a while).
    public var filtersInWheel: Set<ImagingFilter> = PlannerSettings.defaultFilters
    public static let defaultFilters: Set<ImagingFilter> = [.d1, .d2, .uvIRCut, .irPass]
    /// Plans: share of the Moon's sky brightening that counts against D1 and D2 blocks.
    public var narrowbandMoonlight = Scorer.narrowbandMoonlight
    /// Morning reminder to log hours after a usable night with a plan (audit F9, package 5; default on).
    public var logReminderOn = true
    /// An alert when a target in progress has under three weeks of season left and hours still to go (feature
    /// audit FS4; default on, once per target per season).
    public var seasonAlertOn = true
    /// Planner (audit F13, package 7): minutes lost to slew, plate solve, focus and guiding settle at each target,
    /// and to a meridian flip; spec values 10 and 10.
    public var setupMinutes = 10.0
    public var flipMinutes = 10.0
    /// Mosaics: the least time a panel gets in a night; a block shoots one or two panels (those with the fewest hours).
    public var minimumPanelHours = 2.0
    /// When each filter may shoot while the Moon is about (run planner, Jake, 2026-12-21).
    public var moonRules = MoonRules()
    /// The share of clear nights Jake images, for the likely finish of a run (weather-aware runs, Phase B).
    public var clearNightsShot = 0.5

    public init() {}

    public var plannerConfig: PlannerConfig {
        PlannerConfig(meridianFlip: meridianFlipLoss, setupMinutes: setupMinutes, flipMinutes: flipMinutes)
    }

    public var estimatePenalty: Double { rankGuessesLower ? Scorer.estimatePenalty : 1 }

    public var activeRig: Rig { rigs.first { $0.id == activeRigID } ?? rigs.first ?? .fra400 }

    enum CodingKeys: String, CodingKey {
        case site, rigs, activeRigID, darknessLimit, minimumWindowMinutes, flags, rankGuessesLower,
             thresholds, notificationsOn, notifyHour, notifyMinute, meridianFlipLoss,
             mosaicRigIDs, filtersInWheel, narrowbandMoonlight, logReminderOn, setupMinutes, flipMinutes,
             minimumPanelHours, seasonAlertOn, moonRules, clearNightsShot
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = PlannerSettings()
        // Strict reads throw on a bad value so the caller keeps the file; lenient reads (a recovery after a
        // failed strict read, see SafeStore) take the default for anything that doesn't decode.
        let l = decoder.isLenient
        site = try c.field(Site.self, .site, lenient: l) ?? d.site
        rigs = try c.list(Rig.self, .rigs, lenient: l).flatMap { $0.isEmpty ? nil : $0 } ?? d.rigs
        activeRigID = try c.field(String.self, .activeRigID, lenient: l) ?? d.activeRigID
        darknessLimit = try c.field(DarknessLimit.self, .darknessLimit, lenient: l) ?? d.darknessLimit
        minimumWindowMinutes = try c.field(Double.self, .minimumWindowMinutes, lenient: l) ?? d.minimumWindowMinutes
        flags = try c.dict(TargetFlag.self, .flags, lenient: l) ?? d.flags
        rankGuessesLower = try c.field(Bool.self, .rankGuessesLower, lenient: l) ?? d.rankGuessesLower
        thresholds = try c.field(Thresholds.self, .thresholds, lenient: l) ?? d.thresholds
        notificationsOn = try c.field(Bool.self, .notificationsOn, lenient: l) ?? d.notificationsOn
        notifyHour = try c.field(Int.self, .notifyHour, lenient: l) ?? d.notifyHour
        notifyMinute = try c.field(Int.self, .notifyMinute, lenient: l) ?? d.notifyMinute
        meridianFlipLoss = try c.field(Bool.self, .meridianFlipLoss, lenient: l) ?? d.meridianFlipLoss
        mosaicRigIDs = try c.field(Set<String>.self, .mosaicRigIDs, lenient: l) ?? d.mosaicRigIDs
        narrowbandMoonlight = try c.field(Double.self, .narrowbandMoonlight, lenient: l) ?? d.narrowbandMoonlight
        logReminderOn = try c.field(Bool.self, .logReminderOn, lenient: l) ?? d.logReminderOn
        seasonAlertOn = try c.field(Bool.self, .seasonAlertOn, lenient: l) ?? d.seasonAlertOn
        setupMinutes = try c.field(Double.self, .setupMinutes, lenient: l) ?? d.setupMinutes
        flipMinutes = try c.field(Double.self, .flipMinutes, lenient: l) ?? d.flipMinutes
        minimumPanelHours = try c.field(Double.self, .minimumPanelHours, lenient: l) ?? d.minimumPanelHours
        moonRules = try c.field(MoonRules.self, .moonRules, lenient: l) ?? d.moonRules
        clearNightsShot = min(max(try c.field(Double.self, .clearNightsShot, lenient: l) ?? d.clearNightsShot, 0.05), 1)
        // Unknown filter names (a later version's) are skipped rather than failing the whole file.
        if let names = try c.field([String].self, .filtersInWheel, lenient: l) {
            filtersInWheel = Set(names.compactMap(ImagingFilter.init(rawValue:)))
        }
    }

    /// Defaults when the file is missing or unreadable. The app uses `loadSafely`, which keeps an unreadable file.
    public static func load(from url: URL) -> PlannerSettings {
        guard let data = try? Data(contentsOf: url),
              let s = try? JSONDecoder().decode(PlannerSettings.self, from: data) else { return PlannerSettings() }
        return s
    }

    /// Reads the file; a file that fails a strict read is copied to `keepIn` and reported (audit B1).
    public static func loadSafely(from url: URL, keepIn: URL, now: Date = .now) -> LoadOutcome<PlannerSettings> {
        SafeStore.load(PlannerSettings.self, from: url, keepIn: keepIn, empty: PlannerSettings(), now: now,
                       dates: .deferredToDate)
    }

    public func save(to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(self).write(to: url, options: .atomic)
    }
}
