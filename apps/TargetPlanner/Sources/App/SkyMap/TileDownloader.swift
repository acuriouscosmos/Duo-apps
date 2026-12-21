import Foundation
import PlannerCore

/// Pack downloads over URLSession: streams to the `.part` file with a Range header, so a dropped connection or a
/// killed app resumes where it stopped. The streaming is PlannerCore's PackStream; verification and resume rules
/// are PackStore.install.
nonisolated struct URLSessionPackTransport: PackTransport {
    /// Off: Wi-Fi only (Storage, "Use cellular data for packs"). The base pack goes on any connection.
    var allowsCellular = true

    /// The same rules for both sessions (a fresh object each time: a session keeps its own copy).
    private static func configuration() -> URLSessionConfiguration {
        let c = URLSessionConfiguration.default
        c.httpMaximumConnectionsPerHost = 4
        c.waitsForConnectivity = false
        c.timeoutIntervalForRequest = 60
        // A generic client name with no personal details (framework: rules for every host).
        c.httpAdditionalHeaders = ["User-Agent": "TargetPlanner-SkyMap/1.0"]
        return c
    }

    /// The manifest and other small requests.
    static let session = URLSession(configuration: configuration())
    /// Pack files: written to the part file in the pieces the network delivers (PlannerCore PackStream).
    static let stream = PackStream(configuration: configuration())

    @concurrent
    func fetch(_ url: URL, appendingTo file: URL, from offset: Int64,
               progress: @escaping @Sendable (Int64) -> Void) async throws {
        var request = URLRequest(url: url)
        request.allowsCellularAccess = allowsCellular
        try await Self.stream.fetch(request, appendingTo: file, from: offset, progress: progress)
    }
}

enum ManifestLoader {
    /// The release manifest: the copy saved beside the packs, else fetched and saved.
    static func load(into dir: URL) async throws -> PackManifest {
        let local = dir.appending(path: "manifest.json")
        if let data = try? Data(contentsOf: local), let m = try? JSONDecoder().decode(PackManifest.self, from: data) {
            return m
        }
        let (data, response) = try await URLSessionPackTransport.session.data(from: SkyTileRelease.url("manifest.json"))
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            throw PackError.badResponse("manifest HTTP \((response as? HTTPURLResponse)?.statusCode ?? 0)")
        }
        let m = try JSONDecoder().decode(PackManifest.self, from: data)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try data.write(to: local, options: .atomic)
        return m
    }
}

/// What one on-demand survey request came to.
nonisolated enum SurveyFetch: Sendable {
    /// `fetched`: it came over the network and was written to the cache just now (false: read from the cache).
    case data(Data, fetched: Bool)
    /// Not on the survey (404): remembered, never asked again this session.
    case missing
    /// Network trouble: try again later.
    case failed
}

/// Order-6 survey tiles, photos and dust over URLSession with a cache in Library/Caches/SkyTiles/ (framework host rules: HTTPS only,
/// four connections at most, a generic User-Agent, cached without expiry, a 404 remembered as missing).
nonisolated struct SurveyTileFetcher: Sendable {
    static let session: URLSession = {
        let c = URLSessionConfiguration.default
        c.httpMaximumConnectionsPerHost = 4
        c.waitsForConnectivity = false
        c.timeoutIntervalForRequest = 30
        c.requestCachePolicy = .reloadIgnoringLocalCacheData
        c.urlCache = nil
        c.httpAdditionalHeaders = ["User-Agent": "TargetPlanner-SkyMap/1.0"]
        return URLSession(configuration: c)
    }()

    static var cacheDirectory: URL { URL.cachesDirectory.appending(path: "SkyTiles") }

    @concurrent
    func fetch(_ line: EmissionLine, pixel: Int64) async -> SurveyFetch {
        let dir = Self.cacheDirectory
        let file = dir.appending(path: SurveyTiles.cacheName(line, pixel: pixel))
        if let data = try? Data(contentsOf: file) {
            // Last use is the file date (eviction goes oldest first).
            try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: file.path)
            return .data(data, fetched: false)
        }
        for host in SurveyTiles.hosts.indices {
            do {
                let (data, response) = try await Self.session.data(from: SurveyTiles.url(line, pixel: pixel, host: host))
                let code = (response as? HTTPURLResponse)?.statusCode ?? 0
                if code == 404 { return .missing }
                guard code == 200, !data.isEmpty else { continue }
                try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                try? data.write(to: file, options: .atomic)
                return .data(data, fetched: true)
            } catch {
                if Task.isCancelled { return .failed }
                continue
            }
        }
        return .failed
    }

    /// A photo or dust tile (Phase E): cache first, then CDS and its mirror. Same host rules as the emission tiles.
    @concurrent
    func fetch(_ survey: ImageSurvey, key: TileKey) async -> SurveyFetch {
        let dir = Self.cacheDirectory
        let file = dir.appending(path: survey.cacheName(key))
        if let data = try? Data(contentsOf: file) {
            try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: file.path)
            return .data(data, fetched: false)
        }
        for host in survey.hosts.indices {
            do {
                let (data, response) = try await Self.session.data(from: survey.url(key, host: host))
                let code = (response as? HTTPURLResponse)?.statusCode ?? 0
                if code == 404 { return .missing }
                guard code == 200, !data.isEmpty else { continue }
                try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                try? data.write(to: file, options: .atomic)
                return .data(data, fetched: true)
            } catch {
                if Task.isCancelled { return .failed }
                continue
            }
        }
        return .failed
    }

    /// Cache files with size and last use.
    static func entries() -> [TileCache.Entry] {
        let keys: Set<URLResourceKey> = [.fileSizeKey, .contentModificationDateKey]
        guard let urls = try? FileManager.default.contentsOfDirectory(at: cacheDirectory,
                                                                      includingPropertiesForKeys: Array(keys)) else { return [] }
        return urls.compactMap { u in
            guard let v = try? u.resourceValues(forKeys: keys), let size = v.fileSize else { return nil }
            return TileCache.Entry(name: u.lastPathComponent, bytes: Int64(size), lastUsed: v.contentModificationDate ?? .distantPast)
        }
    }

    static func cacheBytes() -> Int64 { entries().reduce(0) { $0 + $1.bytes } }

    /// Deletes the oldest-used files until the cache fits `cap` bytes.
    static func trim(cap: Int64) {
        for e in TileCache.victims(entries(), cap: cap) {
            try? FileManager.default.removeItem(at: cacheDirectory.appending(path: e.name))
        }
    }

    static func clear() {
        try? FileManager.default.removeItem(at: cacheDirectory)
    }
}
