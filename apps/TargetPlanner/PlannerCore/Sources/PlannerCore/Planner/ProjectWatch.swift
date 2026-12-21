import Foundation

/// Status follows the work (feature audit FS3).
public enum TargetStatus {
    /// The status once hours are logged on a target: no status and Shortlist become In progress. Done and Skip were
    /// set by hand and stay.
    public static func afterLogging(_ current: TargetFlag?) -> TargetFlag? {
        switch current {
        case nil, .shortlist: .inProgress
        case .inProgress, .done, .skip: current
        }
    }
}

/// Project watch (feature audit FS4): for every target in progress or shortlisted, the hours against its goal,
/// what is left of its season and its most moonless week. Astronomy and the record only; no forecast, no estimates.
public enum ProjectWatch {
    /// A target in progress with fewer nights of season left than this, and hours to go, is "ending soon".
    public static let alertNights = 21

    public struct FilterProgress: Sendable, Equatable, Identifiable {
        public var filter: ImagingFilter
        public var logged: Double
        public var goal: Double
        public var id: String { filter.rawValue }
    }

    /// What a target's season looks like from tonight.
    public struct SeasonNote: Sendable, Equatable {
        public enum Kind: Sendable, Equatable { case allYear, never, inSeason, later }
        public var kind: Kind
        /// In season: nights from tonight until it drops below two dark hours.
        public var nightsLeft: Int?
        public var ends: Date?
        /// Out of season: the night it comes back.
        public var starts: Date?
        /// The 7-night run with the most moonless hours that starts soonest, in this season or the next.
        public var weekStart: Date?
        public var weekMoonlessHours: Double?

        public init(_ season: Season) {
            switch season.status {
            case .allYear: kind = .allYear
            case .never: kind = .never
            case .inSeason(let e):
                kind = .inSeason
                ends = e
                nightsLeft = season.nights.firstIndex { $0.night >= e }
            case .later(let s, let e):
                kind = .later
                starts = s
                ends = e
            }
            if let week = season.bestWeeks.min(by: { $0.lowerBound < $1.lowerBound }), season.nights.indices.contains(week.lowerBound) {
                weekStart = season.nights[week.lowerBound].night
                weekMoonlessHours = season.moonlessHours(week)
            }
        }
    }

    /// The rig and framing a target's goal is counted for.
    public struct Project: Sendable, Equatable {
        public var rigID: String
        /// "rows x columns" for a mosaic.
        public var grid: String?
        public var goals: [String: Double]
        public var logs: [HourLog]
    }

    public struct Item: Sendable, Equatable, Identifiable {
        public var targetID: String
        public var name: String
        public var flag: TargetFlag
        /// The rig the goal is counted for; nil when the target has no goal anywhere.
        public var rigID: String?
        public var grid: String?
        /// Per filter with a goal, in display order.
        public var filters: [FilterProgress]
        /// Every hour on the target (all rigs, with no date too).
        public var totalHours: Double
        public var season: SeasonNote?
        public var id: String { targetID }

        public var goal: Double? { filters.isEmpty ? nil : filters.reduce(0) { $0 + $1.goal } }
        /// Hours toward the goals, each filter counted up to its goal.
        public var logged: Double { filters.reduce(0) { $0 + min($1.logged, $1.goal) } }
        public var hoursToGo: Double? { goal.map { max($0 - logged, 0) } }
        public var goalsMet: Bool { !filters.isEmpty && filters.allSatisfy { $0.logged >= $0.goal - 1e-9 } }
        /// In progress, in season with under three weeks left, and hours still to go.
        public var endingSoon: Bool {
            guard flag == .inProgress, let left = season?.nightsLeft, left < ProjectWatch.alertNights,
                  let toGo = hoursToGo else { return false }
            return toGo > 1e-9
        }
    }

    /// The project a target's progress is shown for: its entry in the active plan, else in a paused plan, else the
    /// goals last set with the active rig (single frame first), else with any rig. nil when it has no goals.
    public static func project(for targetID: String, log: UserLog, activeRigID: String) -> Project? {
        let plans = log.plans.filter { $0.status != .finished }
            .sorted { ($0.status == .active ? 0 : 1) < ($1.status == .active ? 0 : 1) }
        for plan in plans {
            if let e = plan.entries.first(where: { $0.targetID == targetID }), let goals = e.hourGoals, !goals.isEmpty {
                return Project(rigID: plan.rigID, grid: e.mosaic?.gridKey, goals: goals, logs: e.logs)
            }
        }
        guard let record = log.records[targetID] else { return nil }
        let keys = record.goals.filter { !$0.value.isEmpty }.keys.sorted { a, b in
            let pa = TargetRecord.projectParts(a), pb = TargetRecord.projectParts(b)
            let ra = pa.rigID == activeRigID ? 0 : 1, rb = pb.rigID == activeRigID ? 0 : 1
            if ra != rb { return ra < rb }
            if (pa.grid == nil) != (pb.grid == nil) { return pa.grid == nil }
            return a < b
        }
        guard let key = keys.first, let goals = record.goals[key] else { return nil }
        let p = TargetRecord.projectParts(key)
        return Project(rigID: p.rigID, grid: p.grid, goals: goals, logs: record.logs(projectKey: key))
    }

    /// Every target in progress or shortlisted: in progress first, the season ending soonest first, then by name.
    /// `names` gives a display name for an id (the catalog's); `seasons` may lack a target (not worked out yet).
    public static func items(flags: [String: TargetFlag], log: UserLog, activeRigID: String,
                             names: (String) -> String?, seasons: [String: Season]) -> [Item] {
        let order = SNRModel.displayOrder + ImagingFilter.allCases.filter { !SNRModel.displayOrder.contains($0) }
        var out: [Item] = []
        for (id, flag) in flags where flag == .inProgress || flag == .shortlist {
            let record = log.records[id]
            let p = project(for: id, log: log, activeRigID: activeRigID)
            let filters: [FilterProgress] = order.compactMap { f in
                guard let goal = p?.goals[f.rawValue], goal > 0 else { return nil }
                let logged = (p?.logs ?? []).filter { $0.filter == f }.reduce(0) { $0 + $1.hours }
                return FilterProgress(filter: f, logged: logged, goal: goal)
            }
            let name = names(id) ?? record.map(\.targetName).flatMap { $0.isEmpty ? nil : $0 } ?? id
            out.append(Item(targetID: id, name: name, flag: flag, rigID: p?.rigID, grid: p?.grid, filters: filters,
                            totalHours: record?.totalHours ?? 0, season: seasons[id].map(SeasonNote.init)))
        }
        return out.sorted { a, b in
            if a.flag != b.flag { return a.flag == .inProgress }
            let la = a.season?.nightsLeft ?? Int.max, lb = b.season?.nightsLeft ?? Int.max
            if la != lb { return la < lb }
            return a.name < b.name
        }
    }

    public struct Alert: Sendable, Equatable {
        public var targetID: String
        /// The season end the alert is about; kept so the same season never alerts twice.
        public var ends: Date
        public var title: String
        public var body: String
    }

    /// Alerts due now: items ending soon whose season end is not the one already alerted (ends within 60 days of the
    /// stored one count as the same season, so a horizon or site tweak doesn't alert again).
    public static func alerts(_ items: [Item], sent: [String: Date], timeZone: TimeZone) -> [Alert] {
        items.compactMap { item in
            guard item.endingSoon, let ends = item.season?.ends, let left = item.season?.nightsLeft,
                  let toGo = item.hoursToGo, let goal = item.goal else { return nil }
            if let before = sent[item.targetID], abs(before.timeIntervalSince(ends)) < 60 * 86_400 { return nil }
            let f = DateFormatter()
            f.locale = Locale(identifier: "en_US_POSIX")
            f.timeZone = timeZone
            f.dateFormat = "d MMM"
            let nights = left == 1 ? "1 night" : "\(left) nights"
            return Alert(targetID: item.targetID, ends: ends, title: "\(item.name): \(nights) left this season",
                         body: String(format: "%.2f of %.1f hours logged", item.logged, goal)
                            + (item.rigID.map { " with \($0)" } ?? "")
                            + String(format: ", %.2f to go. ", toGo) + "Its season ends about \(f.string(from: ends)).")
        }
    }
}
