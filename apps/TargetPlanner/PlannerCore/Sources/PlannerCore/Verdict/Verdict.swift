import Foundation

/// Hour quality (spec, Hour classes). An hour takes the worst class any of its values gives.
public enum HourClass: Int, Codable, Sendable, Comparable {
    case bad = 0, fair = 1, good = 2

    public static func < (a: HourClass, b: HourClass) -> Bool { a.rawValue < b.rawValue }

    public var quality: Double {
        switch self {
        case .good: 1
        case .fair: 0.5
        case .bad: 0
        }
    }

    public var label: String {
        switch self {
        case .good: "Good"
        case .fair: "Fair"
        case .bad: "Bad"
        }
    }
}

public enum VerdictLevel: String, Codable, Sendable {
    case go = "GO", marginal = "MARGINAL", noGo = "NO-GO"
}

public struct TimeWindow: Codable, Sendable, Equatable {
    public var start: Date
    public var end: Date

    public init(start: Date, end: Date) {
        self.start = start
        self.end = end
    }

    public var hours: Double { end.timeIntervalSince(start) / 3600 }
}

public enum DewLevel: Int, Codable, Sendable, Comparable, CaseIterable {
    case watch = 1, warning = 2, frost = 3

    public static func < (a: DewLevel, b: DewLevel) -> Bool { a.rawValue < b.rawValue }
}

/// The first forecast hour that meets each dew level.
public struct DewAlert: Codable, Sendable, Equatable {
    public var level: DewLevel
    public var from: Date

    public init(level: DewLevel, from: Date) {
        self.level = level
        self.from = from
    }
}

public enum WindLevel: Int, Codable, Sendable {
    case caution = 1, noGo = 2
}

public struct WindAlert: Codable, Sendable, Equatable {
    public var level: WindLevel
    public var from: Date
    public var speed: Double          // m/s
    public var direction: Double?     // degrees, 0 = north (where the wind comes from)
    /// Strongest gust in the dark window from the National Weather Service, m/s (audit F11); nil without one.
    public var gust: Double?

    public init(level: WindLevel, from: Date, speed: Double, direction: Double?, gust: Double? = nil) {
        self.level = level
        self.from = from
        self.speed = speed
        self.direction = direction
        self.gust = gust
    }
}

/// Fog between sunset and sunrise from the National Weather Service (audit F11, package 8).
public struct FogAlert: Codable, Sendable, Equatable {
    public var from: Date
    /// End of the first run of fog hours; nil when it lasts until sunrise.
    public var until: Date?
    /// The NWS's words: "patchy fog", "fog likely", "areas of freezing fog".
    public var words: String

    public init(from: Date, until: Date?, words: String) {
        self.from = from
        self.until = until
        self.words = words
    }
}

/// Astrospheric's cloud against the National Weather Service's sky cover over the dark hours (audit F11): a second
/// opinion beside the verdict. It never changes the level.
public struct ForecastAgreement: Codable, Sendable, Equatable {
    /// The two call the same hours clear or cloudy (at the Fair cloud threshold) at least `agreeShare` of the time.
    public var agree: Bool
    /// Mean cloud over the hours compared, percent.
    public var astrospheric: Double
    public var weatherService: Double
    /// Hours compared and hours each calls clear.
    public var hours: Int
    public var astrosphericClear: Int
    public var weatherServiceClear: Int

    public static let agreeShare = 0.75

    public init(agree: Bool, astrospheric: Double, weatherService: Double, hours: Int, astrosphericClear: Int,
                weatherServiceClear: Int) {
        self.agree = agree
        self.astrospheric = astrospheric
        self.weatherService = weatherService
        self.hours = hours
        self.astrosphericClear = astrosphericClear
        self.weatherServiceClear = weatherServiceClear
    }
}

/// A clear spell in the dark window (Jake, 2026-12-16: say in words when the sky is clear).
public struct ClearSpell: Codable, Sendable, Equatable {
    public var window: TimeWindow
    /// Starts when darkness does.
    public var fromDark: Bool
    /// Lasts until darkness ends.
    public var untilDawn: Bool

    public init(window: TimeWindow, fromDark: Bool, untilDawn: Bool) {
        self.window = window
        self.fromDark = fromDark
        self.untilDawn = untilDawn
    }
}

/// One night's verdict for a rig (spec, Go/no-go, best window, dew and wind).
public struct NightVerdict: Codable, Sendable, Equatable {
    /// nil when no forecast covers the night (astronomy only).
    public var level: VerdictLevel?
    public var bestWindow: TimeWindow?
    /// Total Good hours in the dark window (lock-screen gauge, 0–8).
    public var goodHours: Double
    public var dew: [DewAlert]
    public var wind: WindAlert?
    public var forecastFetchedAt: Date?
    /// Class per hour of the dark window (hour start, class), for the conditions strip.
    public var hours: [HourMark]
    /// Clear spells in the dark window, in order; nil without a forecast (and in feeds written before this).
    public var clear: [ClearSpell]?
    /// Rain (or snow) between sunset and sunrise from the National Weather Service; nil when none is likely.
    public var rain: RainAlert?
    /// Audit F11: the National Weather Service's sky cover against Astrospheric's cloud; nil when either is missing.
    public var agreement: ForecastAgreement?
    /// Fog after sunset from the National Weather Service.
    public var fog: FogAlert?
    /// The forecast's first hour when it starts more than half an hour into the dark window with nothing kept from
    /// before it: the hours up to then are unknown, not cloudy. nil otherwise.
    public var forecastFrom: Date?

    public struct HourMark: Codable, Sendable, Equatable {
        public var start: Date
        public var hourClass: HourClass
        public var cloud: Double?

        public init(start: Date, hourClass: HourClass, cloud: Double?) {
            self.start = start
            self.hourClass = hourClass
            self.cloud = cloud
        }
    }

    public init(level: VerdictLevel?, bestWindow: TimeWindow?, goodHours: Double, dew: [DewAlert], wind: WindAlert?,
                forecastFetchedAt: Date?, hours: [HourMark], clear: [ClearSpell]? = nil, rain: RainAlert? = nil) {
        self.clear = clear
        self.rain = rain
        self.level = level
        self.bestWindow = bestWindow
        self.goodHours = goodHours
        self.dew = dew
        self.wind = wind
        self.forecastFetchedAt = forecastFetchedAt
        self.hours = hours
    }
}

public enum Verdict {
    /// Class of one hour from its forecast values. Missing values don't count against the hour.
    public static func classify(cloud: Double?, transparency: Double?, wind: Double?, rig: Rig,
                                thresholds t: Thresholds) -> HourClass {
        let limits = t.wind(for: rig)
        var c = HourClass.good
        if let cloud {
            c = min(c, cloud <= t.goodCloud ? .good : cloud <= t.fairCloud ? .fair : .bad)
        }
        if let transparency {
            c = min(c, transparency <= t.goodTransparency ? .good : transparency <= t.fairTransparency ? .fair : .bad)
        }
        if let wind {
            c = min(c, wind < limits.caution ? .good : wind < limits.noGo ? .fair : .bad)
        }
        return c
    }

    /// Longest run (in steps) of steps at or above `minimum`.
    static func longestRun(_ classes: [HourClass], atLeast minimum: HourClass) -> Int {
        var best = 0, run = 0
        for c in classes {
            run = c >= minimum ? run + 1 : 0
            best = max(best, run)
        }
        return best
    }

    /// GO, MARGINAL or NO-GO from per-step classes on a grid of `stepMinutes`.
    public static func level(_ classes: [HourClass], stepMinutes: Double, thresholds t: Thresholds) -> VerdictLevel {
        if Double(longestRun(classes, atLeast: .good)) * stepMinutes >= t.goRunMinutes - 1e-9 { return .go }
        if Double(longestRun(classes, atLeast: .fair)) * stepMinutes >= t.marginalRunMinutes - 1e-9 { return .marginal }
        return .noGo
    }

    /// The Good-or-Fair run with the highest summed quality, as step indices [start, end).
    static func bestRun(_ classes: [HourClass]) -> Range<Int>? {
        var best: (Range<Int>, Double)?
        var i = 0
        while i < classes.count {
            guard classes[i] >= .fair else { i += 1; continue }
            var j = i, sum = 0.0
            while j < classes.count, classes[j] >= .fair {
                sum += classes[j].quality
                j += 1
            }
            if best == nil || sum > best!.1 { best = (i..<j, sum) }
            i = j
        }
        return best?.0
    }

    /// Longest run of `true`, as step indices [start, end).
    static func longestTrueRun(_ flags: [Bool]) -> Range<Int>? {
        var best: Range<Int>?
        var i = 0
        while i < flags.count {
            guard flags[i] else { i += 1; continue }
            var j = i
            while j < flags.count, flags[j] { j += 1 }
            if best == nil || j - i > best!.count { best = i..<j }
            i = j
        }
        return best
    }

    /// Shortest clear spell worth naming, and the longest cloudy gap bridged inside one (in 5-minute steps).
    static let clearMinimumSteps = 6, clearGapSteps = 3

    /// Clear spells over the dark grid: cloud at or below the Good limit and no cloud-level transparency
    /// (Scorer.cloudTransparency). Steps past the forecast are not clear. Gaps of 15 minutes or less are
    /// bridged; spells under 30 minutes are dropped.
    public static func clearSpells(context c: NightContext, forecast f: Forecast, thresholds t: Thresholds) -> [ClearSpell] {
        let step = NightContext.stepMinutes * 60
        let flags: [Bool] = c.steps.map { date in
            guard f.hourIndex(for: date) != nil, let cloud = f.value(.cloudCover, at: date) else { return false }
            let tr = f.value(.transparency, at: date)
            return cloud <= t.goodCloud && (tr ?? 0) < Scorer.cloudTransparency
        }
        var runs: [Range<Int>] = []
        var i = 0
        while i < flags.count {
            guard flags[i] else { i += 1; continue }
            var j = i
            while j < flags.count, flags[j] { j += 1 }
            if let last = runs.last, i - last.upperBound <= clearGapSteps {
                runs[runs.count - 1] = last.lowerBound..<j
            } else {
                runs.append(i..<j)
            }
            i = j
        }
        return runs.filter { $0.count >= clearMinimumSteps }.map { r in
            ClearSpell(window: TimeWindow(start: c.steps[r.lowerBound],
                                          end: c.steps[r.upperBound - 1].addingTimeInterval(step)),
                       fromDark: r.lowerBound == 0, untilDawn: r.upperBound == c.steps.count)
        }
    }

    /// The forecast hour containing `date`, or hour 0 when the forecast starts later.
    static func startHour(_ f: Forecast, _ date: Date) -> Int? {
        if let h = f.hourIndex(for: date) { return h }
        if f.utcStart > date, f.hourCount > 0 { return 0 }
        return nil
    }

    /// Dew alerts from forecast hours between `from` and `to`: the first hour meeting each level.
    public static func dew(forecast f: Forecast, from: Date, to: Date, thresholds t: Thresholds) -> [DewAlert] {
        var firsts: [DewLevel: Date] = [:]
        guard var h = startHour(f, from) else { return [] }
        while h < f.hourCount, f.date(ofHour: h) < to {
            defer { h += 1 }
            guard let temp = f.value(.temperature, hour: h), let dewPoint = f.value(.dewPoint, hour: h) else { continue }
            let depression = temp - dewPoint            // kelvin difference = °C difference
            let date = f.date(ofHour: h)
            if depression <= t.dewWatch, firsts[.watch] == nil { firsts[.watch] = date }
            if depression <= t.dewWarning, firsts[.warning] == nil { firsts[.warning] = date }
            if depression <= t.dewWarning, temp <= 273.15, firsts[.frost] == nil { firsts[.frost] = date }
        }
        return DewLevel.allCases.compactMap { level in firsts[level].map { DewAlert(level: level, from: $0) } }
    }

    /// The first hour in the window that reaches the rig's caution level, with the worst level reached.
    public static func wind(forecast f: Forecast, from: Date, to: Date, rig: Rig, thresholds t: Thresholds) -> WindAlert? {
        let limits = t.wind(for: rig)
        var alert: WindAlert?
        guard var h = startHour(f, from) else { return nil }
        while h < f.hourCount, f.date(ofHour: h) < to {
            defer { h += 1 }
            guard let speed = f.value(.windSpeed, hour: h), speed >= limits.caution else { continue }
            let level: WindLevel = speed >= limits.noGo ? .noGo : .caution
            if alert == nil {
                alert = WindAlert(level: level, from: f.date(ofHour: h), speed: speed,
                                  direction: f.value(.windDirection, hour: h))
            } else if level == .noGo, alert!.level == .caution {
                alert!.level = .noGo
            }
        }
        return alert
    }

    /// The whole verdict for a night and rig.
    /// `precipitation` (National Weather Service) adds the rain warning; it doesn't change the level.
    public static func evaluate(context c: NightContext, forecast: Forecast?, rig: Rig, thresholds t: Thresholds,
                                fetchedAt: Date? = nil, precipitation: PrecipForecast? = nil) -> NightVerdict {
        var v = evaluateSky(context: c, forecast: forecast, rig: rig, thresholds: t, fetchedAt: fetchedAt)
        let nightStart = c.times.sunset ?? c.darkStart ?? c.steps.first ?? Date()
        let nightEnd = c.times.sunrise ?? c.darkEnd ?? c.steps.last ?? Date()
        v.rain = Rain.alert(precipitation, from: nightStart, to: nightEnd)
        // Audit F11: second opinion, gusts and fog from the same Weather Service grid.
        v.fog = Fog.alert(precipitation, from: nightStart, to: nightEnd)
        if let forecast, let darkStart = c.darkStart, let darkEnd = c.darkEnd {
            v.agreement = agreement(forecast: forecast, precipitation: precipitation, from: darkStart, to: darkEnd, thresholds: t)
            let limits = t.wind(for: rig)
            if let g = Gusts.strongest(precipitation, from: darkStart, to: darkEnd) {
                if v.wind != nil {
                    v.wind?.gust = g.speed
                } else if g.speed >= limits.noGo {
                    // Sustained wind is fine but gusts reach the rig's no-go speed: a caution, gusts named.
                    v.wind = WindAlert(level: .caution, from: g.at, speed: forecast.value(.windSpeed, at: g.at) ?? 0,
                                       direction: forecast.value(.windDirection, at: g.at), gust: g.speed)
                }
            }
        }
        return v
    }

    /// Hour by hour over the dark window, where both forecasts have a value: clear means cloud at or below the Fair
    /// threshold. Nil with fewer than two hours to compare.
    public static func agreement(forecast f: Forecast, precipitation p: PrecipForecast?, from: Date, to: Date,
                                 thresholds t: Thresholds) -> ForecastAgreement? {
        guard let p else { return nil }
        var pairs: [(Double, Double)] = []
        for h in p.hours where h.start >= from.addingTimeInterval(-1800) && h.start.addingTimeInterval(1800) <= to {
            guard let nws = h.skyCover, let astro = f.value(.cloudCover, at: h.start.addingTimeInterval(1800)) else { continue }
            pairs.append((astro, nws))
        }
        guard pairs.count >= 2 else { return nil }
        let limit = t.fairCloud
        let same = pairs.filter { ($0.0 <= limit) == ($0.1 <= limit) }.count
        let n = Double(pairs.count)
        return ForecastAgreement(agree: Double(same) / n >= ForecastAgreement.agreeShare - 1e-9,
                                 astrospheric: pairs.reduce(0) { $0 + $1.0 } / n,
                                 weatherService: pairs.reduce(0) { $0 + $1.1 } / n,
                                 hours: pairs.count,
                                 astrosphericClear: pairs.filter { $0.0 <= limit }.count,
                                 weatherServiceClear: pairs.filter { $0.1 <= limit }.count)
    }

    static func evaluateSky(context c: NightContext, forecast: Forecast?, rig: Rig, thresholds t: Thresholds,
                            fetchedAt: Date?) -> NightVerdict {
        let step = NightContext.stepMinutes
        let nightStart = c.times.sunset ?? c.darkStart ?? c.steps.first ?? Date()
        let nightEnd = c.times.sunrise ?? c.darkEnd ?? c.steps.last ?? Date()

        guard let f = forecast, c.forecastCoverage > 0 else {
            // Astronomy only: the best window is the dark window with the Moon set.
            let moonDown = c.moonAlt.map { $0 <= 0 }
            let window = longestTrueRun(moonDown).map { r in
                TimeWindow(start: c.steps[r.lowerBound],
                           end: c.steps[r.upperBound - 1].addingTimeInterval(step * 60))
            } ?? c.darkStart.flatMap { s in c.darkEnd.map { TimeWindow(start: s, end: $0) } }
            return NightVerdict(level: nil, bestWindow: window, goodHours: 0, dew: [], wind: nil,
                                forecastFetchedAt: fetchedAt, hours: [])
        }

        // Steps the forecast doesn't reach count as Bad: an unknown hour can't make a night GO. It can't make one
        // NO-GO either: see `forecastFrom` below for a forecast that starts in the middle of the night.
        let classes: [HourClass] = c.steps.map { date in
            guard f.hourIndex(for: date) != nil else { return .bad }
            return classify(cloud: f.value(.cloudCover, at: date), transparency: f.value(.transparency, at: date),
                            wind: f.value(.windSpeed, at: date), rig: rig, thresholds: t)
        }
        let window = bestRun(classes).map { r in
            TimeWindow(start: c.steps[r.lowerBound], end: c.steps[r.upperBound - 1].addingTimeInterval(step * 60))
        }
        let good = Double(classes.filter { $0 == .good }.count) * step / 60

        var marks: [NightVerdict.HourMark] = []
        // The hours of the dark window the forecast covers, also when it starts after dusk or ends before dawn.
        let covered = c.steps.compactMap { f.hourIndex(for: $0) }
        if var h = covered.first, let lastHour = covered.last {
            while h <= lastHour {
                let start = f.date(ofHour: h)
                let cls = classify(cloud: f.value(.cloudCover, hour: h), transparency: f.value(.transparency, hour: h),
                                   wind: f.value(.windSpeed, hour: h), rig: rig, thresholds: t)
                marks.append(.init(start: start, hourClass: cls, cloud: f.value(.cloudCover, hour: h)))
                h += 1
            }
        }

        var v = NightVerdict(level: level(classes, stepMinutes: step, thresholds: t), bestWindow: window,
                             goodHours: good,
                             dew: t.dewWarnings ? dew(forecast: f, from: nightStart, to: nightEnd, thresholds: t) : [],
                             wind: wind(forecast: f, from: c.darkStart ?? nightStart, to: c.darkEnd ?? nightEnd,
                                        rig: rig, thresholds: t),
                             forecastFetchedAt: fetchedAt, hours: marks,
                             clear: clearSpells(context: c, forecast: f, thresholds: t))
        let unknown = c.steps.prefix { $0 < f.utcStart }.count
        if unknown > clearMinimumSteps {
            v.forecastFrom = f.utcStart
            // A level the unknown hours could have raised is no verdict. GO stands: it rests on known hours.
            let ifClear = Array(repeating: HourClass.good, count: unknown) + classes.dropFirst(unknown)
            if level(ifClear, stepMinutes: step, thresholds: t) != v.level {
                v.level = nil
                v.bestWindow = nil
                v.goodHours = 0
                v.clear = nil
            }
        }
        return v
    }
}

/// Messages in full words (spec examples, with Jake's no-abbreviation rule: "west-northwest", "miles per hour").
public enum VerdictText {
    public static func compass(_ degrees: Double) -> String {
        let names = ["north", "north-northeast", "northeast", "east-northeast", "east", "east-southeast",
                     "southeast", "south-southeast", "south", "south-southwest", "southwest", "west-southwest",
                     "west", "west-northwest", "northwest", "north-northwest"]
        let i = Int((AstroMath.norm360(degrees) / 22.5).rounded()) % 16
        return names[i]
    }

    public static func mph(_ metresPerSecond: Double) -> Int { Int((metresPerSecond * 2.23694).rounded()) }

    public static func dew(_ alert: DewAlert, time: (Date) -> String) -> String {
        switch alert.level {
        case .watch: "Dew possible from \(time(alert.from)); heaters on"
        case .warning: "Dew likely from \(time(alert.from)); heaters high"
        case .frost: "Frost risk from \(time(alert.from))"
        }
    }

    /// "Clear all night", "Clear from 11:00 PM", "Clear until 1:30 AM", "Clear 11:00 PM to 3:00 AM",
    /// "Clear until 10:30 PM, then from 2:00 AM", "No clear spells after dark"; nil without a forecast.
    public static func clear(_ spells: [ClearSpell]?, time: (Date) -> String) -> String? {
        guard let spells else { return nil }
        if spells.isEmpty { return "No clear spells after dark" }
        func phrase(_ s: ClearSpell) -> String {
            switch (s.fromDark, s.untilDawn) {
            case (true, true): "all night"
            case (true, false): "until \(time(s.window.end))"
            case (false, true): "from \(time(s.window.start))"
            case (false, false): "\(time(s.window.start)) to \(time(s.window.end))"
            }
        }
        var parts = spells.prefix(2).map(phrase)
        if spells.count > 2 { parts.append("more later") }
        return "Clear " + parts.joined(separator: ", then ")
    }

    /// "Forecast starts at 4:00 AM; the hours before are unknown"; nil when it covers the evening.
    public static func partial(_ v: NightVerdict, time: (Date) -> String) -> String? {
        v.forecastFrom.map { "Forecast starts at \(time($0)); the hours before are unknown" }
    }

    /// "Rain likely from 11:00 PM to 3:00 AM (70% chance)", "Chance of snow from 2:00 AM (40%)".
    public static func rain(_ alert: RainAlert, time: (Date) -> String) -> String {
        let kind = alert.kind ?? "precipitation"
        let span = "from \(time(alert.from))" + (alert.until.map { " to \(time($0))" } ?? "")
        switch alert.level {
        case .likely: return "\(kind.prefix(1).uppercased() + kind.dropFirst()) likely \(span) (\(alert.chance)% chance)"
        case .possible: return "Chance of \(kind) \(span) (\(alert.chance)%)"
        }
    }

    public static func wind(_ alert: WindAlert, time: (Date) -> String) -> String {
        let from = alert.direction.map { "from the \(compass($0)) " } ?? ""
        let what = alert.level == .noGo ? "Wind too strong to image" : "Windy"
        let gusts = alert.gust.map { "; gusts to \(mph($0)) miles per hour" } ?? ""
        return "\(what): \(from)at \(mph(alert.speed)) miles per hour from \(time(alert.from))" + gusts
    }

    /// "Patchy fog from 2:00 AM", "Fog likely from 11:00 PM to 4:00 AM".
    public static func fog(_ alert: FogAlert, time: (Date) -> String) -> String {
        let words = alert.words.prefix(1).uppercased() + alert.words.dropFirst()
        return "\(words) from \(time(alert.from))" + (alert.until.map { " to \(time($0))" } ?? "")
    }

    /// "Forecasts agree: the Weather Service also has 12% cloud after dark", "Forecasts disagree: the Weather
    /// Service has 65% cloud after dark against Astrospheric's 10%".
    public static func agreement(_ a: ForecastAgreement) -> String {
        let nws = Int(a.weatherService.rounded()), astro = Int(a.astrospheric.rounded())
        return a.agree
            ? "Forecasts agree: the National Weather Service has \(nws)% sky cover after dark (Astrospheric \(astro)%)"
            : "Forecasts disagree: the National Weather Service has \(nws)% sky cover after dark against Astrospheric's \(astro)%"
    }
}
