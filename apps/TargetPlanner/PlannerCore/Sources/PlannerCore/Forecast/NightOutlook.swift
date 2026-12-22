import Foundation

/// What the National Weather Service's sky cover says about a night too far off for clock times (weather-aware runs,
/// Phase A; Jake, 2026-12-22). Three plain labels, because a far forecast hedges: against local airports over three years,
/// Likely nights held two clear hours in a row 97% of the time for tonight and 91% five nights ahead, Open ones 74% and
/// 57%, Unlikely ones 12% and 16%.
public struct NightOutlook: Sendable, Equatable {
    public enum Label: String, Sendable, CaseIterable {
        case likely, open, unlikely

        public var words: String {
            switch self {
            case .likely: "Likely"
            case .open: "Open"
            case .unlikely: "Unlikely"
            }
        }
    }

    /// Mean sky cover, in percent, up to which a night is Likely, and up to which it is Open.
    public static let likelyCover = 30, openCover = 70

    /// Mean sky cover over the dark hours, in whole percent: the label is read from the number shown.
    public let cover: Int

    public init(cover: Double) { self.cover = Int(min(max(cover, 0), 100).rounded()) }

    public var label: Label { cover <= Self.likelyCover ? .likely : cover <= Self.openCover ? .open : .unlikely }

    /// The outlook for a dark window; nil when any of its hours has no sky cover, so half a night is never labelled.
    public init?(_ precipitation: PrecipForecast?, dark: TimeWindow) {
        guard let precipitation, dark.end > dark.start else { return nil }
        var sum = 0.0, seconds = 0.0
        for h in precipitation.hours {
            // An hour counts by how much of it is dark.
            let part = min(h.start.addingTimeInterval(3600), dark.end).timeIntervalSince(max(h.start, dark.start))
            guard part > 0, let cover = h.skyCover else { continue }
            sum += cover * part
            seconds += part
        }
        guard seconds >= dark.end.timeIntervalSince(dark.start) - 60 else { return nil }
        self.init(cover: sum / seconds)
    }
}

/// The weather a run is laid out with, night by night from tonight: clock times where the Astrospheric forecast covers
/// the dark hours, a label from the National Weather Service after that, and nothing past the sixth night.
public struct RunWeather: Sendable {
    /// Nights the weather speaks for, tonight included. A forecast is better than typical weather to here (77, 76 and
    /// 73% of nights called right on the last three, 58% by guessing).
    public static let nights = 6

    enum Night: Sendable {
        case forecast(NightContext)
        case outlook(NightOutlook)
    }

    /// The first nights in order; ends at the first night neither source covers.
    let nights: [Night]

    /// `firstNight`: any time on the local date whose evening starts tonight.
    public init(site: Site, limit: DarknessLimit, firstNight: Date, forecast: Forecast?, precipitation: PrecipForecast?) {
        let noon = NightMath.noon(of: firstNight, timeZone: site.timeZone)
        var out: [Night] = []
        for k in 0..<Self.nights where out.count == k {
            let day = NightMath.noon(noon, addingNights: k, timeZone: site.timeZone)
            let c = NightContext(site: site, day: day, limit: limit, forecast: forecast, precipitation: precipitation)
            if let forecast, c.isCovered(by: forecast) {
                out.append(.forecast(c))
            } else if let start = c.darkStart, let end = c.darkEnd,
                      let outlook = NightOutlook(precipitation, dark: TimeWindow(start: start, end: end)) {
                out.append(.outlook(outlook))
            }
        }
        nights = out
    }
}

extension NightContext {
    /// The forecast has a cloud value for every dark step from its own start on. Hours before it starts are unknown,
    /// never cloudy, so a download made during the night still covers it.
    func isCovered(by forecast: Forecast) -> Bool {
        var covered = false
        for (date, cover) in zip(steps, cloudCover) where date >= forecast.utcStart {
            guard cover != nil else { return false }
            covered = true
        }
        return covered
    }

    /// Dark hours a plan may use whatever its targets do: no rain, no more cloud than `clearCloud` percent.
    func clearHours(clearCloud: Double?) -> Double {
        let clear = steps.indices.count { i in
            cloudWeight[i] > 0 && (clearCloud.map { limit in cloudCover[i].map { $0 <= limit } ?? true } ?? true)
        }
        return Double(clear) * Self.stepMinutes / 60
    }
}
