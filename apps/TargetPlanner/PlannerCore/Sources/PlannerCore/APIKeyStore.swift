import Foundation
import Security

/// The Astrospheric API key: one Keychain item in the app's own group (widgets never call the
/// API, so they can't read it). Readable after first unlock so background refresh works.
/// Never logged, exported or shown after entry.
public struct APIKeyStore: Sendable {
    private let backend: any BlobBackend
    private static let account = "astrospheric-api-key"

    public init(backend: any BlobBackend = KeychainBackend(accessGroup: nil, service: "TargetPlanner.astrospheric",
                                                           accessible: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly)) {
        self.backend = backend
    }

    public func key() -> String? {
        guard let data = try? backend.read(key: Self.account) else { return nil }
        let s = String(decoding: data, as: UTF8.self)
        return s.isEmpty ? nil : s
    }

    public var hasKey: Bool { key() != nil }

    /// Stores a trimmed key; rejects blanks.
    public func save(_ key: String) throws {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw KeychainError(status: errSecParam, operation: "save (empty key)") }
        try backend.write(Data(trimmed.utf8), key: Self.account)
    }
}
