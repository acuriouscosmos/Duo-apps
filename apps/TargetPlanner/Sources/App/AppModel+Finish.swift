import Foundation
import PlannerCore

/// The likely finish of a run (weather-aware runs, Phase B): past weather near home, bundled with the app.
extension AppModel {
    /// The clear-hour record (`tools/weather/build_clear_hours.py`), read once.
    nonisolated static let typicalWeather: TypicalWeather? = Bundle.main.url(forResource: "clear-hours", withExtension: "bin")
        .flatMap { try? Data(contentsOf: $0) }.flatMap(TypicalWeather.init(data:))

    /// Past weather over the coming year; nil for a site the record doesn't speak for. Built once a day beside the
    /// season sky.
    func typicalNights() async -> TypicalNights? {
        let key = seasonKey
        if let c = typicalNightsCache, c.key == key { return c.nights }
        let sky = await seasonSky()
        let nights = await Task.detached(priority: .userInitiated) { Self.typicalWeather.flatMap { TypicalNights($0, sky: sky) } }.value
        if key == seasonKey { typicalNightsCache = (key, nights) }
        return nights
    }

    /// How hard an ending season presses a plan's moonlight targets; costs nothing for a plan it has no part in.
    func seasonPressure(_ plan: Plan) async -> SeasonPressure {
        guard plan.choosesOrder, plan.mainEntries.contains(where: { !$0.goals.isEmpty && !$0.goalsMet }) else { return .none }
        let typical = await typicalNights(), sky = await seasonSky(), targets = targetsByID(plan)
        let options = PlanNightOptions(settings: settings), share = settings.clearNightsShot
        return await Task.detached(priority: .userInitiated) {
            SeasonPressure(plan: plan, targets: targets, sky: sky, options: options, typical: typical, nightsShot: share)
        }.value
    }

    func targetsByID(_ plan: Plan) -> [String: Target] {
        Dictionary(plan.entries.compactMap { e in target(e.targetID).map { ($0.id, $0) } }, uniquingKeysWith: { a, _ in a })
    }

    nonisolated enum LikelyFinish: Sendable {
        /// The site is too far from the airports the record comes from.
        case noRecord
        case range(RunFinish)
    }

    /// Changes when a plan's likely finish has to be worked out again, apart from the plan itself.
    var finishKey: String { "\(seasonKey) \(weatherKey) \(settings.clearNightsShot)" }

    /// The plan's hour goals played through the weather of past years; the last answer of each plan is kept. nil when
    /// cancelled.
    func likelyFinish(_ plan: Plan, nights: Int) async -> LikelyFinish? {
        let options = PlanNightOptions(settings: settings)
        let key = "\(finishKey) \(nights) \(options)"
        if let c = finishCache[plan.id], c.key == key, c.plan == plan { return c.finish }
        guard let typical = await typicalNights() else { return .noRecord }
        let targets = targetsByID(plan), qualities = standingQualities(Array(targets.values), rigID: plan.rigID)
        let site = settings.site, limit = settings.darknessLimit, first = nightDay(0), sources = weatherSources()
        let share = settings.clearNightsShot
        let task = Task.detached(priority: .userInitiated) { () -> RunFinish? in
            let weather = RunWeather(site: site, limit: limit, firstNight: first, forecast: sources.forecast, precipitation: sources.service)
            return RunFinish(plan: plan, targets: targets, nightsLeft: nights, options: options, qualities: qualities,
                             weather: weather, typical: typical, nightsShot: share)
        }
        let made = await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
        guard let made, !Task.isCancelled else { return nil }
        // The run builder makes a new plan with every change; only the last few answers are worth keeping.
        if finishCache.count > 8 { finishCache = [:] }
        finishCache[plan.id] = (key, plan, .range(made))
        return .range(made)
    }
}
