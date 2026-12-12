import Foundation

/// Files the app writes into the App Group container and the widgets read.
/// The app passes the container URL in, so tests can use a temporary folder.
public struct SharedStore: Sendable {
    public let directory: URL

    public init(directory: URL) {
        self.directory = directory
    }

    /// The App Group container named by the `AppGroupID` key in the running bundle's Info.plist.
    public static func appGroup(bundle: Bundle = .main) -> SharedStore? {
        guard let id = bundle.object(forInfoDictionaryKey: "AppGroupID") as? String,
              let url = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: id)
        else { return nil }
        return SharedStore(directory: url)
    }

    public func write<T: Encodable>(_ value: T, as name: String) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let data = try Self.encoder.encode(value)
        try data.write(to: directory.appending(path: name), options: .atomic)
    }

    public func read<T: Decodable>(_ type: T.Type, from name: String) throws -> T? {
        let url = directory.appending(path: name)
        guard FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) else { return nil }
        return try Self.decoder.decode(type, from: Data(contentsOf: url))
    }

    private static var encoder: JSONEncoder {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        e.outputFormatting = [.sortedKeys]
        return e
    }

    private static var decoder: JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }
}

/// Phase 0 check: the app writes this, the widget shows it.
public struct Heartbeat: Codable, Equatable, Sendable {
    public static let fileName = "heartbeat.json"

    public var writtenAt: Date
    public var count: Int

    public init(writtenAt: Date, count: Int) {
        self.writtenAt = writtenAt
        self.count = count
    }
}
