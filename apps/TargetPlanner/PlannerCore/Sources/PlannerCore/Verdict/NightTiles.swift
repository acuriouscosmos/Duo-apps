import Foundation

/// The three numbers on Tonight's verdict card (aesthetics audit E1): cloud, seeing and wind over the dark hours
/// the forecast covers. Display only; the verdict has its own rules.
public struct NightTiles: Sendable, Equatable {
    /// Mean cloud cover, percent.
    public var cloud: Double?
    /// Mean seeing on Astrospheric's scale (1 poor to 5 excellent), over the hours that have one.
    public var seeing: Double?
    /// Strongest sustained wind, metres per second.
    public var wind: Double?
    /// Forecast hours counted.
    public var hours: Int

    public init(cloud: Double? = nil, seeing: Double? = nil, wind: Double? = nil, hours: Int = 0) {
        self.cloud = cloud
        self.seeing = seeing
        self.wind = wind
        self.hours = hours
    }

    /// Every forecast hour that overlaps the dark window.
    public static func make(forecast f: Forecast, dark: TimeWindow) -> NightTiles {
        guard dark.end > dark.start else { return NightTiles() }
        let first = Int(floor(dark.start.timeIntervalSince(f.utcStart) / 3600))
        let last = Int(ceil(dark.end.timeIntervalSince(f.utcStart) / 3600)) - 1
        let lower = max(first, 0), upper = min(last, f.hourCount - 1)
        guard lower <= upper else { return NightTiles() }
        var cloud: [Double] = [], seeing: [Double] = [], wind: [Double] = []
        var hours = 0
        for h in lower...upper {
            guard f.date(ofHour: h) < dark.end, f.date(ofHour: h + 1) > dark.start else { continue }
            hours += 1
            if let c = f.value(.cloudCover, hour: h) { cloud.append(c) }
            if let s = f.seeing(hour: h) { seeing.append(s) }
            if let w = f.value(.windSpeed, hour: h) { wind.append(w) }
        }
        func mean(_ v: [Double]) -> Double? { v.isEmpty ? nil : v.reduce(0, +) / Double(v.count) }
        return NightTiles(cloud: mean(cloud), seeing: mean(seeing), wind: wind.max(), hours: hours)
    }

    /// "12%"
    public var cloudText: String? { cloud.map { "\(Int($0.rounded()))%" } }

    /// "Poor", "Below average", "Average", "Good", "Excellent".
    public var seeingText: String? {
        seeing.map { value in
            switch value {
            case ..<1.5: "Poor"
            case ..<2.5: "Below average"
            case ..<3.5: "Average"
            case ..<4.5: "Good"
            default: "Excellent"
            }
        }
    }

    /// "8 miles per hour"
    public var windText: String? { wind.map { "\(VerdictText.mph($0)) miles per hour" } }
}

/// The Moon's phase as one of eight names, for a glyph (aesthetics audit E1).
public enum MoonPhaseName: String, Sendable, CaseIterable {
    case new, waxingCrescent, firstQuarter, waxingGibbous, full, waningGibbous, lastQuarter, waningCrescent

    /// `illumination`: lit fraction, 0 to 1. `waxing`: the lit fraction is growing.
    public init(illumination: Double, waxing: Bool) {
        switch illumination {
        case ..<0.03: self = .new
        case ..<0.40: self = waxing ? .waxingCrescent : .waningCrescent
        case ..<0.60: self = waxing ? .firstQuarter : .lastQuarter
        case ..<0.97: self = waxing ? .waxingGibbous : .waningGibbous
        default: self = .full
        }
    }

    /// The phase at `date`: the lit fraction then, and whether it is larger six hours later.
    public init(at date: Date) {
        let now = Moon.illumination(AstroTime(date)).fraction
        let later = Moon.illumination(AstroTime(date.addingTimeInterval(6 * 3600))).fraction
        self.init(illumination: now, waxing: later >= now)
    }

    /// The SF Symbol that shows it.
    public var symbol: String {
        switch self {
        case .new: "moonphase.new.moon"
        case .waxingCrescent: "moonphase.waxing.crescent"
        case .firstQuarter: "moonphase.first.quarter"
        case .waxingGibbous: "moonphase.waxing.gibbous"
        case .full: "moonphase.full.moon"
        case .waningGibbous: "moonphase.waning.gibbous"
        case .lastQuarter: "moonphase.last.quarter"
        case .waningCrescent: "moonphase.waning.crescent"
        }
    }

    public var words: String {
        switch self {
        case .new: "New Moon"
        case .waxingCrescent: "Waxing crescent"
        case .firstQuarter: "First quarter"
        case .waxingGibbous: "Waxing gibbous"
        case .full: "Full Moon"
        case .waningGibbous: "Waning gibbous"
        case .lastQuarter: "Last quarter"
        case .waningCrescent: "Waning crescent"
        }
    }
}
