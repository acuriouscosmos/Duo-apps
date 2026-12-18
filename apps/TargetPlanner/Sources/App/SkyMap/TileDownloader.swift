import Foundation
import PlannerCore

/// Pack downloads over URLSession: streams to the `.part` file with a Range header, so a dropped connection or a
/// killed app resumes where it stopped. Verification and resume rules live in PlannerCore (PackStore.install).
nonisolated struct URLSessionPackTransport: PackTransport {
    /// Off: Wi-Fi only (Storage, "Use cellular data for packs"). The base pack goes on any connection.
    var allowsCellular = true

    static let session: URLSession = {
        let c = URLSessionConfiguration.default
        c.httpMaximumConnectionsPerHost = 4
        c.waitsForConnectivity = false
        c.timeoutIntervalForRequest = 60
        // A generic client name with no personal details (framework: rules for every host).
        c.httpAdditionalHeaders = ["User-Agent": "TargetPlanner-SkyMap/1.0"]
        return URLSession(configuration: c)
    }()

    @concurrent
    func fetch(_ url: URL, appendingTo file: URL, from offset: Int64,
               progress: @escaping @Sendable (Int64) -> Void) async throws {
        var request = URLRequest(url: url)
        request.allowsCellularAccess = allowsCellular
        if offset > 0 { request.setValue("bytes=\(offset)-", forHTTPHeaderField: "Range") }
        let (bytes, response) = try await Self.session.bytes(for: request)
        guard let http = response as? HTTPURLResponse else { throw PackError.badResponse("no HTTP response") }
        if http.statusCode == 404 { throw PackError.missing(url.lastPathComponent) }
        guard http.statusCode == 200 || http.statusCode == 206 else {
            throw PackError.badResponse("HTTP \(http.statusCode)")
        }
        let fm = FileManager.default
        // A 200 to a ranged request means the server sent the whole file: start the part file over.
        if http.statusCode == 200 || !fm.fileExists(atPath: file.path) {
            fm.createFile(atPath: file.path, contents: nil)
        }
        let handle = try FileHandle(forWritingTo: file)
        defer { try? handle.close() }
        try handle.seekToEnd()
        let base: Int64 = http.statusCode == 206 ? 0 : -offset
        var written: Int64 = 0
        var chunk = Data()
        chunk.reserveCapacity(1 << 16)
        for try await byte in bytes {
            chunk.append(byte)
            if chunk.count >= 1 << 16 {
                try handle.write(contentsOf: chunk)
                written += Int64(chunk.count)
                chunk.removeAll(keepingCapacity: true)
                progress(written + base)
            }
        }
        if !chunk.isEmpty {
            try handle.write(contentsOf: chunk)
            written += Int64(chunk.count)
        }
        progress(written + base)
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
    case data(Data)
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
            return .data(data)
        }
        for host in SurveyTiles.hosts.indices {
            do {
                let (data, response) = try await Self.session.data(from: SurveyTiles.url(line, pixel: pixel, host: host))
                let code = (response as? HTTPURLResponse)?.statusCode ?? 0
                if code == 404 { return .missing }
                guard code == 200, !data.isEmpty else { continue }
                try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                try? data.write(to: file, options: .atomic)
                return .data(data)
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
            return .data(data)
        }
        for host in survey.hosts.indices {
            do {
                let (data, response) = try await Self.session.data(from: survey.url(key, host: host))
                let code = (response as? HTTPURLResponse)?.statusCode ?? 0
                if code == 404 { return .missing }
                guard code == 200, !data.isEmpty else { continue }
                try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                try? data.write(to: file, options: .atomic)
                return .data(data)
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
