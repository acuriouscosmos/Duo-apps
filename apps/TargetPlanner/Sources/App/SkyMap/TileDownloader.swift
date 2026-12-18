import Foundation
import PlannerCore

/// Pack downloads over URLSession: streams to the `.part` file with a Range header, so a dropped connection or a
/// killed app resumes where it stopped. Verification and resume rules live in PlannerCore (PackStore.install).
nonisolated struct URLSessionPackTransport: PackTransport {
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
