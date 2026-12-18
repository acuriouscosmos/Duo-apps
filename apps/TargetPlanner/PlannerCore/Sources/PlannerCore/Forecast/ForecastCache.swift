import Foundation

/// The last good response, kept as raw bytes (for the debug view and sharing) plus metadata.
/// Only `store` writes it, and only after a successful decode, so a failed call never
/// replaces a good cache.
public struct ForecastCache: Sendable {
    public struct Entry: Sendable, Equatable {
        public let fetchedAt: Date
        public let raw: Data
        public let forecast: Forecast
        /// Where the forecast is for (nil in caches written before 2026-12-18).
        public var latitude: Double? = nil
        public var longitude: Double? = nil

        /// Whether this forecast is for `site` (within about 1 km). A cache without coordinates is taken to
        /// match, so an update doesn't force a fresh call. Audit B15: a site change makes the cache stale.
        public func isFor(_ site: Observer) -> Bool {
            guard let latitude, let longitude else { return true }
            return abs(latitude - site.latitude) < 0.01 && abs(longitude - site.longitude) < 0.01
        }
    }

    private struct Meta: Codable {
        var fetchedAt: Date
        var ledger: CreditLedger?
        var latitude: Double?
        var longitude: Double?
    }

    public let directory: URL

    public init(directory: URL) {
        self.directory = directory
    }

    private var rawURL: URL { directory.appending(path: "forecast-raw.json") }
    private var metaURL: URL { directory.appending(path: "forecast-meta.json") }

    public func store(raw: Data, fetchedAt: Date, site: Observer? = nil) throws -> Entry {
        let forecast = try ForecastDecoder.decode(raw)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try raw.write(to: rawURL, options: .atomic)
        var meta = (try? readMeta()) ?? Meta(fetchedAt: fetchedAt)
        meta.fetchedAt = fetchedAt
        meta.latitude = site?.latitude
        meta.longitude = site?.longitude
        try writeMeta(meta)
        return Entry(fetchedAt: fetchedAt, raw: raw, forecast: forecast, latitude: site?.latitude, longitude: site?.longitude)
    }

    public func load() -> Entry? {
        guard let raw = try? Data(contentsOf: rawURL), let meta = try? readMeta(),
              let forecast = try? ForecastDecoder.decode(raw) else { return nil }
        return Entry(fetchedAt: meta.fetchedAt, raw: raw, forecast: forecast, latitude: meta.latitude,
                     longitude: meta.longitude)
    }

    public func ledger(at now: Date) -> CreditLedger {
        ((try? readMeta())?.ledger ?? CreditLedger(utcDay: CreditLedger.utcDay(of: now))).current(at: now)
    }

    public func saveLedger(_ ledger: CreditLedger) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var meta = (try? readMeta()) ?? Meta(fetchedAt: .distantPast)
        meta.ledger = ledger
        try writeMeta(meta)
    }

    private func readMeta() throws -> Meta {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return try d.decode(Meta.self, from: Data(contentsOf: metaURL))
    }

    private func writeMeta(_ meta: Meta) throws {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        try e.encode(meta).write(to: metaURL, options: .atomic)
    }
}
