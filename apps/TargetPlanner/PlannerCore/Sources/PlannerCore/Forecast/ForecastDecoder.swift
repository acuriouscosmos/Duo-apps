import Foundation

public enum ForecastDecodingError: Error, Equatable, CustomStringConvertible {
    case notJSONObject
    case apiError(String)
    case noHourlyForecast
    case missingStartTime
    case unreadableStartTime(String)

    public var description: String {
        switch self {
        case .notJSONObject: "The response is not a JSON object."
        case .apiError(let m): "Astrospheric: \(m)"
        case .noHourlyForecast: "The response has no HourlyForecast entries."
        case .missingStartTime: "The forecast has no UTCForecastHour."
        case .unreadableStartTime(let s): "UTCForecastHour \"\(s)\" is not a date the app can read."
        }
    }
}

/// Decoder for the Astrospheric v2 GetForecastData response
/// (https://www.astrospheric.com/DynamicContent/api_info_v2). The documented shape is one array per
/// variable at the top level (null if not requested), each entry `{Value: {ActualValue, ValueColor},
/// HourOffset, UTCForecastHour}`. A third-party client parses `HourlyForecast: [{UTCForecastHour,
/// Cloud: {ActualValue}, …}]` instead, so both are accepted; the real response decides which stays.
public enum ForecastDecoder {
    public static func decode(_ data: Data) throws -> Forecast {
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw ForecastDecodingError.notJSONObject
        }
        var forecast: Forecast
        if let hours = lookup(root, "HourlyForecast") as? [Any], !hours.isEmpty {
            forecast = try decodeHourly(hours)
        } else if let arrays = try decodeArrays(root) {
            forecast = arrays
        } else {
            if let message = errorMessage(data) { throw ForecastDecodingError.apiError(message) }
            throw ForecastDecodingError.noHourlyForecast
        }
        forecast.modelTime = lookup(root, "ModelTime").map { "\($0)" }
        forecast.creditCost = int(lookup(root, "APICreditCostOfCall"))
        forecast.creditsRemaining = int(lookup(root, "APICreditsRemainingToday") ?? lookup(root, "APICreditsRemaining"))
        return forecast
    }

    /// Documented layout: one array per variable, ordered by HourOffset (gaps become nil).
    static func decodeArrays(_ root: [String: Any]) throws -> Forecast? {
        var start: Date?
        var series: [String: [Int: (Double?, String?)]] = [:]
        for field in ForecastField.allCases {
            guard let array = lookup(root, field.rawValue) as? [Any] else { continue }
            for (index, element) in array.enumerated() {
                guard let entry = element as? [String: Any] else { continue }
                let offset = int(lookup(entry, "HourOffset")) ?? index
                guard offset >= 0, offset < 400 else { continue }
                if start == nil, let raw = lookup(entry, "UTCForecastHour") {
                    guard let date = parseDate("\(raw)") else { throw ForecastDecodingError.unreadableStartTime("\(raw)") }
                    start = date.addingTimeInterval(-Double(offset) * 3600)
                }
                series[field.rawValue, default: [:]][offset] = cell(lookup(entry, "Value") ?? entry)
            }
        }
        guard !series.isEmpty else { return nil }
        if start == nil, let raw = lookup(root, "HourForecastTime") ?? lookup(root, "UTCStartTime") {
            start = parseDate("\(raw)")
        }
        guard let start else { throw ForecastDecodingError.missingStartTime }
        var forecast = Forecast(utcStart: start)
        for (name, byOffset) in series {
            let count = (byOffset.keys.max() ?? -1) + 1
            forecast.series[name] = (0..<count).map { byOffset[$0]?.0 ?? nil }
            forecast.colors[name] = (0..<count).map { byOffset[$0]?.1 ?? nil }
        }
        return forecast
    }

    /// Third-party layout: one entry per hour holding every variable. Keeps the contiguous hourly
    /// part (that client saw hourly steps, then 3-hourly).
    static func decodeHourly(_ hours: [Any]) throws -> Forecast {
        guard let first = hours.first as? [String: Any], let startRaw = lookup(first, "UTCForecastHour") else {
            throw ForecastDecodingError.missingStartTime
        }
        let startString = "\(startRaw)"
        guard let start = parseDate(startString) else { throw ForecastDecodingError.unreadableStartTime(startString) }
        var forecast = Forecast(utcStart: start)
        var values: [String: [Double?]] = [:]
        var colors: [String: [String?]] = [:]
        for (index, element) in hours.enumerated() {
            guard let hour = element as? [String: Any],
                  let raw = lookup(hour, "UTCForecastHour"), let date = parseDate("\(raw)"),
                  abs(date.timeIntervalSince(start) - Double(index) * 3600) < 60 else { break }
            for field in ForecastField.allCases {
                let (value, color) = cell(lookup(hour, field.rawValue))
                values[field.rawValue, default: []].append(value)
                colors[field.rawValue, default: []].append(color)
            }
        }
        for field in ForecastField.allCases {
            guard let v = values[field.rawValue], v.contains(where: { $0 != nil }) else { continue }
            forecast.series[field.rawValue] = v
            forecast.colors[field.rawValue] = colors[field.rawValue]
        }
        return forecast
    }

    /// One variable's entry for one hour: `{ActualValue, Color…}` or a bare number.
    static func cell(_ any: Any?) -> (Double?, String?) {
        if let obj = any as? [String: Any] {
            let value = double(lookup(obj, "ActualValue") ?? lookup(obj, "Value"))
            let color = (lookup(obj, "ValueColor") ?? lookup(obj, "Color")) as? String
            return (value, color)
        }
        return (double(any), nil)
    }

    /// What to show for a refused call: the ErrorInfo message, else the start of the body as text
    /// (the key redacted, in case the server echoes it), else a note that the body was empty.
    public static func errorDetail(_ data: Data, redacting secret: String) -> String {
        if let message = errorMessage(data) { return redact(message, secret) }
        let text = String(decoding: data, as: UTF8.self)
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard !text.isEmpty else { return "empty response body" }
        let clipped = text.count > 200 ? String(text.prefix(200)) + "\u{2026}" : text
        return "body: " + redact(clipped, secret)
    }

    static func redact(_ text: String, _ secret: String) -> String {
        secret.count >= 4 ? text.replacingOccurrences(of: secret, with: "[key]") : text
    }

    public static func errorMessage(_ data: Data) -> String? {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        if let s = lookup(obj, "ErrorInfo") as? String, !s.isEmpty { return s }
        let info = (lookup(obj, "ErrorInfo") as? [String: Any]) ?? obj
        for key in ["ErrorMessage", "Message", "message", "Error", "error"] {
            if let s = lookup(info, key) as? String, !s.isEmpty { return s }
        }
        return nil
    }

    /// Exact key first, then case-insensitive.
    static func lookup(_ dict: [String: Any], _ key: String) -> Any? {
        if let v = dict[key] { return v is NSNull ? nil : v }
        let lower = key.lowercased()
        guard let match = dict.first(where: { $0.key.lowercased() == lower }) else { return nil }
        return match.value is NSNull ? nil : match.value
    }

    static func double(_ any: Any?) -> Double? {
        switch any {
        case let n as NSNumber: return n.doubleValue
        case let s as String: return Double(s.trimmingCharacters(in: .whitespaces))
        default: return nil
        }
    }

    static func int(_ any: Any?) -> Int? {
        double(any).map { Int($0.rounded()) }
    }

    static func parseDate(_ s: String) -> Date? {
        let iso = ISO8601DateFormatter()
        for options: ISO8601DateFormatter.Options in [[.withInternetDateTime, .withFractionalSeconds], [.withInternetDateTime]] {
            iso.formatOptions = options
            if let d = iso.date(from: s) { return d }
        }
        // No zone given: the field is UTC by definition.
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        for format in ["yyyy-MM-dd'T'HH:mm:ss.SSSSSSS", "yyyy-MM-dd'T'HH:mm:ss.SSS", "yyyy-MM-dd'T'HH:mm:ss",
                       "yyyy-MM-dd HH:mm:ss", "yyyyMMddHH"] {
            f.dateFormat = format
            if let d = f.date(from: s) { return d }
        }
        return nil
    }
}
