import CryptoKit
import Foundation
import SQLite3

/// Real-sky pictures of the catalog's targets (tools/skymap/target_images.py): one file of thumbnails kept on the
/// phone, and one file of page pictures that stays on the release and is read a picture at a time.
public enum TargetImageRelease {
    public static let tag = "targetimages-v1"
    public static let thumbsFile = "thumbs.sqlite"
    public static let bannersFile = "banners.bin"

    public static func url(_ file: String) -> URL { SkyTileRelease.url(file, tag: tag) }

    /// Application Support/TargetImages/<tag>/ (the app excludes it from backup).
    public static func directory(in appSupport: URL) -> URL {
        appSupport.appending(path: "TargetImages").appending(path: tag)
    }
}

/// manifest.json on the release.
public struct TargetImageManifest: Sendable, Equatable, Decodable {
    public struct File: Sendable, Equatable, Decodable {
        public var name: String
        public var bytes: Int64
        public var sha256: String
    }

    public static let supportedFormat = 1

    public var formatVersion: Int
    public var tag: String
    public var targets: Int
    public var files: [File]

    enum CodingKeys: String, CodingKey {
        case tag, targets, files
        case formatVersion = "format_version"
    }

    /// The thumbnails as a file `PackStore.install` can fetch. Nil when the release is of a later format.
    public var thumbs: PackManifest.File? {
        guard formatVersion == Self.supportedFormat,
              let f = files.first(where: { $0.name == TargetImageRelease.thumbsFile }) else { return nil }
        return PackManifest.File(name: f.name, bytes: f.bytes, sha256: f.sha256, tiles: targets, orders: [],
                                 regionOrder1Pixel: nil, firstDownload: true)
    }
}

/// Where a picture comes from.
public enum TargetImageSource: String, Sendable {
    /// Digitized Sky Survey 2 in colour.
    case photo
    /// Hydrogen-alpha, oxygen and sulfur from the narrowband survey, in the map's red, teal and yellow.
    case lines

    /// For the target page's About section.
    public var label: String {
        switch self {
        case .photo: "Photo, Digitized Sky Survey 2"
        case .lines: "Line colours, Northern Sky Narrowband Survey"
        }
    }
}

/// One page picture's place in `banners.bin`.
public struct TargetBanner: Sendable, Equatable {
    public var offset: Int64
    public var length: Int
    public var sha256: String

    /// The Range header that asks for these bytes and no others.
    public var rangeHeader: String { "bytes=\(offset)-\(offset + Int64(length) - 1)" }

    /// File name in the map's on-demand cache. The checksum makes it unique across releases.
    public var cacheName: String { "target-\(sha256.prefix(16)).webp" }

    /// Only a partial answer is read: a 200 would be the whole file, hundreds of megabytes.
    public static func accepts(status: Int) -> Bool { status == 206 }

    public func matches(_ data: Data) -> Bool {
        data.count == length
            && SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() == sha256.lowercased()
    }
}

/// Reads `thumbs.sqlite`: thumb(id, source, data, banner_offset, banner_length, banner_sha256). Not thread-safe: one
/// owner (the app's picture store actor) uses it.
public final class TargetImageReader {
    public struct Entry: Sendable, Equatable {
        public var source: TargetImageSource
        /// The thumbnail, a square WebP picture.
        public var thumbnail: Data
        public var banner: TargetBanner
    }

    private var db: OpaquePointer?
    private var stmt: OpaquePointer?
    private static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    public init(url: URL) throws {
        let sql = "SELECT source, data, banner_offset, banner_length, banner_sha256 FROM thumb WHERE id = ?1"
        guard sqlite3_open_v2(url.path, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX, nil) == SQLITE_OK,
              sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            let m = db.map { String(cString: sqlite3_errmsg($0)) } ?? "no database"
            sqlite3_close(db)
            throw PackError.open(m)
        }
    }

    deinit {
        sqlite3_finalize(stmt)
        sqlite3_close(db)
    }

    /// The target's pictures, or nil when the release has none (a target south of declination −35°, or one added to
    /// the catalog later).
    public func entry(_ id: String) -> Entry? {
        sqlite3_reset(stmt)
        sqlite3_bind_text(stmt, 1, id, -1, Self.transient)
        guard sqlite3_step(stmt) == SQLITE_ROW,
              let name = sqlite3_column_text(stmt, 0), let source = TargetImageSource(rawValue: String(cString: name)),
              let bytes = sqlite3_column_blob(stmt, 1), let digest = sqlite3_column_text(stmt, 4) else { return nil }
        return Entry(source: source, thumbnail: Data(bytes: bytes, count: Int(sqlite3_column_bytes(stmt, 1))),
                     banner: TargetBanner(offset: sqlite3_column_int64(stmt, 2), length: Int(sqlite3_column_int64(stmt, 3)),
                                          sha256: String(cString: digest)))
    }
}
