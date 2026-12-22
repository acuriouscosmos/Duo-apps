import Foundation

/// A plan laid out over its coming nights, the hours given carried forward, so an entry that has been served gives way
/// and one that reaches its goals stops. With `RunWeather` the first nights follow the weather: a night the forecast
/// covers is `PlanNight` itself (the Plan tab's times), a night with only a label has its targets and no times, and an
/// Unlikely one gives no hours. Every other night is taken as clear, by the Moon alone, on the season sky's 10-minute
/// grid with the same choices (`Plan.arrange`).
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

    /// What a night's blocks stand on.
    public enum Weather: Sendable, Equatable {
        /// The forecast, hour by hour: the clear dark hours in it.
        case forecast(clearHours: Double)
        /// A label only: the blocks say which targets, their times mean nothing yet.
        case outlook(NightOutlook)
        /// None: the night is taken as clear.
        case none
    }

    public struct Night: Sendable, Equatable {
        /// Local noon of the date whose evening starts the night.
        public let night: Date
        public let weather: Weather
        public let darkHours: Double
        public let moonIllumination: Double
        public let blocks: [Block]
        /// Why each entry still shot has no allowed time that night; entries with some are left out.
        public let limits: [UUID: SkyLimit]
        /// Entries still wanting hours on this night, a standby aside.
        public let wanting: Int
        /// What an Unlikely night would be shot with if it cleared; its `blocks` are empty. Empty on every other night.
        public let ifClear: [Block]

        public var hours: Double { blocks.reduce(0) { $0 + $1.hours } }

        /// The night's label is Unlikely.
        public var isUnlikely: Bool { if case .outlook(let o) = weather { o.label == .unlikely } else { false } }

        /// Nothing to shoot although a target still wants hours, and the weather is not the reason.
        public var isEmptyBySky: Bool {
            guard blocks.isEmpty, ifClear.isEmpty, wanting > 0 else { return false }
            return weather == .none || limits.count == wanting
        }

        /// Why nothing is shot; nil when something is.
        public var emptyReason: String? {
            guard blocks.isEmpty else { return nil }
            if darkHours <= 0 { return "No dark hours" }
            if wanting == 0 { return "Every target has reached its hours" }
            guard limits.count == wanting else {
                if case .forecast = weather { return "Too little clear sky for any target" }
                return isUnlikely ? "Unlikely to be clear" : "Too little allowed time for any target"
            }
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
        public let isStandby: Bool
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
    /// Indices of the nights with nothing to shoot although a target still wants hours (lost to the sky, not to clouds).
    public var emptyNights: [Int] { nights.indices.filter { nights[$0].isEmptyBySky } }
    /// The first nights, the ones the weather speaks for.
    public var weatherNights: Int { nights.prefix { $0.weather != .none }.count }

    /// `tracks`: each target on the season sky, by id, all from the same sky and over the same nights; their first
    /// night is the run's first. `qualities`: as `EntryBias.qualities`. `weather`: from the same first night, with the
    /// `targets` by id its forecast nights are timed for; nil takes every night as clear.
    /// `pressure`: from the same sky. `tonight`: the published pick the first night shows, when that night has a forecast
    /// (`TonightPick.applies`).
    public init(plan: Plan, tracks: [String: SkyTrack], options: PlanNightOptions, qualities: [String: Double] = [:],
                weather: RunWeather? = nil, targets: [String: Target] = [:], pressure: SeasonPressure = .none,
                tonight: TonightPick? = nil) {
        guard let stage = Stage(plan: plan, tracks: tracks, options: options, qualities: qualities, targets: targets, pressure: pressure) else {
            nights = []
            projects = []
            return
        }
        var state = stage.start
        var out: [Night] = []
        for k in 0..<stage.count {
            let ahead = weather.flatMap { k < $0.nights.count ? $0.nights[k] : nil }
            out.append(stage.shoot(night: k, ahead: ahead, pick: k == 0 ? tonight : nil, state: &state))
        }
        nights = out
        projects = stage.entries.indices.map { i in
            let e = stage.entries[i]
            return Project(id: e.id, targetID: e.targetID, name: e.displayName, isStandby: plan.isStandby(e),
                           totals: stage.lanes[i].map { Total(filter: $0.filter, hours: state.given[i][$0.filter] ?? 0, ceiling: $0.ceiling) },
                           nights: out.count { n in n.blocks.contains { $0.entryID == e.id } },
                           goalReached: state.reached[i].map { stage.sky.nights[$0].noon }, hasGoals: !e.goals.isEmpty)
        }
    }

    /// Everything about a run that no night changes, worked out once: `RunSchedule` walks its nights one time, `RunFinish`
    /// walks them again for each past year.
    struct Stage: Sendable {
        /// A filter an entry may still shoot, with its allowed steps on each night.
        struct Lane: Sendable {
            let filter: ImagingFilter
            let allowed: [[Bool]]
            let ceiling: Double
        }

        /// What the nights so far have done.
        struct State: Sendable {
            /// The plan with the hours given to it so far as logs.
            var plan: Plan
            var bias: EntryBias
            var given: [[ImagingFilter: Double]]
            /// The night each entry's hour goals were met.
            var reached: [Int?]
        }

        let entries: [PlanEntry]
        let tracks: [String: SkyTrack]
        let targets: [String: Target]
        let options: PlanNightOptions
        let sky: SeasonSky
        let count: Int
        let lanes: [[Lane]]
        let start: State
        let pressure: SeasonPressure

        /// `spanNights`: the plan's own nights, which an entry without hour goals takes its share of; nil for all of them.
        init?(plan: Plan, tracks: [String: SkyTrack], options: PlanNightOptions, qualities: [String: Double], targets: [String: Target],
              spanNights: Int? = nil, pressure: SeasonPressure = .none) {
            guard let any = tracks.values.first else { return nil }
            let entries = plan.entries.filter { tracks[$0.targetID] != nil }
            let count = tracks.values.map(\.nights.count).min() ?? 0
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
                let any = (0..<min(spanNights ?? count, count)).reduce(0) { sum, k in sum + SeasonSky.hours(SkyHours.anyOf(l.map { $0.allowed[k] })) }
                bias.ceilings[e.targetID] = plan.hoursGiven(e) + any
            }
            var working = plan
            working.entries = entries
            self.entries = entries
            self.tracks = tracks
            self.targets = targets
            self.options = options
            self.count = count
            self.lanes = lanes
            self.pressure = pressure
            sky = any.sky
            start = State(plan: working, bias: bias, given: Array(repeating: [:], count: entries.count),
                          reached: Array(repeating: nil, count: entries.count))
        }

        /// Lays out night `k` and counts its hours. `ahead`: what the weather says of it. `clear`: the season grid's steps
        /// with a clear sky, on a night without a forecast of its own; nil takes the whole night as clear.
        func shoot(night k: Int, ahead: RunWeather.Night?, clear: [Bool]? = nil, pick: TonightPick? = nil, state: inout State) -> Night {
            let config = options.config, n = sky.nights[k], working = state.plan
            var bias = state.bias
            bias.urgency = pressure.urgency(working, night: k)
            var made: [PlanTrack] = [], limits: [UUID: SkyLimit] = [:], wanting = 0
            var ranges: [(track: Int, steps: Range<Int>)] = []
            /// When step 0 starts, in hours after the night's noon.
            var dusk = n.hoursAfterNoon(halfStep: 0)
            let kind: Weather
            if case .forecast(let c) = ahead {
                var night = PlanNight(plan: working, targets: targets, context: c, options: options, bias: bias, fixed: pick?.fixedFilters(working) ?? [:])
                if let pick {
                    night = PlanNight(tracks: night.tracks, filters: night.filters, timings: working.entries.map { e in
                        pick.timings.first { $0.entryID == e.id } ?? EntryTiming(entryID: e.id, dropped: .notUp)
                    })
                }
                bias.filters = night.filters
                made = night.tracks
                if let first = c.steps.first {
                    dusk = first.timeIntervalSince(n.noon) / 3600
                    func step(_ d: Date) -> Int { Int((d.timeIntervalSince(first) / 60 / NightContext.stepMinutes).rounded()) }
                    for (e, t) in zip(working.entries, night.timings) {
                        guard let start = t.start, let end = t.end, let ti = made.firstIndex(where: { $0.targetID == e.targetID })
                        else { continue }
                        ranges.append((ti, step(start)..<step(end)))
                    }
                    ranges.sort { $0.steps.lowerBound < $1.steps.lowerBound }
                }
                kind = .forecast(clearHours: c.clearHours(clearCloud: options.clearCloud))
            } else {
                bias.filters = [:]
                if case .outlook(let o) = ahead { kind = .outlook(o) } else { kind = .none }
                var used: [Bool] = []
                let open = clear.map(RunSchedule.halfSteps)
                func masked(_ steps: [Double]) -> [Double] { open.map { o in zip(steps, o).map { $0 * $1 } } ?? steps }
                for e in working.mainEntries + working.entries.filter({ working.isStandby($0) }) {
                    let i = entries.firstIndex { $0.id == e.id }!, wanted = e.openFilters, standby = working.isStandby(e)
                    let track = tracks[e.targetID]!, up = masked(RunSchedule.halfSteps(track.nights[k].up))
                    let transit = track.transitStep(night: k).map { $0 * 2 }
                    let lanes = lanes[i].filter { wanted.contains($0.filter) }.map { l in
                        let usable = masked(RunSchedule.halfSteps(l.allowed[k]))
                        return (filter: l.filter, track: PlanTrack(targetID: e.targetID, value: usable, usable: usable,
                                                                   transitStep: transit, usableAnyMoon: up))
                    }
                    let filter = FilterChoice.pick(lanes.map { l in
                        (l.filter, working.share(e, filter: l.filter), standby ? l.track.without(used).usable : l.track.usable)
                    }) ?? e.leadingFilter
                    bias.filters[e.targetID] = filter
                    made.append(lanes.first { $0.filter == filter }?.track
                                ?? PlanTrack(targetID: e.targetID, value: up.map { _ in 0 }, usable: up.map { _ in 0 }, usableAnyMoon: up))
                    if !standby { used = Planner.usedSteps(working.shot(made), config: config) }
                }
                if n.darkHours > 0 {
                    ranges = (working.arrange(tracks: made, config: config, bias: bias).option?.blocks ?? []).map { ($0.track, $0.start..<$0.end) }
                }
            }
            for (i, e) in working.entries.enumerated() where working.isShooting(e) && !working.isStandby(e) {
                wanting += 1
                let rule = options.moonRules[bias.filters[e.targetID] ?? e.leadingFilter]
                // By the Moon and the horizon alone: a cloudy night has no entry here.
                if let limit = tracks[entries[i].targetID]!.limit(rule, night: k) { limits[e.id] = limit }
            }
            var blocks: [Block] = []
            for (ti, r) in ranges {
                let t = made[ti]
                guard let e = working.entries.first(where: { $0.targetID == t.targetID }), let filter = bias.filters[e.targetID] else { continue }
                var steps = t.usable[r].count { $0 > 0 } - config.switchSteps
                if config.meridianFlip, let tau = t.transitStep, r.lowerBound < tau, tau < r.upperBound { steps -= config.flipSteps }
                guard steps > 0 else { continue }
                var hours = Double(steps) * NightContext.stepMinutes / 60, end = r.upperBound
                // The night a goal is reached, the block stops there.
                if working.stopsAtGoals, e.hourGoals?[filter.rawValue] != nil, hours > e.remaining(filter) {
                    let extra = hours - e.remaining(filter)
                    hours = e.remaining(filter)
                    end -= min(Int(extra * 60 / NightContext.stepMinutes), r.count - 1)
                }
                let from = dusk + Double(r.lowerBound) * NightContext.stepMinutes / 60, to = dusk + Double(end) * NightContext.stepMinutes / 60
                blocks.append(Block(entryID: e.id, targetID: e.targetID, filter: filter,
                                    start: n.noon.addingTimeInterval(from * 3600), end: n.noon.addingTimeInterval(to * 3600),
                                    span: from..<to, hours: hours))
            }
            // An Unlikely night is planned for in name only: later nights find its hours still wanted.
            var ifClear: [Block] = []
            if case .outlook(let o) = kind, o.label == .unlikely { swap(&blocks, &ifClear) }
            for b in blocks {
                let i = entries.firstIndex { $0.id == b.entryID }!
                state.given[i][b.filter, default: 0] += b.hours
                state.plan.entries[i].logs.append(HourLog(night: n.noon, hours: b.hours, filter: b.filter))
                if state.reached[i] == nil, state.plan.entries[i].goalsMet { state.reached[i] = k }
            }
            return Night(night: n.noon, weather: kind, darkHours: n.darkHours, moonIllumination: n.moonIllumination, blocks: blocks,
                         limits: limits, wanting: wanting, ifClear: ifClear)
        }
    }

    /// The season grid's 10-minute steps as the planner's 5-minute ones.
    fileprivate static func halfSteps(_ steps: [Bool]) -> [Double] { steps.flatMap { $0 ? [1.0, 1.0] : [0.0, 0.0] } }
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
