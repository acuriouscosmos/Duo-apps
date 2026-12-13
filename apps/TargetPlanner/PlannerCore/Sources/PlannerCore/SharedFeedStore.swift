import Foundation
import Security

/// Where shared blobs live. The app and widgets use the keychain; tests use memory.
public protocol BlobBackend: Sendable {
    func write(_ data: Data, key: String) throws
    func read(key: String) throws -> Data?
}

/// Codable values the app writes and the widgets read. There is no App Group: API-key cloud
/// signing can't sign one, so the two processes share a keychain access group instead.
public struct SharedFeedStore: Sendable {
    public let backend: any BlobBackend

    public init(backend: any BlobBackend) {
        self.backend = backend
    }

    /// The shared keychain group named by `SharedKeychainGroup` in the running bundle's Info.plist.
    public static func sharedKeychain(bundle: Bundle = .main) -> SharedFeedStore? {
        guard let group = bundle.object(forInfoDictionaryKey: "SharedKeychainGroup") as? String,
              let accessGroup = validAccessGroup(group)
        else { return nil }
        return SharedFeedStore(backend: KeychainBackend(accessGroup: accessGroup))
    }

    /// Unsigned simulator builds expand `$(DEVELOPMENT_TEAM).…` to `.…`, which no keychain accepts.
    static func validAccessGroup(_ group: String) -> String? {
        group.isEmpty || group.hasPrefix(".") ? nil : group
    }

    public func write<T: Encodable>(_ value: T, as key: String) throws {
        try backend.write(try Self.encoder.encode(value), key: key)
    }

    public func read<T: Decodable>(_ type: T.Type, from key: String) throws -> T? {
        guard let data = try backend.read(key: key) else { return nil }
        return try Self.decoder.decode(type, from: data)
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

public struct KeychainError: Error, CustomStringConvertible {
    public let status: OSStatus
    public let operation: String
    public var description: String { "Keychain \(operation) failed (OSStatus \(status))" }
}

/// Generic-password items in one access group, readable after first unlock so widgets and
/// background refresh can read them while the phone is locked.
public struct KeychainBackend: BlobBackend {
    public static let sharedService = "TargetPlanner.shared"
    /// nil = the app's own default group (not visible to the widget).
    public let accessGroup: String?
    public let service: String
    /// kSecAttrAccessible value (kept as String: CFString isn't Sendable).
    public let accessible: String

    public init(accessGroup: String?, service: String = KeychainBackend.sharedService,
                accessible: CFString = kSecAttrAccessibleAfterFirstUnlock) {
        self.accessGroup = accessGroup
        self.service = service
        self.accessible = accessible as String
    }

    private func query(_ key: String) -> [String: Any] {
        var q: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                kSecAttrService as String: service,
                                kSecAttrAccount as String: key,
                                kSecUseDataProtectionKeychain as String: true]
        if let accessGroup { q[kSecAttrAccessGroup as String] = accessGroup }
        return q
    }

    public func delete(key: String) throws {
        let status = SecItemDelete(query(key) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw KeychainError(status: status, operation: "delete")
        }
    }

    public func write(_ data: Data, key: String) throws {
        let attributes: [String: Any] = [kSecValueData as String: data,
                                         kSecAttrAccessible as String: accessible]
        var status = SecItemUpdate(query(key) as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            status = SecItemAdd(query(key).merging(attributes) { $1 } as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw KeychainError(status: status, operation: "write") }
    }

    public func read(key: String) throws -> Data? {
        var q = query(key)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: AnyObject?
        let status = SecItemCopyMatching(q as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw KeychainError(status: status, operation: "read") }
        return result as? Data
    }
}

/// In-memory backend for tests and previews.
public final class MemoryBackend: BlobBackend, @unchecked Sendable {
    private var items: [String: Data] = [:]
    private let lock = NSLock()

    public init() {}

    public func write(_ data: Data, key: String) throws {
        lock.withLock { items[key] = data }
    }

    public func read(key: String) throws -> Data? {
        lock.withLock { items[key] }
    }
}

/// Phase 0 check: the app writes this, the widget shows it.
public struct Heartbeat: Codable, Equatable, Sendable {
    public static let key = "heartbeat"

    public var writtenAt: Date
    public var count: Int

    public init(writtenAt: Date, count: Int) {
        self.writtenAt = writtenAt
        self.count = count
    }
}
