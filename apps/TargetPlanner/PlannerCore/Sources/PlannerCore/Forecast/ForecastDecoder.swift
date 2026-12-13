import Foundation

public enum ForecastDecodingError: Error, Equatable, CustomStringConvertible {
    case notJSONObject
    case missingStartTime
    case unreadableStartTime(String)

    public var description: String {
        switch self {
        case .notJSONObject: "The response is not a JSON object."
        case .missingStartTime: "The response has no UTCStartTime."
        case .unreadableStartTime(let s): "UTCStartTime \"\(s)\" is not a date the app can read."
        }
    }
}

/// Tolerant decoder for GetForecastData_V1 (the API is in beta and its per-hour shape comes from
/// third-party clients). Accepts fields at the root or under ReturnObject, Value as an object with
/// ActualValue or as a bare number, null or missing arrays as "no data", and ignores extra arrays.
public enum ForecastDecoder {
    public static func decode(_ data: Data) throws -> Forecast {
        guard let top = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw ForecastDecodingError.notJSONObject
        }
        let root = (lookup(top, "ReturnObject") as? [String: Any]) ?? top

        guard let startRaw = lookup(root, "UTCStartTime") else { throw ForecastDecodingError.missingStartTime }
        let startString = "\(startRaw)"
        guard let start = parseDate(startString) else { throw ForecastDecodingError.unreadableStartTime(startString) }

        var forecast = Forecast(utcStart: start,
                                modelTime: lookup(root, "ModelTime").map { "\($0)" },
                                creditsUsedToday: int(lookup(root, "APICreditUsedToday") ?? lookup(top, "APICreditUsedToday")))
        for field in ForecastField.allCases {
            guard let array = lookup(root, field.rawValue) as? [Any] else { continue }
            let (values, colors) = decodeSeries(array)
            forecast.series[field.rawValue] = values
            forecast.colors[field.rawValue] = colors
        }
        return forecast
    }

    /// Error message from a 400/403 ErrorInfo body, if it has one.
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
        let info = (lookup(obj, "ErrorInfo") as? [String: Any]) ?? obj
        for key in ["ErrorMessage", "Message", "message", "Error", "error"] {
            if let s = lookup(info, key) as? String, !s.isEmpty { return s }
        }
        return nil
    }

    static func decodeSeries(_ array: [Any]) -> ([Double?], [String?]) {
        var values: [Int: Double?] = [:]
        var colors: [Int: String?] = [:]
        for (index, element) in array.enumerated() {
            if let obj = element as? [String: Any] {
                let hour = int(lookup(obj, "HourOffset")) ?? index
                guard hour >= 0, hour < 400 else { continue }
                let value = lookup(obj, "Value")
                if let inner = value as? [String: Any] {
                    values[hour] = double(lookup(inner, "ActualValue"))
                    colors[hour] = lookup(inner, "ValueColor") as? String
                } else {
                    values[hour] = double(value)
                    colors[hour] = lookup(obj, "ValueColor") as? String
                }
            } else {
                values[index] = double(element)
            }
        }
        let count = (values.keys.max() ?? -1) + 1
        return ((0..<count).map { values[$0] ?? nil }, (0..<count).map { colors[$0] ?? nil })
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
