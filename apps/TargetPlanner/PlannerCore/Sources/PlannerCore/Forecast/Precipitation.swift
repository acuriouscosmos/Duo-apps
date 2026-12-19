import Foundation

/// Hourly precipitation from the National Weather Service (Jake, 2026-12-16: a genuine rain warning;
/// Astrospheric has no precipitation variable). The NWS is the app's only network source besides Astrospheric.
public struct PrecipForecast: Codable, Sendable, Equatable {
    public struct Hour: Codable, Sendable, Equatable {
        public var start: Date
        /// Probability of precipitation, percent.
        public var chance: Double?
        /// Liquid-equivalent amount in this hour, millimetres (the NWS interval amount spread evenly).
        public var amountMM: Double?
        /// What falls, in words ("rain", "rain showers", "snow", "thunderstorms"); nil when the NWS names nothing.
        public var kind: String?
        /// Audit F11 (package 8): sky cover in percent, the second opinion on Astrospheric's cloud.
        public var skyCover: Double?
        /// Sustained wind and gusts, metres per second.
        public var windSpeed: Double?
        public var gust: Double?
        /// Fog in this hour, in the NWS's words ("patchy fog", "areas of freezing fog", "fog likely"); nil for none.
        public var fog: String?

        public init(start: Date, chance: Double?, amountMM: Double?, kind: String?, skyCover: Double? = nil,
                    windSpeed: Double? = nil, gust: Double? = nil, fog: String? = nil) {
            self.start = start
            self.chance = chance
            self.amountMM = amountMM
            self.kind = kind
            self.skyCover = skyCover
            self.windSpeed = windSpeed
            self.gust = gust
            self.fog = fog
        }
    }

    public var fetchedAt: Date
    public var hours: [Hour]

    public init(fetchedAt: Date, hours: [Hour]) {
        self.fetchedAt = fetchedAt
        self.hours = hours
    }

    /// The hour containing `date`.
    public func hour(at date: Date) -> Hour? {
        hours.last { $0.start <= date && date < $0.start.addingTimeInterval(3600) }
    }
}

public enum PrecipError: Error, Equatable, CustomStringConvertible {
    case outsideCoverage
    case status(Int)
    case decoding(String)
    case network(String)

    public var description: String {
        switch self {
        case .outsideCoverage: "The National Weather Service has no forecast for this site (it covers the United States only)."
        case .status(let c): "National Weather Service error (\(c))."
        case .decoding(let m): "Couldn't read the National Weather Service forecast: \(m)"
        case .network(let m): "Network error: \(m)"
        }
    }
}

/// api.weather.gov: /points/{lat},{lon} gives the forecast grid, whose gridpoint data has hourly-or-coarser
/// intervals ("2026-12-16T21:00:00+00:00/PT3H") for probabilityOfPrecipitation, quantitativePrecipitation and
/// weather. Free, no key; the NWS asks for a User-Agent that identifies the app.
public struct NWSClient: Sendable {
    public static let userAgent = "TargetPlanner (personal iPhone app; github.com/acuriouscosmos/Duo-apps)"
    public let transport: any HTTPTransport

    public init(transport: any HTTPTransport = URLSessionTransport()) {
        self.transport = transport
    }

    public static func pointsURL(_ o: Observer) -> URL {
        URL(string: String(format: "https://api.weather.gov/points/%.4f,%.4f", o.latitude, o.longitude))!
    }

    private func get(_ url: URL) async throws(PrecipError) -> Data {
        var request = URLRequest(url: url, timeoutInterval: 30)
        request.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("application/geo+json", forHTTPHeaderField: "Accept")
        let result: (Data, HTTPURLResponse)
        do { result = try await transport.send(request) } catch { throw .network(error.localizedDescription) }
        switch result.1.statusCode {
        case 200: return result.0
        case 404: throw .outsideCoverage
        default: throw .status(result.1.statusCode)
        }
    }

    /// The gridpoint URL for a site (look it up once per site; it doesn't change).
    public func gridURL(for observer: Observer) async throws(PrecipError) -> URL {
        try NWSDecoder.gridURL(fromPoints: try await get(Self.pointsURL(observer)))
    }

    public func forecast(grid: URL, now: Date = .now) async throws(PrecipError) -> PrecipForecast {
        try NWSDecoder.forecast(fromGrid: try await get(grid), fetchedAt: now)
    }
}

public enum NWSDecoder {
    public static func gridURL(fromPoints data: Data) throws(PrecipError) -> URL {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let props = root["properties"] as? [String: Any],
              let s = props["forecastGridData"] as? String, let url = URL(string: s) else {
            throw .decoding("no forecastGridData in the points response")
        }
        return url
    }

    /// "2026-12-16T21:00:00+00:00/PT3H" → (start, seconds). Durations use days, hours and minutes.
    public static func interval(_ s: String) -> (start: Date, seconds: TimeInterval)? {
        let parts = s.split(separator: "/", maxSplits: 1).map(String.init)
        guard parts.count == 2, let start = ISO8601DateFormatter().date(from: parts[0]),
              let seconds = duration(parts[1]), seconds > 0 else { return nil }
        return (start, seconds)
    }

    /// ISO 8601 duration with days, hours, minutes ("P1DT6H", "PT1H", "PT30M").
    static func duration(_ s: String) -> TimeInterval? {
        guard s.hasPrefix("P") else { return nil }
        var total = 0.0, number = "", inTime = false
        for ch in s.dropFirst() {
            if ch == "T" { inTime = true; continue }
            if ch.isNumber || ch == "." { number.append(ch); continue }
            guard let n = Double(number) else { return nil }
            number = ""
            switch (ch, inTime) {
            case ("D", false): total += n * 86_400
            case ("W", false): total += n * 604_800
            case ("H", true): total += n * 3600
            case ("M", true): total += n * 60
            case ("S", true): total += n
            default: return nil
            }
        }
        return number.isEmpty ? total : nil
    }

    /// Hourly values from one gridpoint layer: each interval's value on every hour it covers
    /// (`spread` divides it evenly, for amounts).
    static func hourly(_ layer: [String: Any]?, spread: Bool) -> [Date: Double] {
        var out: [Date: Double] = [:]
        for v in (layer?["values"] as? [[String: Any]]) ?? [] {
            guard let vt = v["validTime"] as? String, let iv = interval(vt),
                  let value = (v["value"] as? NSNumber)?.doubleValue else { continue }
            let n = max(1, Int((iv.seconds / 3600).rounded()))
            for k in 0..<n { out[iv.start.addingTimeInterval(Double(k) * 3600)] = spread ? value / Double(n) : value }
        }
        return out
    }

    /// The NWS "weather" layer: the first named precipitation type per hour, in words.
    static func weatherKinds(_ layer: [String: Any]?) -> [Date: String] {
        var out: [Date: String] = [:]
        for v in (layer?["values"] as? [[String: Any]]) ?? [] {
            guard let vt = v["validTime"] as? String, let iv = interval(vt),
                  let items = v["value"] as? [[String: Any]] else { continue }
            let kind = items.compactMap { $0["weather"] as? String }.first { Self.precipitationTypes.contains($0) }
            guard let kind else { continue }
            let n = max(1, Int((iv.seconds / 3600).rounded()))
            for k in 0..<n { out[iv.start.addingTimeInterval(Double(k) * 3600)] = kind.replacingOccurrences(of: "_", with: " ") }
        }
        return out
    }

    /// Fog in the NWS "weather" layer, worded with its coverage ("patchy fog", "fog likely").
    static func fogHours(_ layer: [String: Any]?) -> [Date: String] {
        var out: [Date: String] = [:]
        for v in (layer?["values"] as? [[String: Any]]) ?? [] {
            guard let vt = v["validTime"] as? String, let iv = interval(vt),
                  let items = v["value"] as? [[String: Any]],
                  let item = items.first(where: { ($0["weather"] as? String).map(fogTypes.contains) ?? false }),
                  let kind = item["weather"] as? String else { continue }
            let words = fogWords(kind: kind, coverage: item["coverage"] as? String)
            let n = max(1, Int((iv.seconds / 3600).rounded()))
            for k in 0..<n { out[iv.start.addingTimeInterval(Double(k) * 3600)] = words }
        }
        return out
    }

    static let fogTypes: Set<String> = ["fog", "freezing_fog"]

    /// NWS coverage words for fog: patchy, areas (of), widespread, or the probability words chance / likely.
    static func fogWords(kind: String, coverage: String?) -> String {
        let name = kind.replacingOccurrences(of: "_", with: " ")
        switch coverage {
        case "patchy": return "patchy \(name)"
        case "areas": return "areas of \(name)"
        case "widespread": return "widespread \(name)"
        case "slight_chance": return "\(name) slightly possible"
        case "chance": return "\(name) possible"
        case "likely": return "\(name) likely"
        case "definite": return name
        default: return name
        }
    }

    /// A speed layer in metres per second (the NWS gives km/h, "wmoUnit:km_h-1").
    static func speeds(_ layer: [String: Any]?) -> [Date: Double] {
        let values = hourly(layer, spread: false)
        let unit = (layer?["uom"] as? String) ?? "wmoUnit:km_h-1"
        if unit.hasSuffix("m_s-1") { return values }
        if unit.hasSuffix("kt") { return values.mapValues { $0 * 0.514444 } }
        return values.mapValues { $0 / 3.6 }
    }

    static let precipitationTypes: Set<String> = [
        "rain", "rain_showers", "drizzle", "thunderstorms", "snow", "snow_showers", "freezing_rain",
        "freezing_drizzle", "sleet", "hail", "flurries",
    ]

    public static func forecast(fromGrid data: Data, fetchedAt: Date) throws(PrecipError) -> PrecipForecast {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let props = root["properties"] as? [String: Any] else { throw .decoding("not a gridpoint response") }
        let chance = hourly(props["probabilityOfPrecipitation"] as? [String: Any], spread: false)
        var amount = hourly(props["quantitativePrecipitation"] as? [String: Any], spread: true)
        // Amounts in the NWS's own unit: millimetres ("wmoUnit:mm"); convert inches if it ever says so.
        if ((props["quantitativePrecipitation"] as? [String: Any])?["uom"] as? String)?.hasSuffix("in") == true {
            amount = amount.mapValues { $0 * 25.4 }
        }
        let kinds = weatherKinds(props["weather"] as? [String: Any])
        guard !chance.isEmpty else { throw .decoding("no probabilityOfPrecipitation values") }
        // Audit F11: sky cover, wind, gusts and fog from the same grid file (no extra request).
        let cover = hourly(props["skyCover"] as? [String: Any], spread: false)
        let wind = speeds(props["windSpeed"] as? [String: Any])
        let gust = speeds(props["windGust"] as? [String: Any])
        let fog = fogHours(props["weather"] as? [String: Any])
        let starts = Set(chance.keys).union(amount.keys).union(cover.keys).sorted()
        return PrecipForecast(fetchedAt: fetchedAt, hours: starts.map {
            PrecipForecast.Hour(start: $0, chance: chance[$0], amountMM: amount[$0], kind: kinds[$0], skyCover: cover[$0],
                                windSpeed: wind[$0], gust: gust[$0], fog: fog[$0])
        })
    }
}

public enum RainLevel: Int, Codable, Sendable, Comparable {
    case possible = 1, likely = 2

    public static func < (a: RainLevel, b: RainLevel) -> Bool { a.rawValue < b.rawValue }
}

/// The first run of hours in the night with a real chance of precipitation.
public struct RainAlert: Codable, Sendable, Equatable {
    public var level: RainLevel
    public var from: Date
    /// End of the run; nil when it lasts until sunrise.
    public var until: Date?
    /// Highest chance in the run, percent.
    public var chance: Int
    /// "rain", "snow", "thunderstorms"…, from the NWS; nil means unnamed precipitation.
    public var kind: String?

    public init(level: RainLevel, from: Date, until: Date?, chance: Int, kind: String?) {
        self.level = level
        self.from = from
        self.until = until
        self.chance = chance
        self.kind = kind
    }
}

public enum Rain {
    /// NWS wording: 30–50% is a chance, 60% or more is likely.
    public static let possibleChance = 30.0, likelyChance = 60.0

    /// The first run of hours between `from` and `to` (sunset to sunrise) whose chance reaches 30%.
    public static func alert(_ p: PrecipForecast?, from: Date, to: Date) -> RainAlert? {
        guard let p else { return nil }
        let night = p.hours.filter { $0.start.addingTimeInterval(3600) > from && $0.start < to }
        guard let first = night.firstIndex(where: { ($0.chance ?? 0) >= possibleChance }) else { return nil }
        var last = first
        while last + 1 < night.count, (night[last + 1].chance ?? 0) >= possibleChance { last += 1 }
        let run = night[first...last]
        let peak = run.compactMap(\.chance).max() ?? 0
        let end = night[last].start.addingTimeInterval(3600)
        return RainAlert(level: peak >= likelyChance ? .likely : .possible, from: max(night[first].start, from),
                         until: end >= to ? nil : end, chance: Int(peak.rounded()),
                         kind: run.compactMap(\.kind).first)
    }
}

/// Fog hours between sunset and sunrise (audit F11).
public enum Fog {
    /// The first run of hours with fog in the NWS weather layer.
    public static func alert(_ p: PrecipForecast?, from: Date, to: Date) -> FogAlert? {
        guard let p else { return nil }
        let night = p.hours.filter { $0.start.addingTimeInterval(3600) > from && $0.start < to }
        guard let first = night.firstIndex(where: { $0.fog != nil }) else { return nil }
        var last = first
        while last + 1 < night.count, night[last + 1].fog != nil { last += 1 }
        let end = night[last].start.addingTimeInterval(3600)
        return FogAlert(from: max(night[first].start, from), until: end >= to ? nil : end, words: night[first].fog!)
    }
}

/// Gusts from the NWS grid (audit F11).
public enum Gusts {
    /// The strongest gust in the window and its hour.
    public static func strongest(_ p: PrecipForecast?, from: Date, to: Date) -> (speed: Double, at: Date)? {
        guard let p else { return nil }
        let hours = p.hours.filter { $0.start.addingTimeInterval(3600) > from && $0.start < to && $0.gust != nil }
        guard let top = hours.max(by: { $0.gust! < $1.gust! }) else { return nil }
        return (top.gust!, max(top.start, from))
    }
}
