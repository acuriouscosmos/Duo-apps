import Foundation

// Data safety (audit B1, F10; 2026-12-18). A settings or log file that fails to read must never load as empty
// and then be saved over. Reads are strict first; if that fails, the original file is copied aside under a dated
// name, a lenient read recovers what it can, and the app shows a banner. Saves report their errors.

extension CodingUserInfoKey {
    /// Set to `true` to decode leniently: list elements and fields that fail are skipped or take defaults.
    public static let lenientDecoding = CodingUserInfoKey(rawValue: "PlannerCore.lenientDecoding")!
}

extension Decoder {
    var isLenient: Bool { (userInfo[.lenientDecoding] as? Bool) == true }
}

/// Decodes one list element without failing the list.
struct Lossy<T: Decodable>: Decodable {
    let value: T?
    init(from decoder: Decoder) throws { value = try? T(from: decoder) }
}

extension KeyedDecodingContainer {
    /// Strict: a bad value throws. Lenient: a bad value gives nil (the caller's default).
    func field<T: Decodable>(_ type: T.Type, _ key: Key, lenient: Bool) throws -> T? {
        if lenient { return try? decodeIfPresent(type, forKey: key) }
        return try decodeIfPresent(type, forKey: key)
    }

    /// Strict: one bad element throws. Lenient: bad elements are dropped.
    func list<T: Decodable>(_ type: T.Type, _ key: Key, lenient: Bool) throws -> [T]? {
        guard lenient else { return try decodeIfPresent([T].self, forKey: key) }
        return (try? decodeIfPresent([Lossy<T>].self, forKey: key))?.compactMap(\.value)
    }

    /// Strict: one bad value throws. Lenient: bad values are dropped.
    func dict<T: Decodable>(_ type: T.Type, _ key: Key, lenient: Bool) throws -> [String: T]? {
        guard lenient else { return try decodeIfPresent([String: T].self, forKey: key) }
        return (try? decodeIfPresent([String: Lossy<T>].self, forKey: key))?.compactMapValues(\.value)
    }
}

/// What went wrong reading a saved file.
public struct LoadProblem: Sendable, Equatable {
    public enum Kind: Sendable, Equatable {
        /// Some of the file was read; the rest is in the kept copy.
        case partial
        /// Nothing usable was read; defaults are in use.
        case unreadable
    }
    public var kind: Kind
    /// The file name, e.g. "userlog.json".
    public var file: String
    /// Where the original was copied, or nil if the copy failed (then saving over it is blocked).
    public var keptAs: URL?
    public var detail: String

    /// Banner text.
    public var message: String {
        let what = file.hasPrefix("userlog") ? "plans and logs" : "settings"
        let head = kind == .partial ? "Some of your saved \(what) couldn't be read." : "Your saved \(what) couldn't be read."
        if let keptAs {
            return "\(head) The original is kept as \(keptAs.lastPathComponent) in Files, On My iPhone, Target Planner, Backups. Import it or a backup from Settings."
        }
        return "\(head) The original couldn't be copied aside, so the app won't save over it."
    }
}

public struct LoadOutcome<Value: Sendable>: Sendable {
    public var value: Value
    public var problem: LoadProblem?
}

public enum SafeStore {
    public static func decoder(lenient: Bool) -> JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        if lenient { d.userInfo[.lenientDecoding] = true }
        return d
    }

    public static func encoder() -> JSONEncoder {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        return e
    }

    /// "settings-unreadable-2026-12-18-0041.json".
    public static func keptName(for url: URL, at date: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd-HHmmss"
        let base = url.deletingPathExtension().lastPathComponent
        return "\(base)-unreadable-\(f.string(from: date)).\(url.pathExtension)"
    }

    /// Reads a saved file. Missing: `empty`, no problem. Strict read fails: the original is copied to `keepIn`,
    /// then a lenient read gives what it can (`.partial`), else `empty` (`.unreadable`).
    public static func load<T: Decodable & Sendable>(_ type: T.Type, from url: URL, keepIn: URL, empty: T,
                                                     now: Date = .now, dates: JSONDecoder.DateDecodingStrategy = .iso8601)
        -> LoadOutcome<T> {
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch {
            // Code audit C9: only a missing file starts clean. A file that is there but can't be read (locked,
            // damaged) is reported and never saved over; there is nothing to copy aside.
            guard FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) else {
                return LoadOutcome(value: empty, problem: nil)
            }
            return LoadOutcome(value: empty, problem: LoadProblem(kind: .unreadable, file: url.lastPathComponent,
                                                                  keptAs: nil, detail: error.localizedDescription))
        }
        let strict = decoder(lenient: false)
        strict.dateDecodingStrategy = dates
        let strictError: Error
        do { return LoadOutcome(value: try strict.decode(T.self, from: data), problem: nil) }
        catch { strictError = error }

        var kept: URL? = keepIn.appending(path: keptName(for: url, at: now))
        do {
            try FileManager.default.createDirectory(at: keepIn, withIntermediateDirectories: true)
            try data.write(to: kept!, options: .withoutOverwriting)
        } catch { kept = nil }

        let lenient = decoder(lenient: true)
        lenient.dateDecodingStrategy = dates
        let detail = describe(strictError)
        if let value = try? lenient.decode(T.self, from: data) {
            return LoadOutcome(value: value, problem: LoadProblem(kind: .partial, file: url.lastPathComponent,
                                                                  keptAs: kept, detail: detail))
        }
        return LoadOutcome(value: empty, problem: LoadProblem(kind: .unreadable, file: url.lastPathComponent,
                                                              keptAs: kept, detail: detail))
    }

    /// A short description of a decoding error: what failed and where.
    public static func describe(_ error: Error) -> String {
        guard let e = error as? DecodingError else { return error.localizedDescription }
        func path(_ c: DecodingError.Context) -> String {
            c.codingPath.map { key in key.intValue.map { "[\($0)]" } ?? key.stringValue }.joined(separator: ".")
        }
        switch e {
        case .typeMismatch(_, let c), .valueNotFound(_, let c): return "\(c.debugDescription) at \(path(c))"
        case .keyNotFound(let k, let c): return "Missing \(k.stringValue) at \(path(c))"
        case .dataCorrupted(let c): return "\(c.debugDescription) at \(path(c))"
        @unknown default: return "\(e)"
        }
    }
}

// MARK: - Backups (F10)

/// Settings and records in one file: exported from Settings, written daily, imported back.
/// The API key stays in the keychain and is never in a backup.
public struct Backup: Codable, Sendable, Equatable {
    /// 2 since the record (feature audit FS1): `userLog` holds a record per target. Format 1 backups still import;
    /// their logs are moved to the records as they are read.
    public static let currentFormat = 2

    public var format: Int
    public var created: Date
    public var appBuild: String?
    public var settings: PlannerSettings
    public var userLog: UserLog

    public init(created: Date, appBuild: String?, settings: PlannerSettings, userLog: UserLog) {
        format = Self.currentFormat
        self.created = created
        self.appBuild = appBuild
        self.settings = settings
        self.userLog = userLog
    }

    public func encoded() throws -> Data { try SafeStore.encoder().encode(self) }

    /// "Target Planner backup 2026-12-18.json".
    public static func fileName(at date: Date, timeZone: TimeZone = .current) -> String {
        "Target Planner backup \(day(date, timeZone)).json"
    }

    static func day(_ date: Date, _ tz: TimeZone) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = tz
        f.dateFormat = "yyyy-MM-dd"
        return f.string(from: date)
    }

    /// What an imported file holds. A backup carries both; a kept settings.json or userlog.json carries one.
    public struct Contents: Sendable, Equatable {
        public var settings: PlannerSettings?
        public var userLog: UserLog?
        public var created: Date?
        /// Some parts couldn't be read (the file is from a newer build, or damaged).
        public var partial: Bool

        /// "2 plans, 14 nights logged, 3 integration results, settings".
        public var summary: String {
            var parts: [String] = []
            if let log = userLog {
                let nights = log.records.values.reduce(0) { $0 + $1.logs.count }
                parts.append(count(log.plans.count, "plan"))
                parts.append(count(nights, "hour log"))
                parts.append(count(log.results.count, "integration result"))
                if !log.nightNotes.isEmpty { parts.append(count(log.nightNotes.count, "night note")) }
            }
            if settings != nil { parts.append("settings and horizon") }
            return parts.joined(separator: ", ")
        }

        private func count(_ n: Int, _ noun: String) -> String { "\(n) \(noun)\(n == 1 ? "" : "s")" }
    }

    public enum ImportError: Error, Equatable, LocalizedError {
        case notJSON
        case notTargetPlanner
        case newerFormat(Int)

        public var errorDescription: String? {
            switch self {
            case .notJSON: "That file isn't a Target Planner backup (not JSON)."
            case .notTargetPlanner: "That file isn't a Target Planner backup."
            case .newerFormat(let n): "That backup is from a newer version of the app (format \(n))."
            }
        }
    }

    /// Reads a backup, or a raw settings.json / userlog.json (such as a copy kept aside after a failed read).
    public static func read(_ data: Data) throws -> Contents {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw ImportError.notJSON }
        let keys = Set(object.keys)
        if keys.contains("format") {
            if let n = object["format"] as? Int, n > currentFormat { throw ImportError.newerFormat(n) }
            if let b = try? SafeStore.decoder(lenient: false).decode(Backup.self, from: data) {
                return Contents(settings: b.settings, userLog: b.userLog, created: b.created, partial: false)
            }
            guard let b = try? SafeStore.decoder(lenient: true).decode(Backup.self, from: data) else {
                throw ImportError.notTargetPlanner
            }
            return Contents(settings: b.settings, userLog: b.userLog, created: b.created, partial: true)
        }
        if !keys.isDisjoint(with: ["plans", "manualHours", "results", "calibration", "records", "schema", "nightNotes"]) {
            let (log, partial) = decodeEither(UserLog.self, data)
            guard let log else { throw ImportError.notTargetPlanner }
            return Contents(settings: nil, userLog: log, created: nil, partial: partial)
        }
        if !keys.isDisjoint(with: ["site", "rigs", "activeRigID", "thresholds"]) {
            let (s, partial) = decodeEither(PlannerSettings.self, data)
            guard let s else { throw ImportError.notTargetPlanner }
            return Contents(settings: s, userLog: nil, created: nil, partial: partial)
        }
        throw ImportError.notTargetPlanner
    }

    private static func decodeEither<T: Decodable>(_ t: T.Type, _ data: Data) -> (T?, Bool) {
        if let v = try? SafeStore.decoder(lenient: false).decode(t, from: data) { return (v, false) }
        return (try? SafeStore.decoder(lenient: true).decode(t, from: data), true)
    }
}

/// Daily copies: one backup file per day in a folder, newest five kept.
public enum DailyBackups {
    public static let keep = 5
    static let prefix = "Target Planner daily "

    /// Writes today's copy unless one exists, then removes all but the newest `keep` daily copies.
    /// Returns the file written, or nil if today's already existed.
    @discardableResult
    public static func write(_ backup: Backup, in folder: URL, timeZone: TimeZone = .current) throws -> URL? {
        let fm = FileManager.default
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appending(path: "\(prefix)\(Backup.day(backup.created, timeZone)).json")
        var wrote: URL?
        if !fm.fileExists(atPath: url.path(percentEncoded: false)) {
            try backup.encoded().write(to: url, options: .atomic)
            wrote = url
        }
        // ISO dates sort as text.
        let daily = try fm.contentsOfDirectory(atPath: folder.path(percentEncoded: false))
            .filter { $0.hasPrefix(prefix) && $0.hasSuffix(".json") }
            .sorted()
        for name in daily.dropLast(keep) { try? fm.removeItem(at: folder.appending(path: name)) }
        return wrote
    }
}
