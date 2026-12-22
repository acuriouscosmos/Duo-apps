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
            let own = members[kind] ?? []
            let qualities = Parallel.map(own.count) { quality(own[$0]) }
            func candidate(_ i: Int) -> RunCandidate {
                let t = own[i], flag = flags[t.id]
                return RunCandidate(target: t, kind: kind, filters: filters,
                                    hours: SkyHours(track: SkyTrack(target: t, sky: sky, nights: nights), rules: filters.map { rules[$0] }),
                                    quality: qualities[i], isMine: flag == .shortlist || flag == .inProgress,
                                    seasonEnd: sky.seasonEnd(ra: t.raDeg, dec: t.decDeg, within: nights))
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
            return Group(kind: kind, filters: filters, list: list + mine.filter { !$0.isPossible })
        }
    }

    /// The ranking's time factor on the span's mean hours a night.
    static func timeFactor(_ hours: Double, nights: Int) -> Double {
        nights > 0 ? pow(Scorer.timeFactor(usableMinutes: hours * 60 / Double(nights)), 0.35) : 0
    }

    /// Up to `limit` targets to start with: first one of each kind, then whatever adds most by rank. An hour counts for
    /// less the more chosen targets could use it (a half, a third), so the picks spread over the night and the month,
    /// and one target that is up all night every night does not shut the others out. The user's own targets come before
    /// others of their kind (`mineFirst`). Never two closer than `apart` degrees: they share a frame. A target must add
    /// at least an hour every five nights.
    public func suggestion(limit: Int = Plan.maxEntries, apart: Double, mineFirst: Bool = true) -> [RunCandidate] {
        var pool = all.filter(\.isPossible)
        let best = pool.map(\.quality).max() ?? 0
        let nights = pool.first?.hours.nights.count ?? 0
        // How many chosen targets could use each step.
        var users = (0..<nights).map { Array(repeating: 0, count: pool[0].hours.nights[$0].allowed.count) }
        var chosen: [RunCandidate] = []
        func added(_ c: RunCandidate) -> Double {
            var steps = 0.0
            for k in 0..<nights { for (i, a) in c.hours.nights[k].allowed.enumerated() where a { steps += 1 / Double(users[k][i] + 1) } }
            return steps * SeasonSky.stepMinutes / 60
        }
        func take(from candidates: [RunCandidate], atLeast: Double) -> Bool {
            var top: (c: RunCandidate, worth: Double)?
            for c in candidates {
                let hours = added(c)
                guard hours >= atLeast else { continue }
                let worth = hours * PlanWeight.rank(quality: c.quality, best: best)
                if worth > (top?.worth ?? -1) { top = (c, worth) }
            }
            guard let c = top?.c else { return false }
            chosen.append(c)
            for k in 0..<nights { for (i, a) in c.hours.nights[k].allowed.enumerated() where a { users[k][i] += 1 } }
            pool.removeAll { Self.shareFrame($0.target, c.target, apart: apart) }
            return true
        }
        // The kind with the least to offer picks first, before a richer kind has covered its hours.
        let kinds = groups.map { g in (kind: g.kind, most: g.list.map(\.hours.total).max() ?? 0) }.sorted { $0.most < $1.most }
        for k in kinds where chosen.count < limit {
            let own = pool.filter { $0.kind == k.kind }, mine = own.filter(\.isMine)
            _ = take(from: mineFirst && !mine.isEmpty ? mine : own, atLeast: 0)
        }
        let enough = Double(nights) / 5
        while chosen.count < limit {
            if mineFirst, take(from: pool.filter(\.isMine), atLeast: enough) { continue }
            if !take(from: pool, atLeast: enough) { break }
        }
        return chosen
    }

    /// The candidate that would fill night `k` best: the most allowed hours by rank, an hour at least; nil when none
    /// may be shot. `chosen` targets and those sharing a frame with one are left out.
    public func filler(night k: Int, chosen: [RunCandidate], apart: Double) -> RunCandidate? {
        let best = all.map(\.quality).max() ?? 0
        return all.filter { c in
            c.hours.nights.indices.contains(k) && c.hours.nights[k].hours >= 1
                && !chosen.contains { Self.shareFrame($0.target, c.target, apart: apart) }
        }.max {
            $0.hours.nights[k].hours * PlanWeight.rank(quality: $0.quality, best: best)
                < $1.hours.nights[k].hours * PlanWeight.rank(quality: $1.quality, best: best)
        }
    }

    public static func shareFrame(_ a: Target, _ b: Target, apart: Double) -> Bool {
        a.id == b.id || AstroMath.separation(lon1: a.raDeg, lat1: a.decDeg, lon2: b.raDeg, lat2: b.decDeg) < apart
    }
}
