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

    /// Normalised on read too, so a key saved by an older build is cleaned without re-entry.
    public func key() -> String? {
        guard let data = try? backend.read(key: Self.account) else { return nil }
        let s = Self.normalize(String(decoding: data, as: UTF8.self))
        return s.isEmpty ? nil : s
    }

    public var hasKey: Bool { key() != nil }

    /// Stores a normalised key; rejects blanks.
    public func save(_ key: String) throws {
        let trimmed = Self.normalize(key)
        guard !trimmed.isEmpty else { throw KeychainError(status: errSecParam, operation: "save (empty key)") }
        try backend.write(Data(trimmed.utf8), key: Self.account)
    }

    /// Removes what copy and paste can add to a key: whitespace and line breaks anywhere, invisible
    /// format characters (zero-width space, BOM, direction marks) and wrapping quotes.
    public static func normalize(_ raw: String) -> String {
        let quotes: Set<Character> = ["\"", "'", "\u{201C}", "\u{201D}", "\u{2018}", "\u{2019}"]
        var scalars = String.UnicodeScalarView()
        for u in raw.unicodeScalars {
            if CharacterSet.whitespacesAndNewlines.contains(u) { continue }
            if u.properties.generalCategory == .format { continue }
            scalars.append(u)
        }
        var s = String(scalars)
        while let first = s.first, let last = s.last, s.count >= 2, quotes.contains(first), quotes.contains(last) {
            s = String(s.dropFirst().dropLast())
        }
        return s
    }

    /// Enough to compare with the key on the Astrospheric profile page without showing it:
    /// length, last four characters, and a warning for anything outside plain ASCII.
    public static func fingerprint(_ key: String) -> String {
        let tail = key.count >= 12 ? ", ends \u{2026}\(key.suffix(4))" : ""
        let odd = key.unicodeScalars.contains { !$0.isASCII || $0.value < 0x21 } ? ", has non-ASCII characters" : ""
        return "\(key.count) characters\(tail)\(odd)"
    }

    public var fingerprint: String? { key().map(Self.fingerprint) }
}
