import Foundation

/// How much a moonlight target whose season is ending goes ahead (weather-aware runs, Phase B): its hours left against
/// the hours still to expect before the season ends. Only for targets with an hour goal, in plans that choose their
/// order. In replays from every month (a pair, half of the clear nights) both targets reach 20 hours in 64% of runs with
/// it and 51% without; 30 hours in 47% against 32%. A dark-sky target needs no such help: Moon-down time is already its.
public struct SeasonPressure: Sendable {
    /// Hours still to expect from each night on, by target id: allowed hours, times how often the sky is clear at that
    /// time of year, times the share of nights shot.
    private let expected: [String: [Double]]

    /// No target is pressed.
    public static let none = SeasonPressure(expected: [:])

    private init(expected: [String: [Double]]) { self.expected = expected }

    /// `typical`: past weather over the sky's nights; nil away from home, where nothing is pressed.
    public init(plan: Plan, targets: [String: Target], sky: SeasonSky, options: PlanNightOptions, typical: TypicalNights?, nightsShot: Double) {
        guard let typical, plan.choosesOrder else { self = .none; return }
        var out: [String: [Double]] = [:]
        for e in plan.mainEntries where !e.goals.isEmpty && !e.goalsMet {
            let rules = e.goals.map { options.moonRules[$0.filter] }
            guard rules.contains(where: \.takesMoonlight), let target = targets[e.targetID] else { continue }
            let track = SkyTrack(target: target, sky: sky, nights: typical.clearShares.count)
            guard let end = track.seasonEnd else { continue }
            var sum = 0.0
            out[e.targetID] = track.nights.indices.reversed().map { k in
                if k < end { sum += SeasonSky.hours(SkyHours.anyOf(rules.map { track.allowed($0, night: k) })) * typical.clearShares[k] * nightsShot }
                return sum
            }.reversed()
        }
        expected = out
    }

    /// `EntryBias.urgency` on the sky's night `k`, with the hours the plan has logged so far.
    public func urgency(_ plan: Plan, night k: Int) -> [String: Double] {
        var out: [String: Double] = [:]
        for e in plan.entries {
            guard let hours = expected[e.targetID], k < hours.count else { continue }
            out[e.targetID] = Self.weight(left: e.goals.reduce(0) { $0 + e.remaining($1.filter) }, expected: hours[k])
        }
        return out
    }

    /// Up to five times the weight for a goal that needs every hour still to expect. Past that it falls off again: a goal
    /// that needs twice the hours the season has left takes nothing from the other targets.
    static func weight(left: Double, expected: Double) -> Double {
        guard left > 0 else { return 1 }
        let need = left / max(expected, 1e-6)
        return 1 + 4 * (need <= 1 ? need : max(2 - need, 0))
    }
}
