import Foundation

/// Tonight's published pick, kept so that a new forecast doesn't flip it for little (weather-aware runs, Phase C). The
/// targets, their filters and their order change only when that gains an hour, when the pick is no longer possible, or when
/// the plan or a setting it depends on is changed by hand. Its times follow every forecast until its first window starts;
/// from then on it stands as it is.
public struct TonightPick: Codable, Sendable, Equatable {
    /// One target of the pick, in the order they are shot.
    public struct Item: Codable, Sendable, Equatable {
        public let entryID: UUID
        public let name: String
        public let filter: ImagingFilter
    }

    /// Minutes a different pick must gain (Jake's framework, 2026-12-22: a guess to try, not tested).
    public static let gainMinutes = 60.0
    /// A pick made after its own start (the app first opened in the middle of the night) can still follow the forecast
    /// that is downloading then.
    static let settling: TimeInterval = 15 * 60

    /// Local noon of the night.
    public let night: Date
    public let planID: UUID
    public let items: [Item]
    /// Every entry of the plan, as published.
    public let timings: [EntryTiming]
    /// When this pick was first published.
    public let since: Date
    /// Made with a forecast. The first forecast of a night replaces a pick made without one, and says nothing about it.
    let hasForecast: Bool
    /// What it was made from apart from the forecast (`TonightPick.edits`), and the hours logged then.
    let edits: String
    let logged: String

    /// The start of its first window; nil when nothing is shot.
    public var start: Date? { timings.compactMap { $0.dropped == nil ? $0.start : nil }.min() }

    /// Its first window has started, so it stands.
    public func isLocked(at now: Date) -> Bool {
        guard let start else { return false }
        return now >= max(start, since.addingTimeInterval(Self.settling))
    }

    /// Still what the plan asks for: neither it nor a setting it depends on has changed since.
    public func applies(to plan: Plan, night: Date, options: PlanNightOptions, site: Site, limit: DarknessLimit) -> Bool {
        planID == plan.id && abs(self.night.timeIntervalSince(night)) < 3600 && edits == Self.edits(plan, options: options, site: site, limit: limit)
    }

    /// The filter of each target in the pick, by target id.
    func fixedFilters(_ plan: Plan) -> [String: ImagingFilter] {
        Dictionary(items.compactMap { i in plan.entries.first { $0.id == i.entryID }.map { ($0.targetID, i.filter) } }, uniquingKeysWith: { a, _ in a })
    }

    /// "LDN 1622 with UV/IR cut, then IC 443 with D2"; nil when nothing is shot.
    public var words: String? {
        items.isEmpty ? nil : items.map { "\($0.name) with \($0.filter.rawValue)" }.joined(separator: ", then ")
    }

    // MARK: Publishing

    public struct Published: Sendable {
        public let night: PlanNight
        public let pick: TonightPick
        /// The pick it replaces, when a forecast changed it. nil for the first of a night and for changes made by hand.
        public let replaced: TonightPick?
    }

    /// Times the plan for tonight, holding on to `stored` as the rules above say. `night`: tonight's local noon.
    public static func publish(plan: Plan, targets: [String: Target], context c: NightContext, night: Date, options: PlanNightOptions,
                               bias: EntryBias, stored: TonightPick?, now: Date) -> Published {
        let fresh = PlanNight(plan: plan, targets: targets, context: c, options: options, bias: bias)
        let edits = edits(plan, options: options, site: c.site, limit: c.limit), logged = logged(plan)
        func pick(_ n: PlanNight, since: Date) -> TonightPick {
            TonightPick(night: night, planID: plan.id, items: items(plan, n.timings), timings: n.timings, since: since, hasForecast: c.hasForecast,
                        edits: edits, logged: logged)
        }
        guard let old = stored, abs(old.night.timeIntervalSince(night)) < 3600, old.planID == plan.id, old.edits == edits,
              old.hasForecast == c.hasForecast else {
            return Published(night: fresh, pick: pick(fresh, since: now), replaced: nil)
        }
        let fixed = old.fixedFilters(plan)
        if old.isLocked(at: now) {
            // The tracks still carry the newest forecast: only the pick and its times stand.
            let held = PlanNight(plan: plan, targets: targets, context: c, options: options, bias: bias, fixed: fixed)
            return Published(night: PlanNight(tracks: held.tracks, filters: held.filters, timings: old.timings), pick: old, replaced: nil)
        }
        guard old.logged == logged else { return Published(night: fresh, pick: pick(fresh, since: now), replaced: nil) }
        let new = pick(fresh, since: now)
        guard new.items != old.items else {
            return Published(night: fresh, pick: pick(fresh, since: old.since), replaced: nil)
        }
        func minutes(_ n: PlanNight) -> Double { n.usableMinutes(c, plan: plan, config: options.config) }
        if let held = again(old, plan: plan, targets: targets, context: c, options: options, bias: bias, fixed: fixed, fresh: fresh),
           minutes(fresh) - minutes(held) < gainMinutes {
            return Published(night: held, pick: pick(held, since: old.since), replaced: nil)
        }
        return Published(night: fresh, pick: new, replaced: old)
    }

    /// The old pick with the newest forecast; nil when one of its targets no longer gets a window.
    private static func again(_ old: TonightPick, plan: Plan, targets: [String: Target], context: NightContext, options: PlanNightOptions,
                              bias: EntryBias, fixed: [String: ImagingFilter], fresh: PlanNight) -> PlanNight? {
        var kept = plan, bias = bias
        bias.keepsOrder = true
        kept.entries = old.items.compactMap { i in plan.entries.first { $0.id == i.entryID } }
        let timed = PlanNight(plan: kept, targets: targets, context: context, options: options, bias: bias, fixed: fixed)
        guard items(kept, timed.timings).map(\.entryID) == old.items.map(\.entryID) else { return nil }
        // Every entry of the plan has a line: the ones outside the pick say why they are not shot.
        let timings = plan.entries.compactMap { e -> EntryTiming? in
            if let t = timed.timings.first(where: { $0.entryID == e.id }) { return t }
            guard var t = fresh.timings.first(where: { $0.entryID == e.id }) else { return nil }
            if t.dropped == nil { t = EntryTiming(entryID: e.id, dropped: .pickStands, filter: t.filter, horizon: t.horizon) }
            return t
        }
        let tracks = timed.tracks + fresh.tracks.filter { t in !timed.tracks.contains { $0.targetID == t.targetID } }
        return PlanNight(tracks: tracks, filters: fresh.filters.merging(timed.filters) { _, b in b }, timings: timings)
    }

    private static func items(_ plan: Plan, _ timings: [EntryTiming]) -> [Item] {
        timings.filter { $0.dropped == nil && $0.start != nil }.sorted { $0.start! < $1.start! }.compactMap { t in
            plan.entries.first { $0.id == t.entryID }.map { Item(entryID: $0.id, name: $0.displayName, filter: t.filter ?? $0.leadingFilter) }
        }
    }

    /// Everything a hand can change that decides the pick. Written out field by field: a dictionary has no fixed order.
    static func edits(_ plan: Plan, options o: PlanNightOptions, site: Site, limit: DarknessLimit) -> String {
        var parts = ["\(plan.rigID) \(plan.choosesOrder) \(plan.stopsAtGoals) \(limit.rawValue)",
                     "\(site.observer.latitude) \(site.observer.longitude) \(site.horizon.altitudes)",
                     "\(o.config) \(o.narrowbandMoonlight) \(o.clearCloud ?? -1)"]
        parts += ImagingFilter.allCases.map { "\($0.rawValue) \(o.moonRules[$0])" }
        parts += plan.entries.map { e in
            "\(e.id) \(e.targetID) \(plan.isStandby(e)) \(e.goalsMet) \(e.plannedFilters.map(\.rawValue)) \(e.goals.map { "\($0.filter.rawValue) \($0.hours)" })"
        }
        return parts.joined(separator: "\n")
    }

    private static func logged(_ plan: Plan) -> String {
        plan.entries.map { e in "\(e.id) \(e.hoursByFilter.map { "\($0.filter.rawValue) \($0.logged)" }) \(e.loggedHours)" }.joined(separator: "\n")
    }
}

extension PlanNight {
    /// Usable minutes inside the blocks, less setup at each.
    func usableMinutes(_ c: NightContext, plan: Plan, config: PlannerConfig) -> Double {
        guard let first = c.steps.first else { return 0 }
        func step(_ d: Date) -> Int { Int((d.timeIntervalSince(first) / 60 / NightContext.stepMinutes).rounded()) }
        return timings.reduce(0) { sum, t in
            guard t.dropped == nil, let start = t.start, let end = t.end, 
                  let id = plan.entries.first(where: { $0.id == t.entryID })?.targetID, let track = tracks.first(where: { $0.targetID == id }) else { return sum }
            let steps = track.usable[max(step(start), 0)..<min(max(step(end), 0), track.usable.count)].count { $0 > 0 }
            return sum + Double(max(steps - config.switchSteps, 0)) * NightContext.stepMinutes
        }
    }
}
