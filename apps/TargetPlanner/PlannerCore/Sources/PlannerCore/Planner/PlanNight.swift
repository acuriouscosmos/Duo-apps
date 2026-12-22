import Foundation

/// One night of a plan under the Moon rules (run planner, Phase B; every plan obeys them, Jake 2026-12-21): which
/// filter each entry shoots, what its steps are worth beside the others, and the resulting blocks. The same rules
/// arrange tonight (`PlanNight`, 5-minute grid with the forecast) and the coming nights (`RunSchedule`).

/// What sets a plan's entries apart on one night beyond their tracks, by target id.
public struct EntryBias: Sendable, Equatable {
    /// The filter each entry shoots that night.
    public var filters: [String: ImagingFilter] = [:]
    /// Rank without the time factor (`PlanWeight.standingQuality`), read by plans that choose their order.
    public var qualities: [String: Double] = [:]
    /// Hours the plan's span holds for an entry without hour goals: those already given and those the sky still
    /// allows. Read by plans that choose their order; a target missing here counts as wanting everything.
    public var ceilings: [String: Double] = [:]
    /// Extra weight of a moonlight target whose season may end before its hours are reached (`SeasonPressure`). Read by
    /// plans that choose their order; 1 for a target missing here.
    public var urgency: [String: Double] = [:]
    /// The entries' order stands, although the plan chooses its own: tonight's pick timed again (`TonightPick`).
    var keepsOrder = false

    public init(filters: [String: ImagingFilter] = [:], qualities: [String: Double] = [:], ceilings: [String: Double] = [:]) {
        self.filters = filters
        self.qualities = qualities
        self.ceilings = ceilings
    }
}

extension PlanWeight {
    /// `quality` on a standard night (clear, moonless, four hours well up), so a run's targets are ranked the same
    /// whatever tonight's Moon and clouds are, and targets that only rise later in the span have a rank too.
    public static func standingQuality(_ target: Target, rig: Rig, flag: TargetFlag? = nil, site: Site,
                                       estimatePenalty: Double = Scorer.estimatePenalty,
                                       options: EstimateOptions = EstimateOptions()) -> Double {
        let sky = site.zenithSky - 1.25 * log10(1.2)     // 1.2 airmasses, about 56 degrees up
        let track = TrackSummary(targetIndex: 0, usableMinutes: 240, upMinutes: 240, skyMu: sky, skyMuNoMoon: sky,
                                 transmission: 1, seeing: nil, moonSeparation: nil, maxAltitude: 56, transit: nil)
        return quality(Scorer.score(target, track: track, rig: rig, flag: flag, moonIllumination: 0,
                                    estimatePenalty: estimatePenalty, options: options))
    }
}

/// Which of an entry's filters shoots a night.
enum FilterChoice {
    /// Among filters that still want hours: the share of the goal left times the time the night allows, with a D1 or
    /// D2 step at half while a broadband filter of the same entry could use it. So with equal time the filter
    /// furthest from its goal goes first, Moon-down time goes to the filters that need it, and a filter the Moon
    /// leaves half an hour doesn't take the night from one that has all of it. nil when no filter has any time.
    static func pick(_ options: [(filter: ImagingFilter, share: Double, usable: [Double])]) -> ImagingFilter? {
        let steps = options.map(\.usable.count).max() ?? 0
        let dark = (0..<steps).map { i in options.contains { !$0.filter.isNarrowband && i < $0.usable.count && $0.usable[i] > 0 } }
        var best: (filter: ImagingFilter, worth: Double)?
        for o in options {
            var worth = 0.0
            for (i, u) in o.usable.enumerated() { worth += o.filter.isNarrowband && dark[i] ? u * PlanWeight.yielding : u }
            worth *= o.share
            if worth > 0, worth > (best?.worth ?? 0) { best = (o.filter, worth) }
        }
        return best?.filter
    }
}

extension Planner {
    /// Tracks of targets that share a night, with every D1 or D2 step at half where one of them with a filter that
    /// needs the Moon down could use it. Unchanged when all are narrowband.
    public static func givingWay(_ tracks: [PlanTrack], filters: [ImagingFilter?], config: PlannerConfig) -> [PlanTrack] {
        let needDark = zip(tracks, filters).compactMap { t, f -> [Double]? in
            guard let f, !f.isNarrowband, t.usableMinutes >= config.keepMinimumMinutes else { return nil }
            return t.usable
        }
        guard !needDark.isEmpty, let steps = tracks.first?.value.count else { return tracks }
        let dark = (0..<steps).map { i in needDark.contains { $0[i] > 0 } }
        return zip(tracks, filters).map { t, f in f?.isNarrowband == true ? t.halved(on: dark) : t }
    }
}

extension Plan {
    /// The night's blocks. The plan's targets are arranged as if there were no standby; a standby then fills hours none
    /// of them can use, so it never takes time from them, not even for its setup.
    func arrange(tracks: [PlanTrack], config: PlannerConfig, bias: EntryBias)
        -> (option: PlanOption?, dropped: [(track: Int, reason: DropReason)]) {
        let index = Dictionary(tracks.enumerated().map { ($1.targetID, $0) }, uniquingKeysWith: { a, _ in a })
        let shooting = entries.filter { isShooting($0) && index[$0.targetID] != nil }
        let main = shooting.filter { !isStandby($0) }
        var result = arrange(main, tracks: tracks, index: index, config: config, bias: bias)
        let standbys = shooting.filter { isStandby($0) }
        guard !standbys.isEmpty, let steps = tracks.first?.usable.count else { return result }
        let used = Planner.usedSteps(main.map { tracks[index[$0.targetID]!] }, config: config)
        var free = used.isEmpty ? Array(repeating: true, count: steps) : used.map { !$0 }
        var blocks = result.option?.blocks ?? []
        for b in blocks { for i in b.start..<b.end { free[i] = false } }
        for e in standbys {
            let ti = index[e.targetID]!
            if let b = Planner.fill(tracks[ti], free: free, config: config) {
                blocks.append(PlanBlock(track: ti, start: b.start, end: b.end, value: b.value))
                for i in b.start..<b.end { free[i] = false }
            } else if tracks[ti].usableMinutes >= config.keepMinimumMinutes {
                result.dropped.append((ti, .standby))
            } else {
                result.dropped.append((ti, tracks[ti].isRuledOutByMoon(minimumMinutes: config.keepMinimumMinutes) ? .moon : .notUp))
            }
        }
        if !blocks.isEmpty {
            blocks.sort { $0.start < $1.start }
            result.option = PlanOption(order: blocks.map(\.track), blocks: blocks, value: blocks.reduce(0) { $0 + $1.value })
        }
        return result
    }

    /// These entries' blocks: the listed order re-timed, or the best order when the plan chooses it each night.
    private func arrange(_ shooting: [PlanEntry], tracks: [PlanTrack], index: [String: Int], config: PlannerConfig, bias: EntryBias)
        -> (option: PlanOption?, dropped: [(track: Int, reason: DropReason)]) {
        let order = shooting.map { index[$0.targetID]! }
        let best = shooting.compactMap { bias.qualities[$0.targetID] }.max() ?? 0
        var weighted = tracks
        for e in shooting {
            let ti = index[e.targetID]!
            // Audit F13: an entry with more of its hours still to go gets more of the night.
            var weight = PlanWeight.hoursLeft(share: share(e, bias: bias))
            if choosesOrder {
                weight *= PlanWeight.rank(quality: bias.qualities[e.targetID] ?? best, best: best) * (bias.urgency[e.targetID] ?? 1)
            }
            weighted[ti] = tracks[ti].weighted(weight)
        }
        // Moon-down time goes first to the filters that need it.
        let sharing = Planner.givingWay(order.map { weighted[$0] }, filters: shooting.map { bias.filters[$0.targetID] },
                                        config: config)
        for (ti, t) in zip(order, sharing) { weighted[ti] = t }
        guard choosesOrder, !bias.keepsOrder, let chosen = Planner.build(tracks: sharing, config: config).first else {
            // The listed order; also a night too short for the hour-long blocks of a chosen one.
            return Planner.retime(order: order, tracks: weighted, config: config)
        }
        var option = chosen
        option.order = chosen.order.map { order[$0] }
        for i in option.blocks.indices { option.blocks[i].track = order[option.blocks[i].track] }
        let dropped = order.filter { !option.order.contains($0) }.map { ti -> (track: Int, reason: DropReason) in
            if tracks[ti].usableMinutes >= config.keepMinimumMinutes { return (ti, .othersFirst) }
            return (ti, tracks[ti].isRuledOutByMoon(minimumMinutes: config.keepMinimumMinutes) ? .moon : .notUp)
        }
        return (option, dropped)
    }

    /// The entries as a night shoots them: the listed order, or by start time in a plan that chooses its order or has a
    /// standby, which goes wherever there is room (entries without a block last).
    public func shootingOrder(_ timings: [EntryTiming]) -> [PlanEntry] {
        guard choosesOrder || entries.contains(where: { isStandby($0) }) else { return entries }
        let starts = Dictionary(timings.map { ($0.entryID, $0.start ?? .distantFuture) }, uniquingKeysWith: { a, _ in a })
        return entries.enumerated().sorted {
            let a = starts[$0.element.id] ?? .distantFuture, b = starts[$1.element.id] ?? .distantFuture
            return a == b ? $0.offset < $1.offset : a < b
        }.map(\.element)
    }

    /// The tracks of entries still shot.
    func shot(_ tracks: [PlanTrack]) -> [PlanTrack] {
        let on = Set(entries.filter(isShooting).map(\.targetID))
        return tracks.filter { on.contains($0.targetID) }
    }

    /// Share of an entry's hours still to go. In a plan that chooses its order an entry without goals wants everything
    /// the span allows and gives way as it is served, so two targets up at the same hours share them.
    func share(_ e: PlanEntry, bias: EntryBias) -> Double {
        guard choosesOrder, e.goals.isEmpty, let ceiling = bias.ceilings[e.targetID], ceiling > 0 else { return e.shareLeft }
        return min(max(1 - hoursGiven(e) / ceiling, 0), 1)
    }

    /// Hours logged for an entry since the plan began, with one filter or (nil) all of them.
    public func hoursGiven(_ e: PlanEntry, filter f: ImagingFilter? = nil) -> Double {
        e.logs.filter { $0.night > firstNight.addingTimeInterval(-3600) && (f == nil || ($0.filter ?? e.filter) == f) }
            .reduce(0) { $0 + $1.hours }
    }

    /// How much one filter of an entry still wants the night, against its others: the share of its hour goal left. An entry
    /// with several filters and no goals evens out their hours since the plan began: the one with the fewest goes first.
    func share(_ e: PlanEntry, filter f: ImagingFilter) -> Double {
        guard e.goals.isEmpty else { return e.shareLeft(f) }
        let fewest = e.plannedFilters.map { hoursGiven(e, filter: $0) }.min() ?? 0
        return (1 + fewest) / (1 + hoursGiven(e, filter: f))
    }
}

/// How a plan is timed on a night: the settings that count.
public struct PlanNightOptions: Sendable {
    public var moonRules: MoonRules
    public var config: PlannerConfig
    public var narrowbandMoonlight: Double
    /// Plans use only steps with cloud at or under this % (nil: no cloud test).
    public var clearCloud: Double?

    public init(moonRules: MoonRules = MoonRules(), config: PlannerConfig = PlannerConfig(),
                narrowbandMoonlight: Double = Scorer.narrowbandMoonlight, clearCloud: Double? = nil) {
        self.moonRules = moonRules
        self.config = config
        self.narrowbandMoonlight = narrowbandMoonlight
        self.clearCloud = clearCloud
    }

    public init(settings: PlannerSettings) {
        self.init(moonRules: settings.moonRules, config: settings.plannerConfig,
                  narrowbandMoonlight: settings.narrowbandMoonlight, clearCloud: settings.thresholds.goodCloud)
    }
}

/// A plan on one night: each entry's filter, its track with the filter's Moon rule applied, and the times.
public struct PlanNight: Sendable {
    public let tracks: [PlanTrack]
    /// By target id.
    public let filters: [String: ImagingFilter]
    public let timings: [EntryTiming]

    init(tracks: [PlanTrack], filters: [String: ImagingFilter], timings: [EntryTiming]) {
        self.tracks = tracks
        self.filters = filters
        self.timings = timings
    }

    /// `targets`: by id; an entry whose target is missing has no track. `bias`: qualities and ceilings, for a plan
    /// that chooses its order (its filters are worked out here). `from`: "From now", as in `Plan.timings`. `fixed`: the
    /// filter of each entry by target id, for a pick timed again.
    public init(plan: Plan, targets: [String: Target], context c: NightContext, options: PlanNightOptions,
                bias: EntryBias = EntryBias(), from: Int = 0, fixed: [String: ImagingFilter] = [:]) {
        var tracks: [PlanTrack] = [], filters: [String: ImagingFilter] = [:]
        // A standby last: its filter is the one that does most with the hours the others leave.
        var used: [Bool] = []
        for e in plan.mainEntries + plan.entries.filter({ plan.isStandby($0) }) {
            guard let t = targets[e.targetID], filters[e.targetID] == nil else { continue }
            let open = fixed[e.targetID].map { [$0] } ?? e.openFilters
            let made = NightTracks.planTracks(for: open.map { _ in t }, filters: open, in: c,
                                              narrowbandMoonlight: options.narrowbandMoonlight,
                                              clearCloud: options.clearCloud, moonRules: options.moonRules)
            let filter = open.count == 1 ? open[0]
                : FilterChoice.pick(zip(open, made).map { f, t in
                    (f, plan.share(e, filter: f), plan.isStandby(e) ? t.without(used).usable : t.usable)
                }) ?? e.leadingFilter
            filters[e.targetID] = filter
            tracks.append(made[open.firstIndex(of: filter)!])
            if !plan.isStandby(e) { used = Planner.usedSteps(plan.shot(tracks), config: options.config) }
        }
        self.tracks = tracks
        self.filters = filters
        var bias = bias
        bias.filters = filters
        timings = plan.timings(tracks: tracks, steps: c.steps, config: options.config, from: from, bias: bias)
    }
}
