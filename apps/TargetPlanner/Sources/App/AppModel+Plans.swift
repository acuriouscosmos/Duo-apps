import Foundation
import PlannerCore

/// A plan the builder offers: its targets with filters, and tonight's blocks.
nonisolated struct PlanChoice: Sendable, Identifiable {
    let id = UUID()
    let entries: [(target: Target, filter: ImagingFilter)]
    let blocks: [(start: Date, end: Date)]
    let value: Double
}

/// Plans, logged hours and integration estimates (spec, Plan my night and Integration-time).
extension AppModel {
    func target(_ id: String) -> Target? { catalogIndex[id] }

    func rigNamed(_ id: String) -> Rig { settings.rigs.first { $0.id == id } ?? settings.activeRig }

    var plannerConfig: PlannerConfig { settings.plannerConfig }

    /// Hours wanted for an entry: the sum of its hour goals; nil without goals (the app makes no estimates).
    func goalHours(_ e: PlanEntry, rigID: String) -> Double? {
        e.goals.isEmpty ? nil : e.goalProgress.goal
    }

    /// Hours logged and wanted for an entry: toward its hour goals when it has them, else all hours on the target.
    func progress(_ e: PlanEntry, rigID: String) -> (logged: Double, goal: Double?) {
        if !e.goals.isEmpty { let p = e.goalProgress; return (p.logged, p.goal) }
        return (userLog.loggedHours(for: e.targetID), nil)
    }

    /// Starting hour goal for a new filter (all panels for a mosaic): the one last set for this target, rig and framing, which
    /// a fresh number would overwrite in its record, else 10; the user sets the real one.
    static let defaultGoalHours = 10.0
    func suggestedGoal(_ e: PlanEntry, filter: ImagingFilter, rigID: String) -> Double {
        userLog.rememberedGoals(for: e.targetID, rigID: rigID, mosaic: e.mosaic)?[filter.rawValue] ?? Self.defaultGoalHours
    }

    /// The entry with hour goals when it has none yet: the goals last set for this target with this rig and
    /// framing (feature audit FS1: goals carry from one plan to the next), else a starting goal for its own filter.
    func withGoals(_ e: PlanEntry, rigID: String) -> PlanEntry {
        guard e.goals.isEmpty else { return e }
        var e = e
        if let remembered = userLog.rememberedGoals(for: e.targetID, rigID: rigID, mosaic: e.mosaic) {
            e.hourGoals = remembered
        }
        // A run's entry gets one for each of its filters, any other for its own when it has none.
        for f in e.chosenFilters ?? (e.goals.isEmpty ? [e.filter] : []) where e.hourGoals?[f.rawValue] == nil {
            e.setGoal(suggestedGoal(e, filter: f, rigID: rigID), for: f)
        }
        return e
    }

    /// Filters a plan entry for this target can use: those in the wheel that pass its light, plus the IR pass
    /// when it's in the wheel (logged only). Never empty.
    func planFilters(for t: Target) -> [ImagingFilter] {
        let wheel = settings.filtersInWheel
        var out = SNRModel.candidateFilters(emission: t.haR != nil, available: wheel)
        if wheel.contains(.irPass) { out.append(.irPass) }
        return out.isEmpty ? [.uvIRCut] : out
    }

    /// The ranked filter for a target, else the first filter in the wheel that passes its light.
    func defaultFilter(for t: Target) -> ImagingFilter { row(for: t.id)?.filter ?? planFilters(for: t)[0] }

    /// The filter an entry shoots tonight, by the Moon rules and the hours still wanted, from the last publish
    /// (`PlanNight`); the one furthest from its goal for an entry of a plan that isn't timed for tonight.
    func filterTonight(_ e: PlanEntry) -> ImagingFilter {
        if let f = tonightPlan?.timing(e.id)?.filter, e.plannedFilters.contains(f) { return f }
        return e.leadingFilter
    }

    /// What a plan that chooses its order weighs its entries by; empty for the others. The hours the span still holds
    /// come from the season sky (built once a day, about 0.15 s).
    func planBias(_ plan: Plan?) async -> EntryBias {
        guard let plan, plan.choosesOrder else { return EntryBias() }
        let targets = plan.entries.compactMap { e in target(e.targetID).map { (e, $0) } }
        var bias = EntryBias(qualities: standingQualities(targets.map(\.1), rigID: plan.rigID))
        bias.urgency = await seasonPressure(plan).urgency(plan, night: 0)
        let count = plan.nightsAhead(from: nightDay(0), timeZone: timeZone)
        let open = targets.filter { $0.0.goals.isEmpty }
        guard count > 0, !open.isEmpty else { return bias }
        let sky = await seasonSky(), rules = settings.moonRules
        bias.ceilings = await Task.detached(priority: .userInitiated) {
            Dictionary(open.map { e, t in
                (t.id, plan.hoursGiven(e) + SkyHours(track: SkyTrack(target: t, sky: sky, nights: count), rules: e.plannedFilters.map { rules[$0] }).total)
            }, uniquingKeysWith: { a, _ in a })
        }.value
        return bias
    }

    /// Rank on a standard night (`PlanWeight.standingQuality`) by target id.
    func standingQualities(_ targets: [Target], rigID: String) -> [String: Double] {
        let rig = rigNamed(rigID)
        return Dictionary(targets.map { t in
            (t.id, PlanWeight.standingQuality(t, rig: rig, flag: settings.flags[t.id], site: settings.site,
                                              estimatePenalty: settings.estimatePenalty, options: estimateOptions))
        }, uniquingKeysWith: { a, _ in a })
    }

    /// The plan laid out over its coming nights, starting tonight: six by the weather as far as it reaches, the rest by
    /// the Moon alone and taken as clear.
    func lookAhead(_ plan: Plan, nights: Int) async -> LookAhead {
        let sky = await seasonSky()
        let targets = plan.entries.compactMap { target($0.targetID) }
        let options = PlanNightOptions(settings: settings), qualities = standingQualities(targets, rigID: plan.rigID)
        let site = settings.site, limit = settings.darknessLimit, first = nightDay(0), sources = weatherSources()
        let pressure = await seasonPressure(plan)
        let pick = tonightPick.flatMap { $0.applies(to: plan, night: first, options: options, site: site, limit: limit) ? $0 : nil }
        return await Task.detached(priority: .userInitiated) {
            let tracks = Dictionary(targets.map { ($0.id, SkyTrack(target: $0, sky: sky, nights: nights)) }, uniquingKeysWith: { a, _ in a })
            let weather = RunWeather(site: site, limit: limit, firstNight: first, forecast: sources.forecast, precipitation: sources.service)
            return LookAhead(sky: sky, run: RunSchedule(plan: plan, tracks: tracks, options: options, qualities: qualities, weather: weather,
                                                        targets: Dictionary(targets.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a }),
                                                        pressure: pressure, tonight: pick))
        }.value
    }

    /// The Astrospheric forecast and the National Weather Service's hours for this site, where there are any.
    func weatherSources() -> (forecast: Forecast?, service: PrecipForecast?) {
        #if targetEnvironment(simulator)
        // Launch argument -runWeather sample | none (CI screenshots; the simulator has no Astrospheric key).
        switch UserDefaults.standard.string(forKey: "runWeather") {
        case "sample": return Self.sampleWeather(from: nightDay(0))
        case "none": return (nil, nil)
        default: break
        }
        #endif
        let here = precip.map { abs($0.latitude - site.latitude) < 1e-4 && abs($0.longitude - site.longitude) < 1e-4 } ?? false
        return (forecastEntry?.forecast, here ? precip?.forecast : nil)
    }

    /// Changes when a new forecast of either kind arrives: the look ahead lays the nights out again.
    var weatherKey: String {
        "\(forecastEntry?.fetchedAt.timeIntervalSince1970 ?? 0) \(precip?.forecast?.fetchedAt.timeIntervalSince1970 ?? 0)"
    }

    #if targetEnvironment(simulator)
    /// Tonight clear until 1 AM, tomorrow cloudy, the third night clear; then a Likely, an Open and an Unlikely night.
    private static func sampleWeather(from noon: Date) -> (Forecast?, PrecipForecast?) {
        let cloud = (0..<82).map { h -> Double? in h < 13 ? 5 : h < 48 ? 90 : 8 }
        let cover: [Double] = [30, 85, 15, 22, 48, 86, 60, 60]
        return (Forecast(utcStart: noon, series: [ForecastField.cloudCover.rawValue: cloud]),
                PrecipForecast(fetchedAt: noon, hours: (0..<cover.count * 24).map {
                    .init(start: noon.addingTimeInterval(Double($0) * 3600), chance: 0, amountMM: nil, kind: nil, skyCover: cover[$0 / 24])
                }))
    }
    #endif

    nonisolated struct LookAhead: Sendable {
        let sky: SeasonSky
        let run: RunSchedule
    }

    // MARK: Building

    /// Best plan and two alternatives for tonight from tonight's top 25 targets plus any pinned (spec, Building
    /// a plan). With another night on screen, tonight is ranked here first (audit B13: the candidates came
    /// from the list on screen, then the plan was built for tonight).
    func buildPlanChoices(pinned: [String] = []) async -> [PlanChoice] {
        let onScreenIsTonight = nightOffset == 0
        let candidates: [(Target, ImagingFilter)] = onScreenIsTonight
            ? topTargets(25).compactMap { r in r.filter.map { (r.target, $0) } } : []
        // Audit F13: rank (the score without its time factor) and hours still wanted weigh each candidate.
        var onScreenQualities: [String: Double] = [:]
        if onScreenIsTonight {
            for r in topTargets(25) { onScreenQualities[r.target.id] = PlanWeight.quality(r) }
            for id in pinned { if let r = row(for: id) { onScreenQualities[id] = PlanWeight.quality(r) } }
        }
        let knownQualities = onScreenQualities
        let shares = hoursLeftShares()
        let pinnedTargets: [Target] = pinned.compactMap { target($0) }
        let from: Date? = fromNow ? Date.now : nil     // "From now" (audit F1): only the rest of tonight
        let site = settings.site, limit = settings.darknessLimit, day = nightDay(0), forecast = forecastEntry?.forecast
        let precipitation = precip?.forecast
        let config = plannerConfig, moonlight = settings.narrowbandMoonlight, clearCloud = settings.thresholds.goodCloud
        let moonRules = settings.moonRules
        let rig = rig, flags = settings.flags, window = settings.minimumWindowMinutes
        let penalty = settings.estimatePenalty, options = estimateOptions
        let cut = site.observer.latitude - 90 + site.horizon.minimum - 1
        let pool = onScreenIsTonight ? pinnedTargets : (catalog?.targets.filter { $0.decDeg > cut } ?? [])
        let onScreenFilters: [String: ImagingFilter] = Dictionary(
            pinned.compactMap { id in row(for: id)?.filter.map { (id, $0) } }, uniquingKeysWith: { a, _ in a })
        return await Task.detached(priority: .userInitiated) {
            let c = NightContext(site: site, day: day, limit: limit, forecast: forecast, precipitation: precipitation)
            var qualities = knownQualities
            var list = candidates
            if onScreenIsTonight {
                for t in pool where !list.contains(where: { $0.0.id == t.id }) {
                    if let f = onScreenFilters[t.id] { list.append((t, f)) }
                }
            } else {
                // Rank tonight for the builder; pinned targets take tonight's filter too.
                let tonight = NightTracks(context: c, targets: pool, from: from)
                let ranked = tonight.ranked(rig: rig, flags: flags, minimumWindowMinutes: window,
                                            estimatePenalty: penalty, options: options)
                list = ranked.prefix(25).compactMap { r in r.filter.map { (r.target, $0) } }
                for r in ranked.prefix(25) { qualities[r.target.id] = PlanWeight.quality(r) }
                for t in pinnedTargets where !list.contains(where: { $0.0.id == t.id }) {
                    if let r = tonight.scored(t, rig: rig, flag: flags[t.id], minimumWindowMinutes: window,
                                              estimatePenalty: penalty, options: options), let f = r.filter {
                        list.append((t, f))
                        qualities[t.id] = PlanWeight.quality(r)
                    }
                }
            }
            let q = qualities
            let best = list.compactMap { q[$0.0.id] }.max() ?? 0
            let first = from.map { c.stepIndex(atOrAfter: $0) } ?? 0
            let tracks = NightTracks.planTracks(for: list.map(\.0), filters: list.map(\.1), in: c,
                                                narrowbandMoonlight: moonlight, clearCloud: clearCloud, moonRules: moonRules)
                .map { track in
                    // A pinned target without a row counts as the best (Jake asked for it).
                    let rank = PlanWeight.rank(quality: q[track.targetID] ?? best, best: best)
                    let left = PlanWeight.hoursLeft(share: shares[track.targetID] ?? 1)
                    return track.sliced(from: first).weighted(rank * left)
                }
            let steps = Array(c.steps[min(first, c.steps.count)...])
            let step = NightContext.stepMinutes * 60
            let final = list
            return Planner.build(tracks: tracks, config: config).map { built in
                // Timed as the saved plan will be: Moon-down time goes first to the filters that need it.
                let sharing = Planner.givingWay(built.order.map { tracks[$0] }, filters: built.order.map { final[$0].1 }, config: config)
                guard sharing != built.order.map({ tracks[$0] }),
                      var o = Planner.time(order: Array(sharing.indices), tracks: sharing, minimumBlock: config.minimumBlockSteps, config: config)
                else { return built }
                o.blocks = Planner.trimmed(o, tracks: sharing).blocks
                for i in o.blocks.indices { o.blocks[i].track = built.order[o.blocks[i].track] }
                o.order = built.order
                o.value = built.value
                return o
            }.map { o in
                PlanChoice(entries: o.order.map { (target: final[$0].0, filter: final[$0].1) },
                           blocks: o.blocks.map { (start: steps[$0.start], end: steps[$0.end - 1].addingTimeInterval(step)) },
                           value: o.value)
            }
        }.value
    }

    /// Share of hour goals still to go per target, over the entries of plans not finished (audit F13). Targets in
    /// no plan, or only in entries without goals, are left out (the builder counts them as all to go). The plan
    /// "Build the next plan" is replacing counts as finished already, as it did when the button finished it first.
    func hoursLeftShares() -> [String: Double] {
        var goal: [String: Double] = [:], logged: [String: Double] = [:]
        for plan in userLog.plans where plan.status != .finished && plan.id != planBeingReplaced {
            for e in plan.entries where !e.goals.isEmpty {
                let g = e.goalProgress
                goal[e.targetID, default: 0] += g.goal
                logged[e.targetID, default: 0] += g.logged
            }
        }
        return goal.compactMapValues { $0 > 0 ? $0 : nil }.reduce(into: [:]) { out, kv in
            out[kv.key] = max(kv.value - (logged[kv.key] ?? 0), 0) / kv.value
        }
    }

    /// Panels a mosaic entry shoots on a night (audit F13): the one or two with the fewest hours with the filter
    /// it shoots that night, as many as the block holds at the minimum per panel. Panel indices, shooting order.
    func panelsTonight(_ e: PlanEntry, plan: Plan, timing: EntryTiming?) -> [MosaicPanel] {
        guard let spec = e.mosaic, let t = target(e.targetID) else { return [] }
        let center = spec.centre(for: t)
        let rig = rigNamed(plan.rigID)
        let panels = Mosaic.panels(spec.shot(by: rig), rig: rig, center: center)
        let filter: ImagingFilter? = e.goals.isEmpty && e.plannedFilters.count == 1 ? nil : timing?.filter ?? filterTonight(e)
        return Mosaic.panelsTonight(panels, center: center, hours: e.panelHours(filter: filter),
                                    blockHours: timing?.hours ?? 0, minimumHours: settings.minimumPanelHours)
    }

    /// "panel 3" or "panels 2 and 5" (shooting-order numbers, as on the plan page); nil for a single target.
    func panelNumbersText(_ e: PlanEntry, plan: Plan, timing: EntryTiming?) -> String? {
        guard let spec = e.mosaic, let t = target(e.targetID) else { return nil }
        let center = spec.centre(for: t)
        let rig = rigNamed(plan.rigID)
        let numbers = Mosaic.shootingNumbers(Mosaic.panels(spec.shot(by: rig), rig: rig, center: center), center: center)
        let chosen = panelsTonight(e, plan: plan, timing: timing).compactMap { numbers[$0.index] }
        switch chosen.count {
        case 0: return nil
        case 1: return "panel \(chosen[0])"
        default: return "panels " + chosen.dropLast().map(String.init).joined(separator: ", ") + " and \(chosen.last!)"
        }
    }

    /// A plan as ASIAIR import text (J2000): its entries in tonight's order, mosaics as their panels.
    func asiairText(_ plan: Plan) -> String {
        let rig = rigNamed(plan.rigID)
        let timings = tonightPlan?.planID == plan.id ? tonightPlan?.timings ?? [] : []
        return ASIAIRPlan.text(plan.shootingOrder(timings).flatMap { e in
            target(e.targetID).map { ASIAIRPlan.rows(name: e.targetName, target: $0, mosaic: e.mosaic?.shot(by: rig),
                                                     centre: e.centre, rig: rig) } ?? []
        })
    }

    /// Tonight's timings for a hand-built order (spec: "the app fills in optimal hand-off times").
    func previewTimings(_ entries: [PlanEntry]) async -> [EntryTiming] {
        let plan = Plan(name: "", rigID: rig.id, entries: entries, firstNight: nightDay(0))
        let targets = Dictionary(entries.compactMap { target($0.targetID) }.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let options = PlanNightOptions(settings: settings)
        let site = settings.site, limit = settings.darknessLimit, day = nightDay(0), forecast = forecastEntry?.forecast
        let precipitation = precip?.forecast
        let from: Date? = fromNow ? Date.now : nil
        return await Task.detached(priority: .userInitiated) {
            let c = NightContext(site: site, day: day, limit: limit, forecast: forecast, precipitation: precipitation)
            return PlanNight(plan: plan, targets: targets, context: c, options: options,
                             from: from.map { c.stepIndex(atOrAfter: $0) } ?? 0).timings
        }.value
    }

    func defaultPlanName() -> String { NightMath.planName(firstNight: nightDay(0), timeZone: timeZone) }

    /// Saves a plan and makes it the active one.
    /// Kept until hours are reached (the default): each entry starts with a goal for its filter from the model.
    func savePlan(name: String, entries: [PlanEntry], nights: Int, untilGoals: Bool = true, orderEachNight: Bool? = nil) {
        let rigID = rig.id
        let plan = Plan(name: name.isEmpty ? defaultPlanName() : name, rigID: rigID,
                        entries: untilGoals ? entries.map { withGoals($0, rigID: rigID) } : entries,
                        firstNight: nightDay(0), nights: nights, keepUntilGoals: untilGoals, orderEachNight: orderEachNight)
        userLog.plans.append(plan)
        userLog.activate(plan.id)
    }

    func entries(from choice: PlanChoice) -> [PlanEntry] {
        choice.entries.map { PlanEntry(targetID: $0.target.id, targetName: $0.target.displayName, filter: $0.filter,
                                       mosaic: row(for: $0.target.id)?.mosaicSpec) }
    }

    // MARK: Editing the active plan

    func updatePlan(_ id: UUID, _ change: (inout Plan) -> Void) {
        guard let i = userLog.plans.firstIndex(where: { $0.id == id }) else { return }
        var log = userLog
        change(&log.plans[i])
        userLog = log
    }

    /// Adds a target to the active plan (up to four), or starts a plan with it. `centre`: a single frame moved off the
    /// target (audit F15: centred for the group, or moved on the map); ignored for a mosaic, which keeps its own.
    @discardableResult
    func addToPlan(_ t: Target, filter: ImagingFilter, mosaic: MosaicSpec? = nil, centre: Equatorial? = nil) -> String {
        let centre = mosaic == nil ? centre : nil
        var entry = PlanEntry(targetID: t.id, targetName: t.displayName, filter: filter, mosaic: mosaic)
        entry.centre = centre
        if let plan = userLog.activePlan {
            if let i = plan.entries.firstIndex(where: { $0.targetID == t.id }) {
                guard plan.entries[i].mosaic != mosaic || plan.entries[i].filter != filter || plan.entries[i].centre != centre
                else { return "Already in \(plan.name)." }
                let goal = plan.untilGoals && !plan.entries[i].goals.isEmpty
                    && plan.entries[i].hourGoals?[filter.rawValue] == nil
                    ? suggestedGoal(plan.entries[i], filter: filter, rigID: plan.rigID) : nil
                updatePlan(plan.id) {
                    $0.entries[i].mosaic = mosaic
                    $0.entries[i].centre = centre
                    $0.entries[i].filter = filter
                    $0.entries[i].include(filter)
                    if let goal { $0.entries[i].setGoal(goal, for: filter) }
                }
                return "Updated in \(plan.name)."
            }
            guard plan.entries.count < Plan.maxEntries else { return "\(plan.name) already has four targets." }
            let added = plan.untilGoals ? withGoals(entry, rigID: plan.rigID) : entry
            updatePlan(plan.id) { $0.entries.append(added) }
            return "Added to \(plan.name)." + carriedHoursNote(t.id)
        }
        savePlan(name: "", entries: [entry], nights: 5)
        return "Started a new plan." + carriedHoursNote(t.id)
    }

    /// After adding a target that already has hours (feature audit FS1): says the entry carries on from them, and
    /// when they already reach its goals, that the goals need raising before it is scheduled.
    private func carriedHoursNote(_ targetID: String) -> String {
        guard let plan = userLog.activePlan, let e = plan.entries.first(where: { $0.targetID == targetID }),
              e.loggedHours > 0 else { return "" }
        let carried = String(format: " It carries on from the %.2f hours already logged.", e.loggedHours)
        return plan.untilGoals && e.goalsMet
            ? carried + " Those reach its hour goals, so raise them under Goals to schedule it." : carried
    }

    /// The stepper on the Plan tab: sets the hours for the night that logging goes to, in one slot of the target's
    /// record (the plan's rig; the given filter, else the entry's own; the panel for a mosaic).
    func logHours(_ hours: Double, plan: UUID, entry: UUID, panel: Int? = nil, filter: ImagingFilter? = nil) {
        guard let p = userLog.plans.first(where: { $0.id == plan }), let e = p.entries.first(where: { $0.id == entry })
        else { return }
        var slot = HourLog(night: logNight(), hours: 0, panel: panel, filter: filter ?? e.filter, rigID: p.rigID,
                           grid: panel != nil ? e.mosaic?.gridKey : nil)
        let existing = userLog.records[e.targetID]?.logs.first { $0.sameRecordSlot(as: slot) }
        if existing?.conditions == nil, hours > 0 {
            slot.conditions = conditions(targetID: e.targetID, night: slot.night, rigID: p.rigID)
        }
        var log = userLog
        log.setHours(hours, slot: slot, target: e.targetID, name: e.targetName)
        userLog = log
        if hours > 0 { followLoggedHours(e.targetID) }
    }

    /// Deletes a plan. The hours logged for its targets stay in their records (feature audit FS1). The view
    /// confirms first.
    func deletePlan(_ id: UUID) {
        var log = userLog
        log.plans.removeAll { $0.id == id }
        userLog = log
    }

    /// Switches a plan between "kept until hours are reached" and "kept for a number of nights".
    func setKeepUntilGoals(_ on: Bool, plan id: UUID) {
        guard let plan = userLog.plans.first(where: { $0.id == id }) else { return }
        let entries = on ? plan.entries.map { plan.isStandby($0) ? $0 : withGoals($0, rigID: plan.rigID) } : plan.entries
        updatePlan(id) { $0.keepUntilGoals = on; $0.entries = entries }
    }

    /// Makes an entry the plan's standby, the only one, or one of its targets again.
    func setStandby(_ on: Bool, entry id: UUID, plan planID: UUID) {
        updatePlan(planID) { p in
            for i in p.entries.indices { p.entries[i].standby = on && p.entries[i].id == id ? true : nil }
        }
    }

    /// Target search across the whole catalog (hand-built plans).
    func searchCatalog(_ query: String, limit: Int = 30) -> [Target] {
        let term = SearchTerm(query)
        guard term.text.count >= 2, let catalog else { return [] }
        return Array(catalog.targets.lazy.filter { $0.matches(term) }.prefix(limit))
    }
}
