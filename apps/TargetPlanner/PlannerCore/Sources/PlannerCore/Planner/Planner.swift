import Foundation

/// One candidate's night on the 5-minute dark grid, as the planner needs it.
public struct PlanTrack: Sendable, Equatable {
    public let targetID: String
    /// v(t) = altitude weight × cloud weight × sky factor (spec, Plan my night).
    public let value: [Double]
    /// altitude weight × cloud weight: 1 for a full-weight usable step.
    public let usable: [Double]
    /// Apparent altitude (degrees) and Moon separation (degrees, nil while the Moon is down).
    public let altitude: [Double]
    public let moonSeparation: [Double?]
    /// Step of meridian transit inside the night, if any.
    public let transitStep: Int?
    /// Altitude weight alone (above the horizon profile when over 0), without cloud: for the times a target clears
    /// and leaves the horizon (audit F8). Defaults to `usable`.
    public let up: [Double]
    /// `usable` as it was before a Moon rule took steps out (run planner, Phase B): tells a target the Moon rules out
    /// from one that is not up. Defaults to `usable`.
    public let usableAnyMoon: [Double]

    public init(targetID: String, value: [Double], usable: [Double], altitude: [Double] = [],
                moonSeparation: [Double?] = [], transitStep: Int? = nil, up: [Double] = [], usableAnyMoon: [Double] = []) {
        self.targetID = targetID
        self.value = value
        self.usable = usable
        self.altitude = altitude.isEmpty ? Array(repeating: 0, count: value.count) : altitude
        self.moonSeparation = moonSeparation.isEmpty ? Array(repeating: nil, count: value.count) : moonSeparation
        self.transitStep = transitStep
        self.up = up.count == value.count ? up : usable
        self.usableAnyMoon = usableAnyMoon.count == value.count ? usableAnyMoon : usable
    }

    /// The same track from step `from` on, with steps renumbered from 0 ("From now", audit F1).
    public func sliced(from: Int) -> PlanTrack {
        let f = min(max(from, 0), value.count)
        return PlanTrack(targetID: targetID, value: Array(value[f...]), usable: Array(usable[f...]),
                         altitude: Array(altitude[f...]), moonSeparation: Array(moonSeparation[f...]),
                         transitStep: transitStep.flatMap { $0 >= f ? $0 - f : nil }, up: Array(up[f...]),
                         usableAnyMoon: Array(usableAnyMoon[f...]))
    }

    /// The first `n` steps.
    func prefix(_ n: Int) -> PlanTrack {
        PlanTrack(targetID: targetID, value: Array(value.prefix(n)), usable: Array(usable.prefix(n)),
                  altitude: Array(altitude.prefix(n)), moonSeparation: Array(moonSeparation.prefix(n)),
                  transitStep: transitStep.flatMap { $0 < n ? $0 : nil }, up: Array(up.prefix(n)),
                  usableAnyMoon: Array(usableAnyMoon.prefix(n)))
    }

    public var usableMinutes: Double { usable.reduce(0, +) * NightContext.stepMinutes }

    /// Too little time tonight because of the Moon rule: there would be enough without it.
    public func isRuledOutByMoon(minimumMinutes: Double) -> Bool {
        usableMinutes < minimumMinutes && usableAnyMoon.reduce(0, +) * NightContext.stepMinutes >= minimumMinutes
    }

    /// The same track with its value scaled by `weight` (audit F13: rank and hours left). Usable time, and so
    /// which entries are dropped for being short, is unchanged.
    public func weighted(_ weight: Double) -> PlanTrack {
        guard abs(weight - 1) > 1e-12 else { return self }
        let w = max(weight, 0)
        return replacing(value: value.map { $0 * w })
    }

    /// The same track with its value at half on the steps in `dark`: a D1 or D2 target gives way there to a filter
    /// that needs the Moon down (`PlanWeight.yielding`).
    func halved(on dark: [Bool]) -> PlanTrack {
        guard dark.contains(true) else { return self }
        return replacing(value: value.indices.map { $0 < dark.count && dark[$0] ? value[$0] * PlanWeight.yielding : value[$0] })
    }

    /// The same track with nothing usable on the steps in `taken` (a standby beside a plan's other targets).
    func without(_ taken: [Bool]) -> PlanTrack {
        guard taken.contains(true) else { return self }
        func cut(_ v: [Double]) -> [Double] { v.indices.map { $0 < taken.count && taken[$0] ? 0 : v[$0] } }
        return PlanTrack(targetID: targetID, value: cut(value), usable: cut(usable), altitude: altitude, moonSeparation: moonSeparation,
                         transitStep: transitStep, up: up, usableAnyMoon: usableAnyMoon)
    }

    private func replacing(value: [Double]) -> PlanTrack {
        PlanTrack(targetID: targetID, value: value, usable: usable, altitude: altitude, moonSeparation: moonSeparation,
                  transitStep: transitStep, up: up, usableAnyMoon: usableAnyMoon)
    }
}

/// How much a candidate's minutes are worth to the planner (audit F13, package 7). Before this, the planner
/// maximised sky-weighted minutes over the top 25, so rank 25 counted the same as rank 1 and hours still
/// wanted were ignored.
public enum PlanWeight {
    /// The lowest weight a rank can give, so the bottom of the top 25 still fills a gap in the night.
    public static let minimumRankWeight = 0.25

    /// What a D1 or D2 step is worth while a UV/IR cut or IR pass target of the same plan could use it (run planner):
    /// Moon-down time goes first to the filters that need it. Without this a better-ranked D2 target takes every
    /// moonless hour and a dark nebula beside it gets none, since D2 is allowed all night.
    public static let yielding = 0.5

    /// The part of a row's score that isn't time: F^0.25 · C^0.30 · S^0.10 · (1 + H). The planner weighs time
    /// itself, step by step, so the time factor is left out rather than counted twice.
    public static func quality(_ row: ScoredTarget) -> Double {
        let t = pow(max(row.t, 0), 0.35)
        return t > 1e-9 ? row.score / 100 / t : 0
    }

    /// Weight from rank: quality relative to the best candidate's, at least `minimumRankWeight`.
    public static func rank(quality: Double, best: Double) -> Double {
        guard best > 1e-12 else { return 1 }
        return min(max(quality / best, minimumRankWeight), 1)
    }

    /// Weight from hours still wanted: 1 with every hour left, 0.5 with none (a target close to done still
    /// counts, at half).
    public static func hoursLeft(share: Double) -> Double { 0.5 + 0.5 * min(max(share, 0), 1) }
}

public struct PlannerConfig: Sendable, Equatable {
    /// Slew, plate solve, focus and guiding settle: 10 minutes of zero value per target.
    public var switchSteps = 2
    /// A built plan's blocks last at least 60 minutes.
    public var minimumBlockSteps = 12
    /// Re-timing drops an entry for the night under 30 usable minutes.
    public var keepMinimumMinutes = 30.0
    /// 10 minutes lost when a block spans the target's transit (CEM26 meridian flip).
    public var flipSteps = 2
    public var meridianFlip = true
    public var maxTargets = 4
    public var beamWidth = 40

    public init(meridianFlip: Bool = true) {
        self.meridianFlip = meridianFlip
    }

    /// Setup (slew, plate solve, focus, guiding settle) and meridian flip minutes from Settings (audit F13),
    /// rounded to whole 5-minute steps.
    public init(meridianFlip: Bool, setupMinutes: Double, flipMinutes: Double) {
        self.meridianFlip = meridianFlip
        switchSteps = max(0, Int((setupMinutes / NightContext.stepMinutes).rounded()))
        flipSteps = max(0, Int((flipMinutes / NightContext.stepMinutes).rounded()))
    }

    var keepMinimumSteps: Int { Int((keepMinimumMinutes / NightContext.stepMinutes).rounded(.up)) }
}

/// A block of the night: steps [start, end), the first `switchSteps` of which are setup.
public struct PlanBlock: Sendable, Equatable {
    public var track: Int
    public var start: Int
    public var end: Int
    public var value: Double

    public var steps: Int { end - start }
}

/// A plan for one night: the ordered blocks and their summed value.
public struct PlanOption: Sendable, Equatable {
    public var order: [Int]
    public var blocks: [PlanBlock]
    public var value: Double
}

/// Why an entry has no block tonight.
public enum DropReason: String, Sendable, Equatable, Codable {
    case notUp, tooShort, goalMet
    /// The filter's Moon rule leaves it too little time (run planner, Phase B).
    case moon
    /// A plan that chooses its order each night gave the night to its other targets.
    case othersFirst
    /// A standby on a night whose hours the plan's other targets can use.
    case standby
    /// It could be shot by the newest forecast, but tonight's pick stands: changing it gains too little (`TonightPick`).
    case pickStands

    public var label: String {
        switch self {
        case .notUp: "Not usable tonight"
        case .tooShort: "Under 30 usable minutes tonight"
        case .goalMet: "Hours reached"
        case .moon: "Too much Moon for its filter"
        case .othersFirst: "The other targets have the night"
        case .standby: "Standby, not needed"
        case .pickStands: "Tonight's pick stands"
        }
    }

    /// The same for the plan page's "Tomorrow:" line, where "tonight" would be wrong (aesthetics audit F1).
    public var tomorrowLabel: String {
        switch self {
        case .notUp: "not usable"
        case .tooShort: "under 30 usable minutes"
        case .goalMet: "hours reached"
        case .moon: "too much Moon for its filter"
        case .othersFirst: "the other targets have the night"
        case .standby: "standby, not needed"
        case .pickStands: "that night's pick stands"
        }
    }
}

/// Spec, Plan my night: a dynamic program over the 5-minute grid. For a fixed order it finds the best
/// hand-off times in O(entries × steps); plans are built by a beam search over orders.
public enum Planner {
    /// Best hand-off times for `order` (indices into `tracks`); every entry gets a block of at least
    /// `minimumBlock` steps, in order, gaps allowed. Nil when the blocks don't fit.
    public static func time(order: [Int], tracks: [PlanTrack], minimumBlock: Int, config: PlannerConfig) -> PlanOption? {
        guard let steps = tracks.first?.value.count, !order.isEmpty, steps > 0 else { return nil }
        let sw = config.switchSteps
        let L = max(minimumBlock, sw + 1)
        guard order.count * L <= steps else { return nil }
        let negInf = -Double.infinity

        // bestUpTo[x]: best total with the previous blocks all ending at or before x (x in 0...steps).
        var bestUpTo = Array(repeating: 0.0, count: steps + 1)
        var bestUpToEnd = Array(repeating: -1, count: steps + 1)     // end of previous block achieving it
        var ends: [[Double]] = []          // E[j][b]
        var starts: [[Int]] = []           // chosen a for E[j][b]
        var prevArgs: [[Int]] = []         // bestUpToEnd of layer j-1, by x

        for (j, ti) in order.enumerated() {
            let v = tracks[ti].value
            var prefix = Array(repeating: 0.0, count: steps + 1)
            for t in 0..<steps { prefix[t + 1] = prefix[t] + v[t] }
            let tau = config.meridianFlip ? tracks[ti].transitStep : nil
            let flipLoss: Double = tau.map { t in
                (t..<min(t + config.flipSteps, steps)).reduce(0) { $0 + v[$1] }
            } ?? 0

            var e = Array(repeating: negInf, count: steps + 1)
            var chosen = Array(repeating: -1, count: steps + 1)
            var maxBefore = negInf, argBefore = -1     // starts a < τ (block spans transit if b > τ)
            var maxAfter = negInf, argAfter = -1       // starts a ≥ τ
            for b in L...steps {
                let a = b - L                          // newly allowed start
                let prev = j == 0 ? 0 : bestUpTo[a]
                if prev > negInf {
                    let f = prev - prefix[min(a + sw, steps)]
                    if let tau, a >= tau {
                        if f > maxAfter { maxAfter = f; argAfter = a }
                    } else if f > maxBefore {
                        maxBefore = f; argBefore = a
                    }
                }
                let lossBefore = (tau != nil && b > tau!) ? flipLoss : 0
                let candBefore = maxBefore - lossBefore
                if candBefore >= maxAfter, argBefore >= 0 {
                    e[b] = prefix[b] + candBefore; chosen[b] = argBefore
                } else if argAfter >= 0 {
                    e[b] = prefix[b] + maxAfter; chosen[b] = argAfter
                }
            }
            ends.append(e)
            starts.append(chosen)
            prevArgs.append(bestUpToEnd)
            // Next layer's bestUpTo from this layer's ends.
            var running = negInf, arg = -1
            for x in 0...steps {
                if e[x] > running { running = e[x]; arg = x }
                bestUpTo[x] = running
                bestUpToEnd[x] = arg
            }
        }

        // Reconstruct from the best end of the last block.
        guard let lastEnds = ends.last, let total = lastEnds.max(), total > negInf,
              var b = lastEnds.firstIndex(of: total) else { return nil }
        var blocks: [PlanBlock] = []
        for j in stride(from: order.count - 1, through: 0, by: -1) {
            let a = starts[j][b]
            guard a >= 0 else { return nil }
            let ti = order[j]
            let v = tracks[ti].value
            var value = 0.0
            for t in min(a + sw, b)..<b { value += v[t] }
            if config.meridianFlip, let tau = tracks[ti].transitStep, a < tau, tau < b {
                value -= (tau..<min(tau + config.flipSteps, steps)).reduce(0) { $0 + v[$1] }
            }
            blocks.append(PlanBlock(track: ti, start: a, end: b, value: value))
            if j > 0 {
                let prevEnd = prevArgs[j][a]
                guard prevEnd >= 0 else { return nil }
                b = prevEnd
            }
        }
        blocks.reverse()
        return PlanOption(order: order, blocks: blocks, value: total)
    }

    /// A step counts as usable for showing a block when its cloud weight is at least this: cloud about 35% or less.
    public static let shownUsable = 0.5

    /// Blocks trimmed to their usable steps for showing: a block that starts or ends in cloud, rain or below
    /// the horizon starts at its first usable step and ends after its last. Low is not trimmed: down to the site's own horizon
    /// limit an hour counts, as it does in "Sky allows at most" and on the nights past the forecast (Jake, 2026-12-16: the best plan put a
    /// target in a rainy hour because the hand-off math puts no cost on idle cloudy steps). Blocks without
    /// any usable step stay as they are.
    public static func trimmed(_ option: PlanOption, tracks: [PlanTrack]) -> PlanOption {
        var o = option
        o.blocks = option.blocks.map { b in
            let t = tracks[b.track]
            func shown(_ i: Int) -> Bool { t.usable[i] > 0 && t.usable[i] >= shownUsable * t.up[i] }
            guard let first = (b.start..<b.end).first(where: shown), let last = (b.start..<b.end).last(where: shown) else { return b }
            var out = b
            out.start = first
            out.end = last + 1
            return out
        }
        return o
    }

    /// Steps at least one of these targets can use, leaving out targets with too little time to be shot at all.
    static func usedSteps(_ tracks: [PlanTrack], config: PlannerConfig) -> [Bool] {
        let able = tracks.filter { $0.usableMinutes >= config.keepMinimumMinutes }
        return (0..<(tracks.first?.usable.count ?? 0)).map { i in able.contains { $0.usable[i] > 0 } }
    }

    /// The best block for one target inside the free steps, setup included; nil when no free stretch holds one.
    static func fill(_ track: PlanTrack, free: [Bool], config: PlannerConfig) -> PlanBlock? {
        var best: PlanBlock?
        var i = 0
        while i < free.count {
            guard free[i] else { i += 1; continue }
            var end = i
            while end < free.count, free[end] { end += 1 }
            let part = track.sliced(from: i).prefix(end - i)
            if var b = retime(order: [0], tracks: [part], config: config).option?.blocks.first, b.value > (best?.value ?? 0) {
                b.start += i
                b.end += i
                best = b
            }
            i = end
        }
        return best
    }

    /// Usable minutes inside a block after the setup steps.
    public static func usableMinutes(_ block: PlanBlock, tracks: [PlanTrack], config: PlannerConfig) -> Double {
        let u = tracks[block.track].usable
        let from = min(block.start + config.switchSteps, block.end)
        return (from..<block.end).reduce(0) { $0 + u[$1] } * NightContext.stepMinutes
    }

    /// Spec, Keeping a plan: keep the order, re-optimise only the hand-off times, and drop an entry for
    /// the night when it gets under 30 usable minutes. Returns the kept blocks and the dropped entries.
    public static func retime(order: [Int], tracks: [PlanTrack], config: PlannerConfig)
        -> (option: PlanOption?, dropped: [(track: Int, reason: DropReason)]) {
        var keep = order
        var dropped: [(track: Int, reason: DropReason)] = []
        // Entries that can't reach the minimum even alone are out first.
        for ti in order where tracks[ti].usableMinutes < config.keepMinimumMinutes {
            keep.removeAll { $0 == ti }
            dropped.append((ti, tracks[ti].isRuledOutByMoon(minimumMinutes: config.keepMinimumMinutes) ? .moon : .notUp))
        }
        let minimumBlock = config.keepMinimumSteps + config.switchSteps
        while !keep.isEmpty {
            guard let option = time(order: keep, tracks: tracks, minimumBlock: minimumBlock, config: config) else {
                // Doesn't fit: drop the entry with the least usable time tonight.
                let worst = keep.min { tracks[$0].usableMinutes < tracks[$1].usableMinutes }!
                keep.removeAll { $0 == worst }
                dropped.append((worst, .tooShort))
                continue
            }
            let short = option.blocks.filter { usableMinutes($0, tracks: tracks, config: config) < config.keepMinimumMinutes - 1e-9 }
            if short.isEmpty {
                return (trimmed(option, tracks: tracks), dropped.sorted { order.firstIndex(of: $0.track)! < order.firstIndex(of: $1.track)! })
            }
            // Drop the shortest one and re-time the rest.
            let worst = short.min { usableMinutes($0, tracks: tracks, config: config) < usableMinutes($1, tracks: tracks, config: config) }!
            keep.removeAll { $0 == worst.track }
            dropped.append((worst.track, .tooShort))
        }
        return (nil, dropped.sorted { order.firstIndex(of: $0.track)! < order.firstIndex(of: $1.track)! })
    }

    /// The best plan and up to two alternatives with different first targets (spec, Building a plan).
    public static func build(tracks: [PlanTrack], config: PlannerConfig) -> [PlanOption] {
        let n = tracks.count
        guard n > 0 else { return [] }
        var pool: [PlanOption] = []
        var frontier: [PlanOption] = []
        for i in 0..<n where tracks[i].usableMinutes >= Double(config.minimumBlockSteps) * NightContext.stepMinutes / 2 {
            if let o = time(order: [i], tracks: tracks, minimumBlock: config.minimumBlockSteps, config: config) {
                frontier.append(o)
            }
        }
        pool += frontier
        let viable = Set(frontier.map { $0.order[0] })
        for _ in 1..<config.maxTargets {
            frontier.sort(by: better)
            var next: [PlanOption] = []
            for base in frontier.prefix(config.beamWidth) {
                for i in viable where !base.order.contains(i) {
                    if let o = time(order: base.order + [i], tracks: tracks, minimumBlock: config.minimumBlockSteps,
                                    config: config), o.value > base.value + 1e-9 {
                        next.append(o)
                    }
                }
            }
            if next.isEmpty { break }
            pool += next
            frontier = next
        }
        pool.sort(by: better)
        var out: [PlanOption] = []
        var firsts: Set<Int> = []
        for o in pool where !firsts.contains(o.order[0]) {
            out.append(trimmed(o, tracks: tracks))
            firsts.insert(o.order[0])
            if out.count == 3 { break }
        }
        return out
    }

    /// Higher value first; on a tie, fewer targets.
    static func better(_ a: PlanOption, _ b: PlanOption) -> Bool {
        if abs(a.value - b.value) > 1e-9 { return a.value > b.value }
        return a.order.count < b.order.count
    }
}
