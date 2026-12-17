import Foundation
import PlannerCore

/// A plan the builder offers: its targets with filters, and tonight's blocks.
nonisolated struct PlanChoice: Sendable, Identifiable {
    let id = UUID()
    let entries: [(target: Target, filter: ImagingFilter)]
    let blocks: [(start: Date, end: Date)]
    let value: Double
}

/// Plans, logged hours, calibration and integration estimates (spec, Plan my night and Integration-time).
extension AppModel {
    func target(_ id: String) -> Target? { catalogIndex[id] }

    func rigNamed(_ id: String) -> Rig { settings.rigs.first { $0.id == id } ?? settings.activeRig }

    var plannerConfig: PlannerConfig { PlannerConfig(meridianFlip: settings.meridianFlipLoss) }

    /// Hours wanted for an entry: the sum of its hour goals, or (without goals) the model's hours to its goal level
    /// with its filter, under tonight's mean sky for the target.
    func goalHours(_ e: PlanEntry, rigID: String) -> Double? {
        if !e.goals.isEmpty { return e.goalProgress.goal }
        guard let t = target(e.targetID) else { return nil }
        return estimate(t, rig: rigNamed(rigID), level: e.goal)[e.filter].map { $0 * Double(e.mosaic?.panels ?? 1) }
    }

    /// Hours logged and wanted for an entry: toward its hour goals when it has them, else all hours on the target.
    func progress(_ e: PlanEntry, rigID: String) -> (logged: Double, goal: Double?) {
        if !e.goals.isEmpty { let p = e.goalProgress; return (p.logged, p.goal) }
        return (userLog.loggedHours(for: e.targetID), goalHours(e, rigID: rigID))
    }

    /// Starting hour goal for one filter: the model's hours to the entry's level (all panels), rounded up to
    /// half an hour; 5 hours when the model has none.
    func suggestedGoal(_ e: PlanEntry, filter: ImagingFilter, rigID: String) -> Double {
        let h = target(e.targetID).flatMap { estimate($0, rig: rigNamed(rigID), level: e.goal)[filter] }
            .map { $0 * Double(e.mosaic?.panels ?? 1) }
        guard let h, h.isFinite, h > 0 else { return 5 }
        return min(max((h * 2).rounded(.up) / 2, 0.5), 300)
    }

    /// The entry with a goal for its own filter when it has none yet.
    func withGoals(_ e: PlanEntry, rigID: String) -> PlanEntry {
        guard e.goals.isEmpty else { return e }
        var e = e
        e.setGoal(suggestedGoal(e, filter: e.filter, rigID: rigID), for: e.filter)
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

    /// Moon illumination for the night on screen (now, before tracks exist).
    var nightMoonIllumination: Double { tracks?.context.moonIllumination ?? moonIllumination ?? 0 }

    /// The filter an entry shoots tonight (its goal furthest from done; narrowband first under a bright Moon).
    func filterTonight(_ e: PlanEntry) -> ImagingFilter { e.filterTonight(moonIllumination: nightMoonIllumination) }

    /// Hours per filter at one level, for tonight's sky at the target (site zenith when it's not up).
    func estimate(_ t: Target, rig: Rig, level: ResultLevel) -> [ImagingFilter: Double] {
        let row = row(for: t.id)
        let sky = row?.track.skyMu ?? settings.site.zenithSky
        return SNRModel.hoursByFilter(level: level, rig: rig, target: t, skyMu: sky,
                                      signalTransmission: row?.track.transmission ?? 1, options: estimateOptions)
    }

    // MARK: Building

    /// Best plan and two alternatives for tonight from the top 25 targets plus any pinned (spec, Building a plan).
    func buildPlanChoices(pinned: [String] = []) async -> [PlanChoice] {
        let top = topTargets(25)
        var candidates: [(Target, ImagingFilter)] = top.compactMap { r in r.filter.map { (r.target, $0) } }
        for id in pinned where !candidates.contains(where: { $0.0.id == id }) {
            if let t = target(id), let f = row(for: id)?.filter { candidates.append((t, f)) }
        }
        let site = settings.site, limit = settings.darknessLimit, day = nightDay(0), forecast = entry?.forecast
        let precipitation = precip?.forecast
        let config = plannerConfig, moonlight = settings.narrowbandMoonlight, clearCloud = settings.thresholds.goodCloud
        let list = candidates
        return await Task.detached(priority: .userInitiated) {
            let c = NightContext(site: site, day: day, limit: limit, forecast: forecast, precipitation: precipitation)
            let tracks = NightTracks.planTracks(for: list.map(\.0), filters: list.map(\.1), in: c,
                                                narrowbandMoonlight: moonlight, clearCloud: clearCloud)
            let step = NightContext.stepMinutes * 60
            return Planner.build(tracks: tracks, config: config).map { o in
                PlanChoice(entries: o.order.map { (target: list[$0].0, filter: list[$0].1) },
                           blocks: o.blocks.map { (start: c.steps[$0.start], end: c.steps[$0.end - 1].addingTimeInterval(step)) },
                           value: o.value)
            }
        }.value
    }

    /// Tonight's timings for a hand-built order (spec: "the app fills in optimal hand-off times").
    func previewTimings(_ entries: [PlanEntry]) async -> [EntryTiming] {
        let plan = Plan(name: "", rigID: rig.id, entries: entries, firstNight: nightDay(0))
        let targets = entries.compactMap { target($0.targetID) }
        let filters: [ImagingFilter?] = entries.compactMap { e in target(e.targetID).map { _ in filterTonight(e) } }
        let moonlight = settings.narrowbandMoonlight, clearCloud = settings.thresholds.goodCloud
        let site = settings.site, limit = settings.darknessLimit, day = nightDay(0), forecast = entry?.forecast
        let precipitation = precip?.forecast
        let config = plannerConfig
        return await Task.detached(priority: .userInitiated) {
            let c = NightContext(site: site, day: day, limit: limit, forecast: forecast, precipitation: precipitation)
            return plan.timings(tracks: NightTracks.planTracks(for: targets, filters: filters, in: c, narrowbandMoonlight: moonlight,
                                                                   clearCloud: clearCloud),
                                steps: c.steps, config: config)
        }.value
    }

    func defaultPlanName() -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = timeZone
        f.dateFormat = "MMMM d"
        return "Plan from \(f.string(from: nightDay(0)))"
    }

    /// Saves a plan and makes it the active one.
    /// Kept until hours are reached (the default): each entry starts with a goal for its filter from the model.
    func savePlan(name: String, entries: [PlanEntry], nights: Int, untilGoals: Bool = true) {
        let rigID = rig.id
        let plan = Plan(name: name.isEmpty ? defaultPlanName() : name, rigID: rigID,
                        entries: untilGoals ? entries.map { withGoals($0, rigID: rigID) } : entries,
                        firstNight: nightDay(0), nights: nights, keepUntilGoals: untilGoals)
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

    /// Adds a target to the active plan (up to four), or starts a plan with it.
    @discardableResult
    func addToPlan(_ t: Target, filter: ImagingFilter, mosaic: MosaicSpec? = nil) -> String {
        let entry = PlanEntry(targetID: t.id, targetName: t.displayName, filter: filter, mosaic: mosaic)
        if let plan = userLog.activePlan {
            if let i = plan.entries.firstIndex(where: { $0.targetID == t.id }) {
                guard plan.entries[i].mosaic != mosaic || plan.entries[i].filter != filter else { return "Already in \(plan.name)." }
                let goal = plan.untilGoals && !plan.entries[i].goals.isEmpty
                    && plan.entries[i].hourGoals?[filter.rawValue] == nil
                    ? suggestedGoal(plan.entries[i], filter: filter, rigID: plan.rigID) : nil
                updatePlan(plan.id) {
                    $0.entries[i].mosaic = mosaic
                    $0.entries[i].filter = filter
                    if let goal { $0.entries[i].setGoal(goal, for: filter) }
                }
                return "Updated in \(plan.name)."
            }
            guard plan.entries.count < Plan.maxEntries else { return "\(plan.name) already has four targets." }
            let added = plan.untilGoals ? withGoals(entry, rigID: plan.rigID) : entry
            updatePlan(plan.id) { $0.entries.append(added) }
            return "Added to \(plan.name)."
        }
        savePlan(name: "", entries: [entry], nights: 5)
        return "Started a new plan."
    }

    func logHours(_ hours: Double, plan: UUID, entry: UUID, panel: Int? = nil, filter: ImagingFilter? = nil) {
        let night = logNight()
        updatePlan(plan) { p in
            guard let i = p.entries.firstIndex(where: { $0.id == entry }) else { return }
            p.entries[i].setHours(hours, on: night, panel: panel, filter: filter)
        }
    }

    /// Deletes a plan and the hours logged in it (Jake, 2026-12-17). The view confirms first.
    func deletePlan(_ id: UUID) {
        var log = userLog
        log.plans.removeAll { $0.id == id }
        userLog = log
    }

    /// Switches a plan between "kept until hours are reached" and "kept for a number of nights".
    func setKeepUntilGoals(_ on: Bool, plan id: UUID) {
        guard let plan = userLog.plans.first(where: { $0.id == id }) else { return }
        let entries = on ? plan.entries.map { withGoals($0, rigID: plan.rigID) } : plan.entries
        updatePlan(id) { $0.keepUntilGoals = on; $0.entries = entries }
    }

    // MARK: Calibration

    /// Logs a finished project; the model's hours are worked out now under the reference sky.
    func addCalibration(target t: Target, rigID: String, filter: ImagingFilter, hours: Double, level: ResultLevel) -> Bool {
        var options = estimateOptions
        options.calibration = [:]
        let signal = t.signal(options: options)
        guard let model = SNRModel.hours(level: level, rig: rigNamed(rigID), filter: filter, majorArcmin: t.majArcmin,
                                         signal: signal, skyMu: settings.site.zenithSky, framesKept: options.framesKept)
        else { return false }
        userLog.calibration.append(CalibrationEntry(date: .now, targetID: t.id, targetName: t.displayName, rigID: rigID,
                                                    filter: filter, hours: hours, level: level, modelHours: model))
        return true
    }

    // MARK: Nights needed

    /// Mean hours a night the target is up (clear sky assumed) over the next 30 nights, sampled every third night.
    func clearNightHours(_ t: Target) async -> Double {
        let site = settings.site, limit = settings.darknessLimit
        let days = stride(from: 0, to: 30, by: 3).map { nightDay($0) }
        return await Task.detached(priority: .utility) {
            let hours = days.map { day in
                NightTracks(context: NightContext(site: site, day: day, limit: limit), targets: [t]).summaries[0].upMinutes / 60
            }
            return hours.reduce(0, +) / Double(max(hours.count, 1))
        }.value
    }

    /// Target search across the whole catalog (calibration entry, hand-built plans).
    func searchCatalog(_ query: String, limit: Int = 30) -> [Target] {
        let q = Catalog.fold(query.trimmingCharacters(in: .whitespaces))
        guard q.count >= 2, let catalog else { return [] }
        return Array(catalog.targets.lazy.filter { $0.searchNames.contains { Catalog.fold($0).contains(q) } }.prefix(limit))
    }
}
