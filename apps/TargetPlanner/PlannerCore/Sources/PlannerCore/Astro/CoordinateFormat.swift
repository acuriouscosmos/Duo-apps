import Foundation

/// RA/Dec text for the target page and the copy buttons (typed into the ASIAIR by hand).
public enum CoordinateFormat {
    /// "20h 12m 07.0s"
    public static func ra(_ degrees: Double) -> String {
        let tenths = Int((AstroMath.norm360(degrees) / 15 * 36_000).rounded()) % (24 * 36_000)
        let h = tenths / 36_000, m = (tenths / 600) % 60, s = Double(tenths % 600) / 10
        return String(format: "%02dh %02dm %04.1fs", h, m, s)
    }

    /// "+38° 21′ 18″"
    public static func dec(_ degrees: Double) -> String {
        let sign = degrees < 0 ? "−" : "+"
        let secs = Int((abs(degrees) * 3600).rounded())
        return sign + String(format: "%02d° %02d′ %02d″", secs / 3600, (secs / 60) % 60, secs % 60)
    }

    /// J2000 or JNow (equinox of `date`) for a catalog target.
    public static func position(of target: Target, jnow: Bool, at date: Date = .now) -> Equatorial {
        position(Equatorial(ra: target.raDeg, dec: target.decDeg), jnow: jnow, at: date)
    }

    /// J2000 or JNow for any J2000 position (a framing centre or a mosaic panel on the map).
    public static func position(_ j2000: Equatorial, jnow: Bool, at date: Date = .now) -> Equatorial {
        jnow ? Precession.fromJ2000(j2000, to: AstroTime(date)) : j2000
    }
}

extension Duration {
    public var seconds: Double {
        Double(components.seconds) + Double(components.attoseconds) * 1e-18
    }
}

extension NightTracks {
    /// Builds the night's tracks and reports how long it took.
    /// `from`: "From now" (audit F1), nil for the whole night.
    public static func timed(site: Site, day: Date, limit: DarknessLimit, forecast: Forecast?,
                             targets: [Target], from: Date? = nil) -> (tracks: NightTracks, seconds: Double) {
        let start = ContinuousClock.now
        let tracks = NightTracks(context: NightContext(site: site, day: day, limit: limit, forecast: forecast),
                                 targets: targets, from: from)
        return (tracks, (ContinuousClock.now - start).seconds)
    }

    /// Scores every target for a rig (hidden ones included, flagged) and reports how long it took.
    public func timedRanking(rig: Rig, flags: [String: TargetFlag], minimumWindowMinutes: Double,
                             estimatePenalty: Double = Scorer.estimatePenalty,
                             options: EstimateOptions = EstimateOptions()) -> (rows: [ScoredTarget], seconds: Double) {
        let start = ContinuousClock.now
        let rows = ranked(rig: rig, flags: flags, minimumWindowMinutes: minimumWindowMinutes, includeHidden: true,
                          estimatePenalty: estimatePenalty, options: options)
        return (rows, (ContinuousClock.now - start).seconds)
    }
}
