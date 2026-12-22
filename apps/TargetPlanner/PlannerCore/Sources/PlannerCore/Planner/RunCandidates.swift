import Foundation

/// A target a run could hold: its kind's filters and the hours the sky allows it over the span.
public struct RunCandidate: Sendable, Identifiable {
    public let target: Target
    public let kind: RunKind
    /// Every filter ticked for the kind, in display order.
    public let filters: [ImagingFilter]
    /// Time with any of the filters allowed.
    public let hours: SkyHours
    /// Rank on a standard night (`PlanWeight.standingQuality`).
    public let quality: Double
    /// Shortlisted or in progress.
    public let isMine: Bool
    /// The first night of the span with under two dark hours up, when the season ends inside it.
    public let seasonEnd: Date?
    /// One of its filters may shoot under a bright Moon (`MoonRule.takesMoonlight`). The others need dark sky.
    public let takesMoonlight: Bool

    public var id: String { target.id }
    public var isPossible: Bool { hours.total > 0 }

    /// Quality with the ranking's time factor on the span's mean night, so a fine target with an hour a week does not
    /// lead one with five hours a night.
    public var value: Double { quality * RunCandidates.timeFactor(hours.total, nights: hours.nights.count) }

    /// Why no night of the span allows it; nil when one does.
    public var impossibleReason: String? {
        guard !isPossible else { return nil }
        return hours.upTotal > 0 ? "Too much Moon for \(filters.words) on every night it is up"
            : "Below your horizon on every night while it is dark"
    }
}

/// The candidates of a run, a list per ticked kind, and which to start with (run planner, Phase C).
public struct RunCandidates: Sendable {
    public struct Group: Sendable, Identifiable {
        public let kind: RunKind
        public let filters: [ImagingFilter]
        /// As `RunCandidate.takesMoonlight`: the same for the whole kind.
        public let takesMoonlight: Bool
        /// The user's own targets first (when asked for), then by value; the ones no night allows last.
        public let list: [RunCandidate]

        public var id: RunKind { kind }
    }

    /// The most a kind lists beyond the user's own targets.
    public static let listLimit = 40

    public let groups: [Group]
    public var all: [RunCandidate] { groups.flatMap(\.list) }

    /// `kinds`: the ticked kinds with their filters, one or more each. `flags`: the user's status per target; done and skipped ones are
    /// left out. `mineFirst`: "Start from My targets". `quality`: 0 leaves a target out (it doesn't frame on the rig), unless
    /// it is one of the user's own.
    public init(targets: [Target], kinds: [RunKind: [ImagingFilter]], sky: SeasonSky, nights: Int, rules: MoonRules,
                flags: [String: TargetFlag] = [:], mineFirst: Bool = true, limit: Int = listLimit,
                quality: @Sendable (Target) -> Double) {
        let ticked = RunKind.listingOrder.filter { kinds[$0]?.isEmpty == false }
        let kindOf: [RunKind?] = Parallel.map(targets.count) { i in
            flags[targets[i].id] == .done || flags[targets[i].id] == .skip ? nil : ticked.first { $0.contains(targets[i]) }
        }
        var members: [RunKind: [Target]] = [:]
        for (t, k) in zip(targets, kindOf) { if let k { members[k, default: []].append(t) } }

        groups = RunKind.allCases.compactMap { kind -> Group? in
            guard let filters = kinds[kind], !filters.isEmpty else { return nil }
            let own = members[kind] ?? [], moonlight = filters.contains { rules[$0].takesMoonlight }
            let qualities = Parallel.map(own.count) { quality(own[$0]) }
            func candidate(_ i: Int) -> RunCandidate {
                let t = own[i], flag = flags[t.id]
                return RunCandidate(target: t, kind: kind, filters: filters,
                                    hours: SkyHours(track: SkyTrack(target: t, sky: sky, nights: nights), rules: filters.map { rules[$0] }),
                                    quality: qualities[i], isMine: flag == .shortlist || flag == .inProgress,
                                    seasonEnd: sky.seasonEnd(ra: t.raDeg, dec: t.decDeg, within: nights), takesMoonlight: moonlight)
            }
            let order = own.indices.sorted { qualities[$0] == qualities[$1] ? own[$0].id < own[$1].id : qualities[$0] > qualities[$1] }
            var mine: [RunCandidate] = [], others: [RunCandidate] = []
            // A value never exceeds its quality: once the list is full of values above the next quality, no later
            // target can enter it. So thousands of galaxies cost only the ones near the top.
            for i in order {
                let flag = flags[own[i].id], isMine = flag == .shortlist || flag == .inProgress
                if isMine {
                    mine.append(candidate(i))
                } else if qualities[i] > 0, others.count < limit || others[limit - 1].value < qualities[i] {
                    let c = candidate(i)
                    guard c.isPossible else { continue }
                    let at = others.firstIndex { $0.value < c.value } ?? others.count
                    others.insert(c, at: at)
                    if others.count > limit { others.removeLast() }
                }
            }
            let possible = mine.filter(\.isPossible).sorted { $0.value > $1.value }
            let list = mineFirst ? possible + others : (possible + others).sorted { $0.value > $1.value }
            return Group(kind: kind, filters: filters, takesMoonlight: moonlight, list: list + mine.filter { !$0.isPossible })
        }
    }

    /// The ranking's time factor on the span's mean hours a night.
    static func timeFactor(_ hours: Double, nights: Int) -> Double {
        nights > 0 ? pow(Scorer.timeFactor(usableMinutes: hours * 60 / Double(nights)), 0.35) : 0
    }

    /// The targets to start a run with: the best one that needs dark sky and the best one that takes moonlight, by hours
    /// added times rank (weather-aware runs, Phase A). In the replay of 17 years a moonlight partner cost the dark-sky
    /// target nothing, while two dark-sky targets split its hours. With only one sort among the ticked kinds, `limit` of
    /// that sort, from different kinds where there are several. An hour counts for less the more chosen targets could use
    /// it (a half, a third), so the picks spread over the night and the month. The user's own targets come before others
    /// (`mineFirst`). Never two closer than `apart` degrees: they share a frame.
    public func suggestion(limit: Int = Plan.maxRunEntries, apart: Double, mineFirst: Bool = true) -> [RunCandidate] {
        var pool = all.filter(\.isPossible)
        let best = pool.map(\.quality).max() ?? 0
        var users = Coverage(of: pool)
        var chosen: [RunCandidate] = []
        func take(from candidates: [RunCandidate], atLeast: Double = 0) {
            let mine = mineFirst ? candidates.filter(\.isMine) : []
            var top: (c: RunCandidate, worth: Double)?
            for c in mine.isEmpty ? candidates : mine {
                let hours = users.added(c), worth = hours * PlanWeight.rank(quality: c.quality, best: best)
                if hours >= atLeast, worth > (top?.worth ?? 0) { top = (c, worth) }
            }
            guard let c = top?.c else { return }
            chosen.append(c)
            users.add(c)
            pool.removeAll { Self.shareFrame($0.target, c.target, apart: apart) }
        }
        // The scarcer hours pick first.
        if pool.contains(where: { !$0.takesMoonlight }), pool.contains(where: \.takesMoonlight) {
            for moonlight in [false, true] where chosen.count < limit { take(from: pool.filter { $0.takesMoonlight == moonlight }) }
        }
        // One sort only: the kind with the least to offer picks first, before a richer kind has covered its hours.
        let kinds = groups.map { g in (kind: g.kind, most: g.list.map(\.hours.total).max() ?? 0) }.sorted { $0.most < $1.most }
        for k in kinds where chosen.count < limit && !chosen.contains(where: { $0.kind == k.kind }) { take(from: pool.filter { $0.kind == k.kind }) }
        // More of a kind must be worth it: an hour every five nights at least.
        while chosen.count < limit, !pool.isEmpty {
            let before = chosen.count
            take(from: pool, atLeast: Double(pool[0].hours.nights.count) / 5)
            if chosen.count == before { break }
        }
        return chosen
    }

    /// Why two targets of one sort make a weaker pair; nil for any other choice.
    public static func pairNote(_ chosen: [RunCandidate]) -> String? {
        guard chosen.count > 1 else { return nil }
        if chosen.allSatisfy({ !$0.takesMoonlight }) {
            return "Both need dark sky and split its hours; one that takes moonlight would cost the other nothing."
        }
        if chosen.allSatisfy(\.takesMoonlight) {
            return "Both take moonlight and split its hours; one that needs dark sky would use the moonless ones better."
        }
        return nil
    }

    /// A target that could stand by for a run, and the hours it would find.
    public struct Standby: Sendable, Identifiable {
        public let candidate: RunCandidate
        /// Hours over the span that it may use and none of the run's targets can.
        public let idleHours: Double
        /// Nights with at least an hour of them.
        public let nights: Int

        public var id: String { candidate.id }
    }

    /// Standbys for the chosen targets, the best first: hours none of the chosen can use, on nights with at least one such
    /// hour, times rank; the user's own first (`mineFirst`). None shares a frame with a chosen target.
    public func standbys(for chosen: [RunCandidate], apart: Double, mineFirst: Bool = true, limit: Int = 6) -> [Standby] {
        guard !chosen.isEmpty else { return [] }
        let best = all.map(\.quality).max() ?? 0
        var users = Coverage(of: chosen)
        for c in chosen { users.add(c) }
        let found = all.compactMap { c -> (standby: Standby, worth: Double)? in
            guard c.isPossible, !chosen.contains(where: { Self.shareFrame($0.target, c.target, apart: apart) }) else { return nil }
            let hours = users.idle(c).filter { $0 >= 1 }
            guard !hours.isEmpty else { return nil }
            let s = Standby(candidate: c, idleHours: hours.reduce(0, +), nights: hours.count)
            return (s, s.idleHours * PlanWeight.rank(quality: c.quality, best: best))
        }
        return found.sorted {
            let a = mineFirst && $0.standby.candidate.isMine, b = mineFirst && $1.standby.candidate.isMine
            if a != b { return a }
            return $0.worth == $1.worth ? $0.standby.id < $1.standby.id : $0.worth > $1.worth
        }.prefix(limit).map(\.standby)
    }

    /// How many chosen targets could use each step of the span.
    private struct Coverage {
        private var users: [[Int]]

        init(of pool: [RunCandidate]) {
            users = pool.first?.hours.nights.map { Array(repeating: 0, count: $0.allowed.count) } ?? []
        }

        mutating func add(_ c: RunCandidate) {
            for k in users.indices { for (i, a) in c.hours.nights[k].allowed.enumerated() where a { users[k][i] += 1 } }
        }

        /// Hours a target would add, one that n chosen targets could already use counting 1/(n + 1).
        func added(_ c: RunCandidate) -> Double {
            var steps = 0.0
            for k in users.indices { for (i, a) in c.hours.nights[k].allowed.enumerated() where a { steps += 1 / Double(users[k][i] + 1) } }
            return steps * SeasonSky.stepMinutes / 60
        }

        /// A target's hours on each night that no chosen one could use.
        func idle(_ c: RunCandidate) -> [Double] {
            users.indices.map { k in SeasonSky.hours(c.hours.nights[k].allowed.enumerated().map { i, a in a && users[k][i] == 0 }) }
        }
    }

    public static func shareFrame(_ a: Target, _ b: Target, apart: Double) -> Bool {
        a.id == b.id || AstroMath.separation(lon1: a.raDeg, lat1: a.decDeg, lon2: b.raDeg, lat2: b.decDeg) < apart
    }
}
