import Foundation

/// When a run's targets are likely to reach the hour goals Jake set (weather-aware runs, Phase B): the rest of the run
/// played through the weather of each past year, from tonight. The first nights follow the forecast. The answer is a
/// range, never a promise, and there is none without an hour goal.
public struct RunFinish: Sendable, Equatable {
    /// One target with an hour goal still to reach.
    public struct Finish: Sendable, Equatable, Identifiable {
        public let id: UUID
        public let targetID: String
        public let name: String
        /// The nights (their local noon) by which it was done in 10, 50 and 90% of the replays; nil where that share of
        /// them did not get there before the season ended.
        public let early: Date?
        public let middle: Date?
        public let late: Date?
        /// The first night with less than two usable hours, when the season ends within the year.
        public let seasonEnd: Date?

        public init(id: UUID, targetID: String, name: String, early: Date?, middle: Date?, late: Date?, seasonEnd: Date?) {
            self.id = id
            self.targetID = targetID
            self.name = name
            self.early = early
            self.middle = middle
            self.late = late
            self.seasonEnd = seasonEnd
        }

        /// "Likely done between January 20 and February 12". Always likely, never a date as a promise. `day`: a night's
        /// date in words, in the site's time zone.
        public func words(day: (Date) -> String) -> String {
            let before = seasonEnd.map { "before its season ends on \(day($0))" } ?? "within a year"
            guard let early, middle != nil else { return "Unlikely to reach its hours \(before)" }
            guard let late else { return "Could be done from \(day(early)) on, but in some years not \(before)" }
            return early == late ? "Likely done around \(day(early))" : "Likely done between \(day(early)) and \(day(late))"
        }
    }

    /// Clear dark hours in the run's nights: 10, 50 and 90% of the past years.
    public struct ClearHours: Sendable, Equatable {
        public let low: Double
        public let middle: Double
        public let high: Double
    }

    /// In the plan's order. Standbys, targets without hour goals and targets that have reached them are not here.
    public let finishes: [Finish]
    public let clearHours: ClearHours?
    /// Per finish, the night index each replay was done on; nil where it did not get there in season (tests).
    let replays: [[Int?]]

    /// Replays of each past year when only some of the clear nights are shot.
    static let draws = 4

    /// `typical`: over a year from tonight, its sky built with the Moon. `nightsLeft`: how many nights the plan still runs. `nightsShot`: the share
    /// of nights Jake images (`PlannerSettings.clearNightsShot`). `pressed`:
    /// false leaves out `SeasonPressure`, as the framework's own replays did (tests). nil when cancelled.
    public init?(plan: Plan, targets: [String: Target], nightsLeft: Int, options: PlanNightOptions, qualities: [String: Double],
                 weather: RunWeather?, typical: TypicalNights, nightsShot: Double, pressed: Bool = true) {
        let sky = typical.sky, years = typical.years
        let ahead = weather?.nights ?? []
        clearHours = Self.clearHours(years, sky: sky, nights: nightsLeft, ahead: ahead, options: options)

        let goals = plan.mainEntries.filter { !$0.goals.isEmpty && !$0.goalsMet && targets[$0.targetID] != nil }
        guard !goals.isEmpty else { finishes = []; replays = []; return }
        let tracks = targets.mapValues { SkyTrack(target: $0, sky: sky, nights: sky.nights.count) }
        guard let stage = RunSchedule.Stage(plan: plan, tracks: tracks, options: options, qualities: qualities, targets: targets,
                                            spanNights: nightsLeft,
                                            pressure: !pressed ? .none : SeasonPressure(plan: plan, targets: targets, sky: sky, options: options,
                                                                     typical: typical, nightsShot: nightsShot))
        else { return nil }
        let rows = goals.map { e in stage.entries.firstIndex { $0.id == e.id }! }
        let ends = goals.map { stage.tracks[$0.targetID]!.seasonEnd }
        /// Each goal can be reached on the nights before this one.
        let last = ends.map { $0 ?? stage.count }
        let days = Self.dayNumbers(sky)
        let share = min(max(nightsShot, 0), 1), draws = share < 1 ? Self.draws : 1
        var done = Array(repeating: [Int?](), count: goals.count)
        for y in years {
            for draw in 0..<draws {
                if Task.isCancelled { return nil }
                var state = stage.start
                for k in 0..<stage.count {
                    if rows.indices.allSatisfy({ state.reached[rows[$0]] != nil || k >= last[$0] }) { break }
                    guard share >= 1 || Self.chance(year: y.year, draw: draw, day: days[k]) < share else { continue }
                    stage.replay(night: k, ahead: k < ahead.count ? ahead[k] : nil, clear: y.clear[k], state: &state)
                }
                for (g, i) in rows.enumerated() { done[g].append(state.reached[i].flatMap { $0 < last[g] ? $0 : nil }) }
            }
        }
        replays = done
        finishes = goals.indices.map { g in
            let nights = done[g].map { $0 ?? Int.max }.sorted()
            func at(_ share: Double) -> Date? {
                let k = nights[min(max(Int((share * Double(nights.count)).rounded(.up)) - 1, 0), nights.count - 1)]
                return k == Int.max ? nil : sky.nights[k].noon
            }
            return Finish(id: goals[g].id, targetID: goals[g].targetID, name: goals[g].displayName,
                          early: at(0.1), middle: at(0.5), late: at(0.9), seasonEnd: ends[g].map { sky.nights[$0].noon })
        }
    }

    /// Fixed for a past year, a replay and a calendar date, so the range does not jitter from one day to the next.
    static func chance(year: Int, draw: Int, day: Int) -> Double {
        var x = UInt64(truncatingIfNeeded: year &* 1_000_003 &+ draw) &* 0x9E37_79B9_7F4A_7C15 &+ UInt64(truncatingIfNeeded: day)
        // SplitMix64.
        x &+= 0x9E37_79B9_7F4A_7C15
        x = (x ^ (x >> 30)) &* 0xBF58_476D_1CE4_E5B9
        x = (x ^ (x >> 27)) &* 0x94D0_49BB_1331_11EB
        x ^= x >> 31
        return Double(x >> 11) / Double(1 << 53)
    }

    /// The nights' calendar dates as day numbers.
    private static func dayNumbers(_ sky: SeasonSky) -> [Int] {
        sky.nights.map { Int((($0.noon.timeIntervalSince1970 + Double(sky.site.timeZone.secondsFromGMT(for: $0.noon))) / 86_400).rounded(.down)) }
    }

    private static func clearHours(_ years: [TypicalWeather.PastYear], sky: SeasonSky, nights: Int, ahead: [RunWeather.Night],
                                   options: PlanNightOptions) -> ClearHours? {
        let count = min(nights, sky.nights.count)
        guard count > 0 else { return nil }
        let sums = years.map { y in
            (0..<count).reduce(0.0) { sum, k in
                let past = SeasonSky.hours(y.clear[k])
                guard k < ahead.count else { return sum + past }
                switch ahead[k] {
                case .forecast(let c): return sum + c.clearHours(clearCloud: options.clearCloud)
                case .outlook(let o):
                    return sum + (o.label == .likely ? sky.nights[k].darkHours : o.label == .unlikely ? 0 : past)
                }
            }
        }.sorted()
        func at(_ share: Double) -> Double { sums[min(max(Int((share * Double(sums.count)).rounded(.up)) - 1, 0), sums.count - 1)] }
        return ClearHours(low: at(0.1), middle: at(0.5), high: at(0.9))
    }
}

extension RunSchedule.Stage {
    /// One night of a replay: what the weather labels say of it, else the past year's hours. A night without any clear
    /// allowed step is passed over.
    func replay(night k: Int, ahead: RunWeather.Night?, clear: [Bool], state: inout RunSchedule.Stage.State) {
        if let ahead {
            switch ahead {
            case .forecast: _ = shoot(night: k, ahead: ahead, state: &state); return
            case .outlook(let o) where o.label == .unlikely: return
            case .outlook(let o) where o.label == .likely: _ = shoot(night: k, ahead: nil, state: &state); return
            default: break
            }
        }
        guard lanes.contains(where: { $0.contains { l in zip(l.allowed[k], clear).contains { $0 && $1 } } }) else { return }
        _ = shoot(night: k, ahead: nil, clear: clear, state: &state)
    }
}
