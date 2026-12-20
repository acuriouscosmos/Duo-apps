import CryptoKit
import Foundation
import SQLite3

/// The sky tile release the app reads. A survey DR1 becomes a new tag; only this constant moves.
/// v2 (2026-12-20): cleaned packs with order 6 in the region files (tools/skymap/clean.py, out/CLEANING.md).
public enum SkyTileRelease {
    public static let tag = "skytiles-nsns-dr0.2-v2"
    /// Earlier releases whose files may still be on the phone. Their files are drawn until the same file of the
    /// current release has verified, then deleted (PackMigration), so the map never goes blank on an update.
    public static let legacyTags = ["skytiles-nsns-dr0.2-v1"]
    public static let base = URL(string: "https://github.com/acuriouscosmos/Duo-apps/releases/download/")!

    public static func url(_ file: String, tag: String = tag) -> URL {
        base.appending(path: tag).appending(path: file)
    }
}

/// manifest.json on the release (tools/skymap/build_packs.py publish).
public struct PackManifest: Sendable, Equatable, Decodable {
    public struct File: Sendable, Equatable, Decodable {
        public var name: String
        public var bytes: Int64
        public var sha256: String
        public var tiles: Int
        public var orders: [Int]
        public var regionOrder1Pixel: Int?
        public var firstDownload: Bool

        enum CodingKeys: String, CodingKey {
            case name, bytes, sha256, tiles, orders
            case regionOrder1Pixel = "region_order1_pixel"
            case firstDownload = "first_download"
        }
    }

    public var formatVersion: Int
    public var survey: String
    public var codec: String
    public var tag: String
    public var curve: EmissionCurve
    public var tileOrientation: [Bool]
    public var firstDownloadToOrder: Int
    public var coverageOrder3: [Int64]
    public var credit: String
    public var licence: String
    public var files: [File]
    /// The cleaning setting the tiles were built with (v2 on); nil for the raw v1 packs.
    public var cleaning: String?

    enum CodingKeys: String, CodingKey {
        case survey, codec, tag, curve, credit, licence, files, cleaning
        case formatVersion = "format_version"
        case tileOrientation = "tile_orientation"
        case firstDownloadToOrder = "first_download_to_order"
        case coverageOrder3 = "coverage_order3"
    }

    public var orientation: TileOrientation { TileOrientation(tileOrientation) ?? .pack }

    /// The all-sky base pack (orders 0–2).
    public var baseFile: File? { files.first { $0.regionOrder1Pixel == nil } }

    public var deepestOrder: Int { files.flatMap(\.orders).max() ?? 0 }

    /// Whether the survey has data for a tile. Orders 0–2 cover the whole sky (Finkbeiner fills the south).
    public func covers(_ key: TileKey) -> Bool {
        guard key.order >= 3 else { return true }
        return coverage.contains(key.ancestor(at: 3).pixel)
    }

    private var coverage: Set<Int64> { Set(coverageOrder3) }
}

/// Moving from an earlier release's files to the current one's (v1 → v2). Files share names across releases
/// (base.sqlite, region-NN.sqlite, region-NN-o5.sqlite; v2 adds region-NN-o6.sqlite) and hold the same orders, so a
/// legacy file stands in for the current file of the same name until that one has verified.
public enum PackMigration {
    /// Legacy files to keep drawing: on the phone, named in the current manifest, current copy not verified yet.
    public static func standIns(_ m: PackManifest, verified: Set<String>, legacy: Set<String>) -> Set<String> {
        let names = Set(m.files.map(\.name))
        return legacy.intersection(names).subtracting(verified)
    }

    /// Legacy files to delete: the current copy has verified, or the current release has no such file.
    public static func toDelete(_ m: PackManifest, verified: Set<String>, legacy: Set<String>) -> Set<String> {
        let names = Set(m.files.map(\.name))
        return legacy.filter { verified.contains($0) || !names.contains($0) }
    }

    /// Current files to fetch because a legacy file stands in for them (they were wanted before the update),
    /// base and detail first, then by name.
    public static func replacements(_ m: PackManifest, standIns: Set<String>) -> [PackManifest.File] {
        m.files.filter { standIns.contains($0.name) }
            .sorted { a, b in
                (a.firstDownload ? 0 : 1, a.name) < (b.firstDownload ? 0 : 1, b.name)
            }
    }
}

public enum PackError: Error, Equatable, LocalizedError {
    case open(String)
    case missing(String)
    case checksum(String)
    case badResponse(String)

    public var errorDescription: String? {
        switch self {
        case .open(let m): "Could not open the tile pack (\(m))."
        case .missing(let name): "\(name) is not on the tile release."
        case .checksum(let name): "\(name) did not match its checksum twice."
        case .badResponse(let m): "Download failed (\(m))."
        }
    }
}

/// Reads tiles from one pack: SQLite `tiles(ord, ipix, data)` + `meta(key, value)`. Not thread-safe: one owner
/// (the app's tile loader actor) uses it.
public final class TilePackReader {
    private var db: OpaquePointer?
    private var stmt: OpaquePointer?
    public let url: URL

    public init(url: URL) throws {
        self.url = url
        guard sqlite3_open_v2(url.path, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX, nil) == SQLITE_OK else {
            let m = db.map { String(cString: sqlite3_errmsg($0)) } ?? "no database"
            sqlite3_close(db)
            throw PackError.open(m)
        }
        guard sqlite3_prepare_v2(db, "SELECT data FROM tiles WHERE ord = ?1 AND ipix = ?2", -1, &stmt, nil) == SQLITE_OK
        else {
            let m = String(cString: sqlite3_errmsg(db))
            sqlite3_close(db)
            throw PackError.open(m)
        }
    }

    deinit {
        sqlite3_finalize(stmt)
        sqlite3_close(db)
    }

    /// The encoded tile, or nil when the pack has none.
    public func tile(order: Int, pixel: Int64) -> Data? {
        sqlite3_reset(stmt)
        sqlite3_bind_int(stmt, 1, Int32(order))
        sqlite3_bind_int64(stmt, 2, pixel)
        guard sqlite3_step(stmt) == SQLITE_ROW, let bytes = sqlite3_column_blob(stmt, 0) else { return nil }
        return Data(bytes: bytes, count: Int(sqlite3_column_bytes(stmt, 0)))
    }

    public func meta() -> [String: String] {
        var s: OpaquePointer?
        guard sqlite3_prepare_v2(db, "SELECT key, value FROM meta", -1, &s, nil) == SQLITE_OK else { return [:] }
        defer { sqlite3_finalize(s) }
        var out: [String: String] = [:]
        while sqlite3_step(s) == SQLITE_ROW {
            guard let k = sqlite3_column_text(s, 0), let v = sqlite3_column_text(s, 1) else { continue }
            out[String(cString: k)] = String(cString: v)
        }
        return out
    }

    /// Orders held, from the meta table (`orders` = "[0, 1, 2]").
    public func orders() -> [Int] {
        guard let text = meta()["orders"], let data = text.data(using: .utf8),
              let list = try? JSONDecoder().decode([Int].self, from: data) else { return [] }
        return list
    }
}

/// Moves bytes for the installer. The app's version is URLSession; tests use a fake.
public protocol PackTransport: Sendable {
    /// Appends the resource's bytes from `offset` onward to `file` (created if absent). Throws
    /// `PackError.missing` for a 404. Reports bytes appended so far through `progress`.
    func fetch(_ url: URL, appendingTo file: URL, from offset: Int64,
               progress: @escaping @Sendable (Int64) -> Void) async throws
}

/// Where a pack file stands on disk. A file only gets its final name after its checksum passes, so a file with
/// the final name is verified; `name.part` is a download in progress.
public enum PackFileState: Sendable, Equatable {
    case missing
    case partial(Int64)
    case verified
}

public enum PackStore {
    /// Application Support/SkyTiles/<tag>/ (the app excludes it from backup).
    public static func directory(in appSupport: URL, tag: String = SkyTileRelease.tag) -> URL {
        appSupport.appending(path: "SkyTiles").appending(path: tag)
    }

    public static func partURL(_ file: PackManifest.File, in dir: URL) -> URL { dir.appending(path: file.name + ".part") }

    public static func state(of file: PackManifest.File, in dir: URL) -> PackFileState {
        let fm = FileManager.default
        let final = dir.appending(path: file.name)
        if let size = (try? fm.attributesOfItem(atPath: final.path))?[.size] as? Int64, size == file.bytes {
            return .verified
        }
        let part = partURL(file, in: dir)
        if let size = (try? fm.attributesOfItem(atPath: part.path))?[.size] as? Int64 {
            return size <= file.bytes ? .partial(size) : .missing
        }
        return .missing
    }

    /// SHA-256 of a file, hex, read in 1 MB pieces.
    public static func sha256(of url: URL) throws -> String {
        let h = try FileHandle(forReadingFrom: url)
        defer { try? h.close() }
        var hasher = SHA256()
        while let chunk = try h.read(upToCount: 1 << 20), !chunk.isEmpty { hasher.update(data: chunk) }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// Downloads one file to its final name: resumes a `.part`, checks the size and SHA-256, and starts over once
    /// on a bad checksum. Returns at once for a file already verified.
    public static func install(_ file: PackManifest.File, from url: URL, into dir: URL, transport: some PackTransport,
                               progress: @escaping @Sendable (Int64) -> Void = { _ in }) async throws {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let part = partURL(file, in: dir)
        for attempt in 0..<2 {
            var offset: Int64 = 0
            switch state(of: file, in: dir) {
            case .verified: progress(file.bytes); return
            case .partial(let n): offset = attempt == 0 ? n : 0
            case .missing: break
            }
            if offset == 0 { try? FileManager.default.removeItem(at: part) }
            let start = offset
            progress(start)
            if start < file.bytes {
                try await transport.fetch(url, appendingTo: part, from: start) { progress(start + $0) }
            }
            let size = ((try? FileManager.default.attributesOfItem(atPath: part.path))?[.size] as? Int64) ?? -1
            if size == file.bytes, try sha256(of: part) == file.sha256.lowercased() {
                let final = dir.appending(path: file.name)
                try? FileManager.default.removeItem(at: final)
                try FileManager.default.moveItem(at: part, to: final)
                return
            }
            // Wrong size or checksum: throw the bytes away and fetch the whole file once more.
            try? FileManager.default.removeItem(at: part)
        }
        throw PackError.checksum(file.name)
    }
}
