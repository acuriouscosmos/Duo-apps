import Foundation

/// A plan laid out over its coming nights by the Moon alone (run planner): no forecast, every night taken as clear.
/// Works on the season sky's 10-minute grid with the same choices as tonight's plan (`Plan.arrange`), carrying the
/// hours given forward, so an entry that has been served gives way and one that reaches its goals stops.
/// (`RunGeneration` is something else: a counter of background jobs.)
public struct RunSchedule: Sendable {
    public struct Block: Sendable, Equatable, Identifiable {
        public let entryID: UUID
        public let targetID: String
        public let filter: ImagingFilter
        public let start: Date
        public let end: Date
        /// Hours after the night's local noon: the calendar's axis.
        public let span: Range<Double>
        /// Hours on target: the block less setup and meridian flip, and less steps the target may not use.
        public let hours: Double

        public var id: UUID { entryID }
    }

    public struct Night: Sendable, Equatable {
        /// Local noon of the date whose evening starts the night.
        public let night: Date
        public let darkHours: Double
        public let moonIllumination: Double
        public let blocks: [Block]
        /// Why each entry still shot has no allowed time that night; entries with some are left out.
        public let limits: [UUID: SkyLimit]
        /// Entries still wanting hours on this night.
        public let wanting: Int

        public var hours: Double { blocks.reduce(0) { $0 + $1.hours } }

        /// Why nothing is shot; nil when something is.
        public var emptyReason: String? {
            guard blocks.isEmpty else { return nil }
            if darkHours <= 0 { return "No dark hours" }
            if wanting == 0 { return "Every target has reached its hours" }
            guard limits.count == wanting else { return "Too little allowed time for any target" }
            let near = limits.values.count { if case .moonTooNear = $0 { true } else { false } }
            let notUp = limits.values.count { $0 == .notUp }
            if near == wanting { return wanting == 1 ? "Too near the Moon" : "Every target is too near the Moon" }
            if notUp == wanting { return "Nothing above your horizon while it is dark" }
            return "Too much Moon for every target that is up"
        }
    }

    /// One filter of one entry over the run.
    public struct Total: Sendable, Equatable {
        public let filter: ImagingFilter
        /// "In this run".
        public let hours: Double
        /// "Sky allows at most" (`SkyHours.total` over the same nights).
        public let ceiling: Double
    }

    public struct Project: Sendable, Equatable, Identifiable {
        public let id: UUID
        public let targetID: String
        public let name: String
        /// One per filter the entry shoots, in display order.
        public let totals: [Total]
        /// Nights with a block.
        public let nights: Int
        /// The night its hour goals are reached; nil without goals or when the run doesn't reach them.
        public let goalReached: Date?
        public let hasGoals: Bool

        public var hours: Double { totals.reduce(0) { $0 + $1.hours } }
    }

    public let nights: [Night]
    public let projects: [Project]

    public var darkHours: Double { nights.reduce(0) { $0 + $1.darkHours } }
    public var hours: Double { nights.reduce(0) { $0 + $1.hours } }
    /// Indices of the nights with nothing to shoot although a target still wants hours.
    public var emptyNights: [Int] { nights.indices.filter { nights[$0].blocks.isEmpty && nights[$0].wanting > 0 } }

    /// `tracks`: each target on the season sky, by id, all from the same sky and over the same nights; their first
    /// night is the run's first. `qualities`: as `EntryBias.qualities`.
    public init(plan: Plan, tracks: [String: SkyTrack], options: PlanNightOptions, qualities: [String: Double] = [:]) {
        let config = options.config
        let entries = plan.entries.filter { tracks[$0.targetID] != nil }
        guard let any = tracks.values.first else {
            nights = []
            projects = []
            return
        }
        let sky = any.sky, count = tracks.values.map(\.nights.count).min() ?? 0
        var working = plan
        working.entries = entries

        // Every filter an entry may still shoot, with its allowed steps on each night.
        struct Lane {
            let filter: ImagingFilter
            let allowed: [[Bool]]
            let ceiling: Double
        }
        let lanes: [[Lane]] = entries.map { e in
            let t = tracks[e.targetID]!
            return e.openFilters.map { f in
                let allowed = (0..<count).map { t.allowed(options.moonRules[f], night: $0) }
                return Lane(filter: f, allowed: allowed, ceiling: allowed.reduce(0) { $0 + SeasonSky.hours($1) })
            }
        }
        var bias = EntryBias(qualities: qualities)
        for (e, l) in zip(entries, lanes) where e.goals.isEmpty {
            // Any of its filters: two filters allowed at the same step are one hour of the sky, not two.
            let any = (0..<count).reduce(0) { sum, k in sum + SeasonSky.hours(SkyHours.anyOf(l.map { $0.allowed[k] })) }
            bias.ceilings[e.targetID] = plan.hoursGiven(e) + any
        }

        var given = Array(repeating: [ImagingFilter: Double](), count: entries.count)
        var reached = [Date?](repeating: nil, count: entries.count)
        var out: [Night] = []
        for k in 0..<count {
            let n = sky.nights[k]
            bias.filters = [:]
            var made: [PlanTrack] = [], limits: [UUID: SkyLimit] = [:], wanting = 0
            for (i, e) in working.entries.enumerated() {
                let open = e.openFilters
                let options5 = lanes[i].filter { open.contains($0.filter) }
                    .map { (filter: $0.filter, share: working.share(e, filter: $0.filter), usable: Self.halfSteps($0.allowed[k])) }
                let filter = FilterChoice.pick(options5) ?? e.leadingFilter
                bias.filters[e.targetID] = filter
                let usable = options5.first { $0.filter == filter }?.usable ?? []
                let track = tracks[e.targetID]!
                made.append(PlanTrack(targetID: e.targetID, value: usable, usable: usable,
                                      transitStep: track.transitStep(night: k).map { $0 * 2 },
                                      usableAnyMoon: Self.halfSteps(track.nights[k].up)))
                if working.isShooting(e) {
                    wanting += 1
                    if !usable.contains(where: { $0 > 0 }) { limits[e.id] = track.limit(options.moonRules[filter], night: k) }
                }
            }
            var blocks: [Block] = []
            if n.darkHours > 0, wanting > 0 {
                for b in working.arrange(tracks: made, config: config, bias: bias).option?.blocks ?? [] {
                    let e = working.entries[b.track], t = made[b.track]
                    let filter = bias.filters[e.targetID]!
                    var steps = t.usable[b.start..<b.end].count { $0 > 0 } - config.switchSteps
                    if config.meridianFlip, let tau = t.transitStep, b.start < tau, tau < b.end { steps -= config.flipSteps }
                    guard steps > 0 else { continue }
                    var hours = Double(steps) * NightContext.stepMinutes / 60, end = b.end
                    // The night a goal is reached, the block stops there.
                    if working.stopsAtGoals, e.hourGoals?[filter.rawValue] != nil, hours > e.remaining(filter) {
                        let extra = hours - e.remaining(filter)
                        hours = e.remaining(filter)
                        end -= min(Int(extra * 60 / NightContext.stepMinutes), b.end - b.start - 1)
                    }
                    let from = n.hoursAfterNoon(halfStep: b.start), to = n.hoursAfterNoon(halfStep: end)
                    blocks.append(Block(entryID: e.id, targetID: e.targetID, filter: filter,
                                        start: n.noon.addingTimeInterval(from * 3600), end: n.noon.addingTimeInterval(to * 3600),
                                        span: from..<to, hours: hours))
                }
            }
            for b in blocks {
                let i = working.entries.firstIndex { $0.id == b.entryID }!
                given[i][b.filter, default: 0] += b.hours
                working.entries[i].logs.append(HourLog(night: n.noon, hours: b.hours, filter: b.filter))
                if reached[i] == nil, working.entries[i].goalsMet { reached[i] = n.noon }
            }
            out.append(Night(night: n.noon, darkHours: n.darkHours, moonIllumination: n.moonIllumination, blocks: blocks,
                             limits: limits, wanting: wanting))
        }
        nights = out
        projects = entries.indices.map { i in
            let e = entries[i]
            return Project(id: e.id, targetID: e.targetID, name: e.displayName,
                           totals: lanes[i].map { Total(filter: $0.filter, hours: given[i][$0.filter] ?? 0, ceiling: $0.ceiling) },
                           nights: out.count { n in n.blocks.contains { $0.entryID == e.id } },
                           goalReached: reached[i], hasGoals: !e.goals.isEmpty)
        }
    }

    /// The season grid's 10-minute steps as the planner's 5-minute ones.
    private static func halfSteps(_ steps: [Bool]) -> [Double] { steps.flatMap { $0 ? [1.0, 1.0] : [0.0, 0.0] } }
}

extension SeasonSky.Night {
    /// `hoursAfterNoon(step:)` for half steps.
    func hoursAfterNoon(halfStep i: Int) -> Double { hoursAfterNoon(step: 0) + Double(i) * SeasonSky.stepMinutes / 120 }
}

extension SkyTrack {
    /// The dark step at which the target crosses the meridian; nil when it doesn't inside the dark window.
    func transitStep(night k: Int) -> Int? {
        let angles = sky.nights[k].lst.map { ($0 - place.ra + 540).truncatingRemainder(dividingBy: 360) - 180 }
        return angles.indices.dropFirst().first { angles[$0 - 1] < 0 && angles[$0] >= 0 && angles[$0] - angles[$0 - 1] < 90 }
    }
}

extension Plan {
    /// Nights the look-ahead covers from `night` on: what is left of a plan kept for a number of nights; `standard`
    /// for one kept until its hours are reached.
    public func nightsAhead(from night: Date, timeZone: TimeZone, standard: Int = 30) -> Int {
        untilGoals ? standard : min(max(nights - nightNumber(of: night, timeZone: timeZone) + 1, 0), Plan.maxNights)
    }
}
