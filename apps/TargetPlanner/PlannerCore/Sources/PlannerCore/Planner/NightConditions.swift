import Foundation

/// What the sky was like while a logged night's hours were captured (feature audit FS5). A record only: it is
/// shown in the logbook and the CSV, and nothing ranks, plans or estimates from it.
public struct NightConditions: Codable, Sendable, Hashable {
    /// Start and end of the stretch described: the plan's block when there was one, else the target's time above
    /// the horizon profile inside the dark window.
    public var windowStart: Date?
    public var windowEnd: Date?
    /// The window is the plan's block for the target that night.
    public var fromPlanBlock: Bool
    /// Moon's lit fraction at the middle of the dark window, 0 to 1.
    public var moonIllumination: Double
    /// Share of the window with the Moon above the horizon, 0 to 1.
    public var moonUpFraction: Double
    /// Mean angle between the target and the Moon while the Moon was up in the window, degrees.
    public var moonSeparation: Double?
    /// The target's lowest and highest altitude in the window, degrees.
    public var altitudeLow: Double?
    public var altitudeHigh: Double?
    /// From the forecast kept on the night (nil when none was kept): the verdict for the rig, and means over the
    /// window of cloud cover (%), transparency (Astrospheric's scale, lower is better) and seeing (1 to 5).
    public var verdict: VerdictLevel?
    public var cloud: Double?
    public var transparency: Double?
    public var seeing: Double?

    public init(windowStart: Date? = nil, windowEnd: Date? = nil, fromPlanBlock: Bool = false,
                moonIllumination: Double, moonUpFraction: Double = 0, moonSeparation: Double? = nil,
                altitudeLow: Double? = nil, altitudeHigh: Double? = nil, verdict: VerdictLevel? = nil,
                cloud: Double? = nil, transparency: Double? = nil, seeing: Double? = nil) {
        self.windowStart = windowStart
        self.windowEnd = windowEnd
        self.fromPlanBlock = fromPlanBlock
        self.moonIllumination = moonIllumination
        self.moonUpFraction = moonUpFraction
        self.moonSeparation = moonSeparation
        self.altitudeLow = altitudeLow
        self.altitudeHigh = altitudeHigh
        self.verdict = verdict
        self.cloud = cloud
        self.transparency = transparency
        self.seeing = seeing
    }

    /// The conditions for one target on one night. `context` is the night at the site (astronomy is enough; a
    /// forecast in it is used when `sky` is nil), `track` the target's track on that night's steps, `block` the
    /// plan's block if the target had one, `sky` the forecast kept on the night, `rigID` picks the verdict.
    public static func make(context c: NightContext, track: PlanTrack, block: TimeWindow? = nil,
                            sky: NightSkyRecord? = nil, rigID: String? = nil) -> NightConditions {
        let n = min(c.steps.count, track.altitude.count)
        let step = NightContext.stepMinutes * 60
        var range: Range<Int>?
        var fromBlock = false
        if let block, n > 0 {
            let a = c.stepIndex(atOrAfter: block.start), b = c.stepIndex(atOrAfter: block.end)
            if a < min(b, n) {
                range = a..<min(b, n)
                fromBlock = true
            }
        }
        if range == nil, let first = (0..<n).first(where: { track.up[$0] > 0 }),
           let last = (0..<n).last(where: { track.up[$0] > 0 }) {
            range = first..<(last + 1)
        }
        var out = NightConditions(moonIllumination: c.moonIllumination)
        out.verdict = rigID.flatMap { sky?.verdicts[$0] }
        guard let range, !range.isEmpty else { return out }
        // Without a block, only the steps the target is above the horizon profile count.
        let used = fromBlock ? Array(range) : range.filter { track.up[$0] > 0 }
        guard !used.isEmpty else { return out }
        out.fromPlanBlock = fromBlock
        out.windowStart = c.steps[range.lowerBound]
        out.windowEnd = c.steps[range.upperBound - 1].addingTimeInterval(step)
        let alts = used.map { track.altitude[$0] }
        out.altitudeLow = alts.min()
        out.altitudeHigh = alts.max()
        let moonUp = used.filter { c.moonAlt[$0] > 0 }
        out.moonUpFraction = Double(moonUp.count) / Double(used.count)
        // The track carries the angle on the steps the Moon is up.
        let seps = moonUp.compactMap { track.moonSeparation[$0] }
        out.moonSeparation = seps.isEmpty ? nil : seps.reduce(0, +) / Double(seps.count)
        func mean(_ values: [Double?]) -> Double? {
            let v = values.compactMap { $0 }
            return v.isEmpty ? nil : v.reduce(0, +) / Double(v.count)
        }
        if let sky {
            let times = used.map { c.steps[$0] }
            out.cloud = mean(times.map { sky.value(sky.cloud, at: $0) })
            out.transparency = mean(times.map { sky.value(sky.transparency, at: $0) })
            out.seeing = mean(times.map { sky.value(sky.seeing, at: $0) })
        } else if c.hasForecast {
            out.cloud = mean(used.map { c.cloudCover[$0] })
            out.transparency = mean(used.map { c.transparency[$0] })
            out.seeing = mean(used.map { c.seeing[$0] })
        }
        return out
    }

    /// "Moon 43% lit, up 60% of the time, 71° away" (or "Moon 43% lit, down").
    public var moonText: String {
        let lit = String(format: "Moon %.0f%% lit", moonIllumination * 100)
        guard moonUpFraction > 0.005 else { return lit + ", down" }
        let up = moonUpFraction > 0.995 ? "up" : String(format: "up %.0f%% of the time", moonUpFraction * 100)
        return lit + ", " + up + (moonSeparation.map { String(format: ", %.0f° away", $0) } ?? "")
    }

    /// "Altitude 41° to 68°".
    public var altitudeText: String? {
        guard let lo = altitudeLow, let hi = altitudeHigh else { return nil }
        return String(format: "Altitude %.0f° to %.0f°", lo, hi)
    }

    /// "Forecast GO, cloud 8%, transparency 12, seeing 3.4"; nil when no forecast was kept.
    public var forecastText: String? {
        var parts: [String] = []
        if let verdict { parts.append("Forecast \(verdict.rawValue)") }
        if let cloud { parts.append(String(format: "cloud %.0f%%", cloud)) }
        if let transparency { parts.append(String(format: "transparency %.0f", transparency)) }
        if let seeing { parts.append(String(format: "seeing %.1f", seeing)) }
        return parts.isEmpty ? nil : parts.joined(separator: ", ")
    }
}

/// The forecast for one night as it stood on that night, kept so a log entered the next morning (or days later)
/// can still record it: the next forecast no longer covers last night (feature audit FS5).
public struct NightSkyRecord: Codable, Sendable, Equatable {
    /// Local noon of the date whose evening started the night.
    public var night: Date
    public var fetchedAt: Date?
    /// Time of the first value; values are one per `NightContext.stepMinutes`.
    public var start: Date
    public var cloud: [Double?]
    public var transparency: [Double?]
    public var seeing: [Double?]
    /// The verdict per rig id.
    public var verdicts: [String: VerdictLevel]
    /// The plan's block per target id on that night.
    public var blocks: [String: TimeWindow]

    public init(night: Date, context c: NightContext, fetchedAt: Date?, verdicts: [String: VerdictLevel],
                blocks: [String: TimeWindow]) {
        self.night = night
        self.fetchedAt = fetchedAt
        start = c.steps.first ?? night
        cloud = c.cloudCover
        transparency = c.transparency
        seeing = c.seeing
        self.verdicts = verdicts
        self.blocks = blocks
    }

    /// Steps with a forecast value.
    public var covered: Int { cloud.reduce(0) { $0 + ($1 == nil ? 0 : 1) } }

    func value(_ series: [Double?], at date: Date) -> Double? {
        let i = Int((date.timeIntervalSince(start) / (NightContext.stepMinutes * 60)).rounded())
        return i >= 0 && i < series.count ? series[i] : nil
    }

    /// This record laid over an earlier one for the same night. The forecast with more of the night covered is
    /// kept (the same cover: the newer one), so a morning refresh that no longer reaches last night changes
    /// nothing. Blocks and verdicts add to the earlier ones.
    public func merged(over old: NightSkyRecord?) -> NightSkyRecord {
        guard let old else { return self }
        var out = covered >= old.covered && covered > 0 ? self : old
        out.blocks = old.blocks.merging(blocks) { _, new in new }
        out.verdicts = covered >= old.covered && covered > 0 ? old.verdicts.merging(verdicts) { _, new in new } : old.verdicts
        return out
    }
}
