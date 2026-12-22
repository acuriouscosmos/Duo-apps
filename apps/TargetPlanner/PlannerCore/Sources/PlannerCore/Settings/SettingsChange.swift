import Foundation

/// How much work a settings change calls for (code audit C13). Before, every change re-ranked the whole catalog
/// and rewrote the widgets and notifications, even a letter typed into the site's name.
///
/// The kinds are ordered: each one includes the work of those below it.
public enum SettingsChange: Int, Comparable, Sendable, CaseIterable {
    /// Nothing differs.
    case none
    /// Only saved: names and switches that nothing computed reads.
    case saveOnly
    /// The verdict, the plan's timings, the widget feed and the notifications are made again.
    case publish
    /// The list is re-ranked for the rig, then published.
    case ranking
    /// The night's tracks are rebuilt (site, horizon, darkness), then ranked and published.
    case tracks

    public static func < (a: SettingsChange, b: SettingsChange) -> Bool { a.rawValue < b.rawValue }

    /// One stored setting: its property name, and the kind of a change to it (`.none` when it is the same).
    struct Field: Sendable {
        let name: String
        let change: @Sendable (PlannerSettings, PlannerSettings) -> SettingsChange
    }

    private static func field<V: Equatable & Sendable>(_ name: String, _ kind: SettingsChange,
                                            _ value: @escaping @Sendable (PlannerSettings) -> V) -> Field {
        Field(name: name) { old, new in value(old) == value(new) ? .none : kind }
    }

    /// Every stored property of `PlannerSettings`. A test compares this list with the type's own properties, so a
    /// setting added later can't be left out; one left out anyway gets the full path (see `kind`).
    static let fields: [Field] = [
        // The site's name is shown in Settings only. Its place, horizon, sky brightness and time zone move the tracks.
        Field(name: "site") { old, new in
            guard old.site != new.site else { return .none }
            var renamed = old.site
            renamed.name = new.site.name
            return renamed == new.site ? .saveOnly : .tracks
        },
        field("darknessLimit", .tracks) { $0.darknessLimit },
        // A rig's name is on the widgets and in notifications; anything else about a rig changes scores.
        Field(name: "rigs") { old, new in
            guard old.rigs != new.rigs else { return .none }
            let names = Dictionary(new.rigs.map { ($0.id, $0.name) }, uniquingKeysWith: { a, _ in a })
            let renamed = old.rigs.map { rig -> Rig in
                var r = rig
                r.name = names[rig.id] ?? rig.name
                return r
            }
            return renamed == new.rigs ? .publish : .ranking
        },
        field("activeRigID", .ranking) { $0.activeRigID },
        field("minimumWindowMinutes", .ranking) { $0.minimumWindowMinutes },
        field("flags", .ranking) { $0.flags },
        field("rankGuessesLower", .ranking) { $0.rankGuessesLower },
        field("mosaicRigIDs", .ranking) { $0.mosaicRigIDs },
        field("filtersInWheel", .ranking) { $0.filtersInWheel },
        field("narrowbandMoonlight", .ranking) { $0.narrowbandMoonlight },
        // The verdict and the plan's clear-sky test read the thresholds; the ranking does not.
        field("thresholds", .publish) { $0.thresholds },
        field("notificationsOn", .publish) { $0.notificationsOn },
        field("notifyHour", .publish) { $0.notifyHour },
        field("notifyMinute", .publish) { $0.notifyMinute },
        field("logReminderOn", .publish) { $0.logReminderOn },
        // Plan timings and the panels named on the widgets.
        field("meridianFlipLoss", .publish) { $0.meridianFlipLoss },
        field("setupMinutes", .publish) { $0.setupMinutes },
        field("flipMinutes", .publish) { $0.flipMinutes },
        field("minimumPanelHours", .publish) { $0.minimumPanelHours },
        // Plans keep each filter inside its rule; the ranking has no Moon rule.
        field("moonRules", .publish) { $0.moonRules },
        // Weighs a target whose season is ending in tonight's plan.
        field("clearNightsShot", .publish) { $0.clearNightsShot },
        // Read when the project watch is refreshed, which the app does for this switch by itself.
        field("seasonAlertOn", .saveOnly) { $0.seasonAlertOn },
    ]

    /// The heaviest kind among the settings that differ. A difference no listed setting accounts for (a property
    /// added without a line above) takes the full path, so the list or the widgets can't go stale.
    public static func kind(from old: PlannerSettings, to new: PlannerSettings) -> SettingsChange {
        guard old != new else { return .none }
        let kind = fields.map { $0.change(old, new) }.max() ?? .none
        return kind == .none ? .tracks : kind
    }
}
