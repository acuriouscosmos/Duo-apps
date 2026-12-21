import Foundation

public protocol HTTPTransport: Sendable {
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse)
}

public struct URLSessionTransport: HTTPTransport {
    public init() {}

    public func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        return (data, http)
    }
}

public enum ForecastError: Error, Equatable, CustomStringConvertible {
    case noAPIKey
    case refused(RefreshDecision)
    case badRequest(String?)
    case unauthorized(String?)
    case rateLimited
    case server(Int)
    case unexpectedStatus(Int)
    case decoding(String)
    case network(String)
    /// The request never left the phone (no connection, host not found, data not allowed): nothing reached
    /// Astrospheric, so it costs no call and no credits (code audit C1).
    case notSent(String)

    public var description: String {
        switch self {
        case .noAPIKey: "No Astrospheric API key yet. Add it in Settings."
        case .refused(let d): "Not refreshed: \(d.explanation)."
        case .badRequest(let m): "Astrospheric rejected the request (400)\(m.map { ": \($0)" } ?? "")."
        case .unauthorized(let m): "Astrospheric refused the call (403: wrong key or credits used up)\(m.map { ": \($0)" } ?? "")."
        case .rateLimited: "Astrospheric is rate-limiting calls (429). Try again later."
        case .server(let c): "Astrospheric server error (\(c)). Try again later."
        case .unexpectedStatus(let c): "Unexpected HTTP status \(c)."
        case .decoding(let m): "Couldn't read the forecast: \(m)"
        case .network(let m): "Network error: \(m)"
        case .notSent(let m): "No connection: \(m) Not counted against today's refreshes."
        }
    }

    /// System errors that mean the request was never sent. Timeouts and dropped connections are not here: those
    /// requests may have reached the server and cost credits.
    public static let neverSentCodes: Set<URLError.Code> = [
        .notConnectedToInternet, .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed, .dataNotAllowed,
        .internationalRoamingOff,
    ]

    /// A transport failure as a forecast error: `notSent` when the system says the request never went out.
    public static func transport(_ error: Error) -> ForecastError {
        if let e = error as? URLError, neverSentCodes.contains(e.code) { return .notSent(e.localizedDescription) }
        return .network(error.localizedDescription)
    }
}

/// POST GetForecastData (Astrospheric Data API v2) — the only endpoint the app calls. v1
/// (astrosphericpublicaccess.azurewebsites.net/api/GetForecastData_V1) was retired in 2026.
/// The key goes only into the request body; it is never logged, cached or returned.
public struct ForecastClient: Sendable {
    public static let endpoint = URL(string: "https://v2-api-public.astrospheric.com/api/GetForecastData")!

    public let transport: any HTTPTransport

    public init(transport: any HTTPTransport = URLSessionTransport()) {
        self.transport = transport
    }

    public func request(observer: Observer, apiKey: String) throws -> URLRequest {
        var request = URLRequest(url: Self.endpoint, timeoutInterval: 60)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let body: [String: Any] = ["Latitude": observer.latitude, "Longitude": observer.longitude, "APIKey": apiKey,
                                   "Variables": ForecastField.allCases.map(\.rawValue)]
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        return request
    }

    /// Returns the raw response body; the caller decodes and caches it.
    public func fetchRaw(observer: Observer, apiKey: String) async throws(ForecastError) -> Data {
        let result: (Data, HTTPURLResponse)
        do {
            result = try await transport.send(try request(observer: observer, apiKey: apiKey))
        } catch {
            throw ForecastError.transport(error)
        }
        let (data, response) = result
        switch response.statusCode {
        case 200: return data
        case 400: throw .badRequest(ForecastDecoder.errorDetail(data, redacting: apiKey))
        case 401, 403: throw .unauthorized(ForecastDecoder.errorDetail(data, redacting: apiKey))
        case 429: throw .rateLimited
        case 500...599: throw .server(response.statusCode)
        default: throw .unexpectedStatus(response.statusCode)
        }
    }
}
