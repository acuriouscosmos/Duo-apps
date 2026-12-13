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
    case server(Int)
    case unexpectedStatus(Int)
    case decoding(String)
    case network(String)

    public var description: String {
        switch self {
        case .noAPIKey: "No Astrospheric API key yet. Add it in Settings."
        case .refused(let d): "Not refreshed: \(d.explanation)."
        case .badRequest(let m): "Astrospheric rejected the request (400)\(m.map { ": \($0)" } ?? "")."
        case .unauthorized(let m): "Astrospheric refused the key (403)\(m.map { ": \($0)" } ?? "")."
        case .server(let c): "Astrospheric server error (\(c)). Try again later."
        case .unexpectedStatus(let c): "Unexpected HTTP status \(c)."
        case .decoding(let m): "Couldn't read the forecast: \(m)"
        case .network(let m): "Network error: \(m)"
        }
    }
}

/// POST GetForecastData_V1 — the only endpoint the app calls (spec, Access terms).
/// The key goes only into the request body; it is never logged, cached or returned.
public struct ForecastClient: Sendable {
    public static let endpoint = URL(string: "https://astrosphericpublicaccess.azurewebsites.net/api/GetForecastData_V1")!

    public let transport: any HTTPTransport

    public init(transport: any HTTPTransport = URLSessionTransport()) {
        self.transport = transport
    }

    public func request(observer: Observer, apiKey: String) throws -> URLRequest {
        var request = URLRequest(url: Self.endpoint, timeoutInterval: 60)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let body: [String: Any] = ["Latitude": observer.latitude, "Longitude": observer.longitude, "APIKey": apiKey]
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        return request
    }

    /// Returns the raw response body; the caller decodes and caches it.
    public func fetchRaw(observer: Observer, apiKey: String) async throws(ForecastError) -> Data {
        let result: (Data, HTTPURLResponse)
        do {
            result = try await transport.send(try request(observer: observer, apiKey: apiKey))
        } catch {
            throw .network(error.localizedDescription)
        }
        let (data, response) = result
        switch response.statusCode {
        case 200: return data
        case 400: throw .badRequest(ForecastDecoder.errorDetail(data, redacting: apiKey))
        case 401, 403: throw .unauthorized(ForecastDecoder.errorDetail(data, redacting: apiKey))
        case 500...599: throw .server(response.statusCode)
        default: throw .unexpectedStatus(response.statusCode)
        }
    }
}
