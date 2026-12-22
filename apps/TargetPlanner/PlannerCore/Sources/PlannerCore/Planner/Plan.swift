import Foundation

/// Hours captured on one night for one target. Since the record (feature audit FS1) logs belong to the target
/// (`TargetRecord.logs`); a plan entry's `logs` are the ones that match its rig and framing.
public struct HourLog: Codable, Sendable, Hashable {
    /// Noon (local) of the date whose evening started the night.
    public var night: Date
    public var hours: Double
    /// Mosaic panel index, for a mosaic.
    public var panel: Int?
    /// The filter shot (nil in logs written before per-filter goals: the entry's filter; the record always sets it).
    public var filter: ImagingFilter?
    /// Entered as subs × seconds (audit F9): the count and length kept so the editor shows them again.
    /// nil for hours entered directly and in logs from before package 5. `hours` is always the total.
    public var subs: Int?
    public var subSeconds: Double?
    /// The rig that shot it (FS1). nil only inside a plan entry read from a file older than the record.
    public var rigID: String?
    /// The mosaic grid `panel` counts in, "rows x columns" (`MosaicSpec.gridKey`); nil for a single frame.
    public var grid: String?
    /// The night's conditions, kept as a record (FS5). Nothing ranks or plans from them.
    public var conditions: NightConditions?

    public init(night: Date, hours: Double, panel: Int? = nil, filter: ImagingFilter? = nil, rigID: String? = nil,
                grid: String? = nil) {
        self.night = night
        self.hours = hours
        self.panel = panel
        self.filter = filter
        self.rigID = rigID
        self.grid = grid
    }

    /// A log entered as a number of subs of one length; hours = subs × seconds / 3600.
    public init(night: Date, subs: Int, subSeconds: Double, panel: Int? = nil, filter: ImagingFilter? = nil,
                rigID: String? = nil, grid: String? = nil) {
        self.init(night: night, hours: Self.hours(subs: subs, seconds: subSeconds), panel: panel, filter: filter,
                  rigID: rigID, grid: grid)
        self.subs = subs
        self.subSeconds = subSeconds
    }

    public static func hours(subs: Int, seconds: Double) -> Double { Double(max(subs, 0)) * max(seconds, 0) / 3600 }

    /// Same night (noons within an hour of each other), panel and filter (nil filter = the entry's `filter`).
    public func sameSlot(as other: HourLog, entryFilter: ImagingFilter) -> Bool {
        abs(night.timeIntervalSince(other.night)) < 3600 && panel == other.panel
            && (filter ?? entryFilter) == (other.filter ?? entryFilter)
    }

    /// Same slot in a target's record: night, rig, filter, panel and grid. One log is kept per slot.
    public func sameRecordSlot(as other: HourLog) -> Bool {
        abs(night.timeIntervalSince(other.night)) < 3600 && panel == other.panel && filter == other.filter
            && rigID == other.rigID && grid == other.grid
    }
}

public struct PlanEntry: Codable, Sendable, Equatable, Identifiable {
    public var id: UUID
    public var targetID: String
    public var targetName: String
    public var filter: ImagingFilter
    /// The level this entry is shot to (spec: "When an entry reaches its chosen level").
    public var goal: ResultLevel
    /// The target's logs that count for this entry: same rig as the plan and same framing (a single frame, or the
    /// same mosaic grid). A copy kept in step by `UserLog` (feature audit FS1); the record is `TargetRecord.logs`,
    /// so hours carry from one plan to the next and outlive the plan. Saved files from before the record hold
    /// the logs here; they are moved to the record when read.
    public internal(set) var logs: [HourLog]
    /// Set when the entry is a mosaic (spec, Phase 5: a mosaic is one plan entry).
    public var mosaic: MosaicSpec?
    /// Hours wanted per filter, by filter raw value (Jake, 2026-12-16: the project's filters and hours).
    /// For a mosaic they're totals over all panels. nil or empty: no hour goals (older plans).
    public var hourGoals: [String: Double]?
    /// A single frame's centre moved off the target (audit F15: centred for the group, or moved on the map), J2000
    /// degrees; nil = the target's own position. A mosaic keeps its moved centre on `mosaic` instead. Optional, so
    /// older plans still load.
    public var centreRA: Double?
    public var centreDec: Double?

    /// The filters this entry is shot with, by raw value, when a run chose them (Jake, 2026-12-22: both D1 and D2 on a
    /// remnant, UV/IR cut and IR pass on a dark nebula). They limit the hour goals to the ones shot here; without
    /// goals they share the nights evenly. nil: `filter` alone, or every filter with an hour goal. Optional, so older
    /// plans still load.
    public var filterNames: [String]?

    /// A run's standby (weather-aware runs, Jake, 2026-12-22): shot only in hours no other entry can use. Read through
    /// `Plan.isStandby`. Optional and nil unless set, so older plans load unchanged.
    public var standby: Bool?

    /// `filterNames` in display order; nil when none was chosen.
    public var chosenFilters: [ImagingFilter]? {
        get {
            let names = Set(filterNames ?? [])
            let found = SNRModel.displayOrder.filter { names.contains($0.rawValue) }
            return found.isEmpty ? nil : found
        }
        set { filterNames = newValue?.map(\.rawValue) }
    }

    /// Every filter the entry is shot with, in display order: those with an hour goal, else the chosen ones, else its own.
    public var plannedFilters: [ImagingFilter] { goals.isEmpty ? chosenFilters ?? [filter] : goals.map { $0.filter } }

    /// Adds a filter to the chosen ones; nothing to do where none were chosen.
    public mutating func include(_ f: ImagingFilter) {
        if let chosen = chosenFilters, !chosen.contains(f) { chosenFilters = chosen + [f] }
    }

    public var centre: Equatorial? {
        get { centreRA.flatMap { ra in centreDec.map { Equatorial(ra: ra, dec: $0) } } }
        set {
            centreRA = newValue?.ra
            centreDec = newValue?.dec
        }
    }

    public init(id: UUID = UUID(), targetID: String, targetName: String, filter: ImagingFilter,
                goal: ResultLevel = .clean, logs: [HourLog] = [], mosaic: MosaicSpec? = nil) {
        self.id = id
        self.targetID = targetID
        self.targetName = targetName
        self.filter = filter
        self.goal = goal
        self.logs = logs
        self.mosaic = mosaic
    }

    /// "NGC 7000" or "NGC 7000, 2 × 2 mosaic".
    public var displayName: String { mosaic.map { "\(targetName), \($0.label) mosaic" } ?? targetName }

    public var loggedHours: Double { logs.reduce(0) { $0 + $1.hours } }

    /// Hour goals by filter, in display order (D1, D2, L-Quad): of the chosen filters only, when a run chose them.
    /// `hourGoals` keeps the others, so the target's record doesn't lose them.
    public var goals: [(filter: ImagingFilter, hours: Double)] {
        let chosen = chosenFilters
        return SNRModel.displayOrder.compactMap { f in
            chosen?.contains(f) == false ? nil : hourGoals?[f.rawValue].map { (f, $0) }
        }
    }

    public mutating func setGoal(_ hours: Double?, for f: ImagingFilter) {
        var g = hourGoals ?? [:]
        g[f.rawValue] = hours.map { max($0, 0.5) }
        hourGoals = g
        if hours != nil {
            include(f)
        } else if let chosen = chosenFilters, chosen.count > 1 {
            chosenFilters = chosen.filter { $0 != f }
        }
    }

    /// The first hour goal of an entry without any. Its other filters get one too: an entry with goals is shot only with the
    /// filters that have one, so a goal for D1 alone would quietly stop its D2. `hours` gives each filter its start.
    public mutating func startGoals(with f: ImagingFilter, hours: (ImagingFilter) -> Double) {
        guard goals.isEmpty else { return setGoal(hourGoals?[f.rawValue] ?? hours(f), for: f) }
        for g in plannedFilters.filter({ $0 != f }) + [f] { setGoal(hourGoals?[g.rawValue] ?? hours(g), for: g) }
    }

    /// No hour goals: the filters that had one are the entry's chosen filters from then on.
    public mutating func clearGoals() {
        guard !goals.isEmpty else { return }
        let shot = plannedFilters
        hourGoals = nil
        chosenFilters = shot
        if !shot.contains(filter) { filter = shot[0] }
    }

    /// Hours logged with one filter (logs without a filter count as the entry's filter).
    public func loggedHours(filter f: ImagingFilter) -> Double {
        logs.filter { ($0.filter ?? filter) == f }.reduce(0) { $0 + $1.hours }
    }

    public func remaining(_ f: ImagingFilter) -> Double {
        max((hourGoals?[f.rawValue] ?? 0) - loggedHours(filter: f), 0)
    }

    /// Every hour goal reached (false without goals).
    public var goalsMet: Bool { !goals.isEmpty && goals.allSatisfy { loggedHours(filter: $0.filter) >= $0.hours - 1e-9 } }

    /// Total hours wanted and logged toward the goals (logged hours capped at each goal).
    public var goalProgress: (logged: Double, goal: Double) {
        goals.reduce((0, 0)) { acc, g in (acc.0 + min(loggedHours(filter: g.filter), g.hours), acc.1 + g.hours) }
    }

    /// Filters that still want hours, in display order. Without goals all it is shot with; with every goal met the first.
    public var openFilters: [ImagingFilter] {
        guard !goals.isEmpty else { return plannedFilters }
        let open = goals.map { $0.filter }.filter { remaining($0) > 1e-9 }
        return open.isEmpty ? [goals[0].filter] : open
    }

    /// Share of one filter's goal still to go (1 without a goal for it).
    public func shareLeft(_ f: ImagingFilter) -> Double {
        guard let goal = goals.first(where: { $0.filter == f })?.hours, goal > 0 else { return 1 }
        return remaining(f) / goal
    }

    /// The filter furthest from its goal, whatever the Moon does. The filter of one night comes from
    /// `PlanNight`, which knows the Moon rules; this stands in while no night has been worked out.
    public var leadingFilter: ImagingFilter {
        let open = openFilters
        return open.max { shareLeft($0) < shareLeft($1) } ?? filter
    }

    /// Hours per filter for display: each goal with its hours captured; without goals, every filter logged
    /// (the entry's filter first, shown even at 0).
    public var hoursByFilter: [(filter: ImagingFilter, logged: Double, goal: Double?)] {
        if !goals.isEmpty { return goals.map { ($0.filter, loggedHours(filter: $0.filter), $0.hours) } }
        let used = Set(logs.map { $0.filter ?? filter }).union(plannedFilters)
        let order = [filter] + SNRModel.displayOrder.filter { $0 != filter && used.contains($0) }
        return order.map { ($0, loggedHours(filter: $0), nil) }
    }

    public func loggedHours(panel: Int) -> Double { logs.filter { $0.panel == panel }.reduce(0) { $0 + $1.hours } }

    /// Hours per mosaic panel, with one filter (nil: every filter). For picking tonight's panels (audit F13).
    public func panelHours(filter f: ImagingFilter?) -> [Int: Double] {
        var out: [Int: Double] = [:]
        for log in logs {
            guard let p = log.panel, f == nil || (log.filter ?? filter) == f else { continue }
            out[p, default: 0] += log.hours
        }
        return out
    }

    /// Share of the hour goals still to go (1 without goals): the planner weighs entries by it (audit F13).
    public var shareLeft: Double {
        let g = goalProgress
        return g.goal > 0 ? max(g.goal - g.logged, 0) / g.goal : 1
    }

    static func sameNight(_ a: Date, _ b: Date) -> Bool { abs(a.timeIntervalSince(b)) < 3600 }

    /// Hours on one night (all panels together when `panel` is nil; all filters when `filter` is nil).
    public func hours(on night: Date, panel: Int? = nil, filter f: ImagingFilter? = nil) -> Double {
        logs.filter { Self.sameNight($0.night, night) && (panel == nil || $0.panel == panel)
            && (f == nil || ($0.filter ?? filter) == f) }.reduce(0) { $0 + $1.hours }
    }

    // MARK: Log list (audit F9, package 5)

    /// The logs grouped by night, newest night first; within a night by panel, then filter.
    public var logsByNight: [(night: Date, logs: [HourLog])] {
        var groups: [(night: Date, logs: [HourLog])] = []
        for log in logs.sorted(by: { $0.night > $1.night }) {
            if let last = groups.indices.last, Self.sameNight(groups[last].night, log.night) {
                groups[last].logs.append(log)
            } else {
                groups.append((log.night, [log]))
            }
        }
        return groups.map { g in
            (g.night, g.logs.sorted { ($0.panel ?? -1, ($0.filter ?? filter).rawValue) < ($1.panel ?? -1, ($1.filter ?? filter).rawValue) })
        }
    }

    /// A log already in the slot `new` would take, other than `old` itself (the editor warns before replacing it).
    public func conflict(for new: HourLog, replacing old: HourLog?) -> HourLog? {
        logs.first { $0.sameSlot(as: new, entryFilter: filter) && $0 != old }
    }

    /// Saves an edited or new log: removes `old` (when editing), then puts `new` in its slot, replacing any log that
    /// was there (one log per night, panel and filter). A log with no hours is removed instead.
    /// Changes this entry's copy only: the app logs through `UserLog.saveLog`.
    mutating func replaceLog(_ old: HourLog?, with new: HourLog) {
        if let old, let i = logs.firstIndex(of: old) { logs.remove(at: i) }
        logs.removeAll { $0.sameSlot(as: new, entryFilter: filter) }
        if new.hours > 0 {
            logs.append(new)
            logs.sort { $0.night < $1.night }
        }
    }

    mutating func removeLog(_ log: HourLog) {
        if let i = logs.firstIndex(of: log) { logs.remove(at: i) }
    }

    /// A mosaic's hours per panel over every night (audit F9): the total and the hours per filter, panels in index
    /// order. Logs without a panel (none are written for mosaics) are left out.
    public func panelTotals(panels: Int) -> [(panel: Int, total: Double, byFilter: [(filter: ImagingFilter, hours: Double)])] {
        (0..<max(panels, 0)).map { p in
            let mine = logs.filter { $0.panel == p }
            let byFilter = SNRModel.displayOrder.compactMap { f -> (filter: ImagingFilter, hours: Double)? in
                let h = mine.filter { ($0.filter ?? filter) == f }.reduce(0) { $0 + $1.hours }
                return h > 0 ? (f, h) : nil
            }
            return (p, mine.reduce(0) { $0 + $1.hours }, byFilter)
        }
    }

    /// Sets the hours for one night, panel (for a mosaic) and filter; 0 removes the log. No filter means the entry's
    /// own filter, so another filter's log for the same night is left alone (code audit C5: it used to be merged).
    /// Changes this entry's copy only: the app logs through `UserLog.setHours`.
    mutating func setHours(_ hours: Double, on night: Date, panel: Int? = nil, filter f: ImagingFilter? = nil) {
        let wanted = f ?? filter
        logs.removeAll { Self.sameNight($0.night, night) && $0.panel == panel && ($0.filter ?? filter) == wanted }
        if hours > 0 {
            logs.append(HourLog(night: night, hours: hours, panel: panel, filter: f))
            logs.sort { $0.night < $1.night }
        }
    }
}

public enum PlanStatus: String, Codable, Sendable, CaseIterable {
    case active, paused, finished

    public var label: String {
        switch self {
        case .active: "Active"
        case .paused: "Paused"
        case .finished: "Finished"
        }
    }
}

/// An ordered list of 1 to 4 targets kept for several nights (spec, Keeping a plan).
public struct Plan: Codable, Sendable, Equatable, Identifiable {
    /// A plan made by hand, and any saved plan.
    public static let maxEntries = 4
    /// A new run holds this many, plus a standby (Jake, 2026-12-22). In 17 years of local weather two targets got 69 hours
    /// each in a middle 60-night run and three got 55. Saved plans keep every target they have.
    public static let maxRunEntries = 2

    public var id: UUID
    public var name: String
    public var rigID: String
    public var entries: [PlanEntry]
    public var created: Date
    /// Noon of the first night.
    public var firstNight: Date
    public var nights: Int
    public var status: PlanStatus
    /// Kept until every entry's hour goals are logged, instead of for `nights` (Jake, 2026-12-16).
    /// nil in plans saved before this: kept for `nights`.
    public var keepUntilGoals: Bool?

    /// The order is chosen fresh each night, among the entries the Moon rules allow, instead of the listed one (run
    /// planner, Phase B: the best order flips with the Moon). nil in plans saved before this: the listed order.
    public var orderEachNight: Bool?

    public var untilGoals: Bool { keepUntilGoals ?? false }
    public var choosesOrder: Bool { orderEachNight ?? false }

    /// "Keep for" offers up to this many nights: a 60-night run is saved whole.
    public static let maxNights = 60

    public init(id: UUID = UUID(), name: String, rigID: String, entries: [PlanEntry], created: Date = .now,
                firstNight: Date, nights: Int = 5, status: PlanStatus = .active, keepUntilGoals: Bool? = nil,
                orderEachNight: Bool? = nil) {
        self.keepUntilGoals = keepUntilGoals
        self.orderEachNight = orderEachNight
        self.id = id
        self.name = name
        self.rigID = rigID
        self.entries = entries
        self.created = created
        self.firstNight = firstNight
        self.nights = nights
        self.status = status
    }

    /// 1 on the first night; counts calendar nights, clear or not.
    public func nightNumber(of night: Date, timeZone: TimeZone) -> Int {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = timeZone
        let d = cal.dateComponents([.day], from: cal.startOfDay(for: firstNight), to: cal.startOfDay(for: night)).day ?? 0
        return d + 1
    }

    /// Kept until goals: over when every entry has reached its hours. Otherwise: past its nights.
    public func isOver(at night: Date, timeZone: TimeZone) -> Bool {
        untilGoals ? mainEntries.allSatisfy(\.goalsMet) : nightNumber(of: night, timeZone: timeZone) > nights
    }

    /// The entry only fills hours the others can't use. In a plan with nothing but standbys they are its targets.
    public func isStandby(_ e: PlanEntry) -> Bool { e.standby == true && entries.contains { $0.standby != true } }

    /// The entries the plan is about: all but a standby.
    public var mainEntries: [PlanEntry] { entries.filter { !isStandby($0) } }

    /// An entry stops once its hour goals are met: in a plan kept until goals, and in one that chooses its order (a
    /// run hands the time on).
    public var stopsAtGoals: Bool { untilGoals || choosesOrder }

    /// Entries still shot: all of them, except those whose goals are met in a plan that stops at goals.
    public func isShooting(_ e: PlanEntry) -> Bool { !(stopsAtGoals && e.goalsMet) }
}

/// A plan entry's timing on one night.
public struct EntryTiming: Codable, Sendable, Equatable {
    public var entryID: UUID
    public var start: Date?
    public var end: Date?
    public var dropped: DropReason?
    /// The filter this night's block uses, by the Moon rules and the hours still wanted (`PlanNight`); nil when timed
    /// from tracks alone.
    public var filter: ImagingFilter? = nil
    public var meanAltitude: Double?
    public var moonSeparation: Double?
    /// "From now" (audit F1): the block ended before now; shown greyed with its whole-night times.
    public var past: Bool = false
    /// Meridian flip: the block spans the target's transit (audit F8).
    public var flip: Date? = nil
    /// Altitude at the block's first and last step (audit F8).
    public var startAltitude: Double? = nil
    public var endAltitude: Double? = nil
    /// When the target clears and leaves the horizon profile tonight, from the whole night (audit F8).
    public var horizon: HorizonWindow? = nil

    public var hours: Double { (start != nil && end != nil) ? end!.timeIntervalSince(start!) / 3600 : 0 }
}

/// When a target is above the horizon profile in the dark window (audit F8). `clears` is nil when it is already
/// up at the start of the dark window, `leaves` nil when it is still up at the end.
public struct HorizonWindow: Codable, Sendable, Equatable {
    public var clears: Date?
    public var leaves: Date?

    public init(clears: Date?, leaves: Date?) {
        self.clears = clears
        self.leaves = leaves
    }
}

extension PlanTrack {
    /// The first and last steps above the horizon profile, as clock times; nil when never above it.
    public func horizonWindow(steps: [Date]) -> HorizonWindow? {
        let n = min(up.count, steps.count)
        guard let first = (0..<n).first(where: { up[$0] > 0 }), let last = (0..<n).last(where: { up[$0] > 0 }) else { return nil }
        return HorizonWindow(clears: first > 0 ? steps[first] : nil,
                             leaves: last < n - 1 ? steps[last].addingTimeInterval(NightContext.stepMinutes * 60) : nil)
    }
}

extension Plan {
    /// Re-times this plan on one night: same order, new hand-offs, short entries dropped for the night.
    /// `from` ("From now", audit F1): entries whose whole-night block ended by that step are kept as they were and
    /// marked `past`; the rest are re-timed over the steps from `from` on, so their blocks start at or after it.
    /// `bias`: each entry's filter this night, and what a plan that chooses its order weighs its entries by.
    public func timings(tracks: [PlanTrack], steps: [Date], config: PlannerConfig, from: Int = 0,
                        bias: EntryBias = EntryBias()) -> [EntryTiming] {
        let index = Dictionary(tracks.enumerated().map { ($1.targetID, $0) }, uniquingKeysWith: { a, _ in a })
        var whole = wholeNightTimings(tracks: tracks, steps: steps, config: config, bias: bias)
        for i in whole.indices {
            if let ti = index[entries[i].targetID] { whole[i].horizon = tracks[ti].horizonWindow(steps: steps) }
        }
        guard from > 0, !steps.isEmpty else { return whole }
        let now = from < steps.count ? steps[from] : steps[steps.count - 1].addingTimeInterval(NightContext.stepMinutes * 60)
        let past = Set(whole.filter { $0.dropped == nil && ($0.end.map { $0 <= now } ?? false) }.map(\.entryID))
        var rest: [UUID: EntryTiming] = [:]
        if from < steps.count {
            var remaining = self
            remaining.entries = entries.filter { !past.contains($0.id) }
            let sliced = remaining.wholeNightTimings(tracks: tracks.map { $0.sliced(from: from) },
                                                     steps: Array(steps[from...]), config: config, bias: bias)
            for t in sliced { rest[t.entryID] = t }
        }
        return whole.map { w in
            var t: EntryTiming
            if past.contains(w.entryID) {
                t = w
                t.past = true
            } else if let r = rest[w.entryID] {
                t = r
            } else {
                // The dark window is over.
                t = w.dropped == .goalMet ? w : EntryTiming(entryID: w.entryID, dropped: .notUp, filter: w.filter)
            }
            t.horizon = w.horizon
            return t
        }
    }

    func wholeNightTimings(tracks: [PlanTrack], steps: [Date], config: PlannerConfig,
                           bias: EntryBias = EntryBias()) -> [EntryTiming] {
        let index = Dictionary(tracks.enumerated().map { ($1.targetID, $0) }, uniquingKeysWith: { a, _ in a })
        let result = arrange(tracks: tracks, config: config, bias: bias)
        let stepSeconds = NightContext.stepMinutes * 60
        return entries.map { entry in
            let filter = bias.filters[entry.targetID]
            guard isShooting(entry) else { return EntryTiming(entryID: entry.id, dropped: .goalMet, filter: filter) }
            guard let ti = index[entry.targetID] else {
                return EntryTiming(entryID: entry.id, dropped: .notUp, filter: filter)
            }
            if let block = result.option?.blocks.first(where: { $0.track == ti }), !steps.isEmpty {
                let t = tracks[ti]
                let range = block.start..<block.end
                let alt = range.map { t.altitude[$0] }.reduce(0, +) / Double(max(range.count, 1))
                let seps = range.compactMap { t.moonSeparation[$0] }
                var timing = EntryTiming(entryID: entry.id, start: steps[block.start],
                                         end: steps[block.end - 1].addingTimeInterval(stepSeconds), dropped: nil, filter: filter,
                                         meanAltitude: alt,
                                         moonSeparation: seps.isEmpty ? nil : seps.reduce(0, +) / Double(seps.count))
                timing.startAltitude = t.altitude[block.start]
                timing.endAltitude = t.altitude[block.end - 1]
                // The mount flips when the target crosses the meridian inside the block, whether or not the
                // planner charges the 10 minutes for it.
                if let tau = t.transitStep, block.start < tau, tau < block.end { timing.flip = steps[tau] }
                return timing
            }
            let reason = result.dropped.first { $0.track == ti }?.reason ?? .tooShort
            return EntryTiming(entryID: entry.id, dropped: reason, filter: filter)
        }
    }
}

/// One finished, fully calibrated integration and the signal-to-noise PixInsight measured for it, in decibels
/// (Jake, 2026-12-17). Kept with the target, rig, filter and hours so it can be compared with integration
/// time later. Record only: nothing in the app uses it for estimates or ranking.
public struct IntegrationResult: Codable, Sendable, Equatable, Identifiable {
    public var id: UUID
    public var date: Date
    public var targetID: String
    public var targetName: String
    public var rigID: String
    public var filter: ImagingFilter
    public var snrDB: Double
    public var hours: Double
    public var note: String

    public init(id: UUID = UUID(), date: Date, targetID: String, targetName: String, rigID: String,
                filter: ImagingFilter, snrDB: Double, hours: Double, note: String = "") {
        self.id = id
        self.date = date
        self.targetID = targetID
        self.targetName = targetName
        self.rigID = rigID
        self.filter = filter
        self.snrDB = snrDB
        self.hours = hours
        self.note = note
    }
}
