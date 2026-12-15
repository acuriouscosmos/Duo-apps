import Foundation

/// Hours captured on one night for one plan entry.
public struct HourLog: Codable, Sendable, Equatable {
    /// Noon (local) of the date whose evening started the night.
    public var night: Date
    public var hours: Double
    /// Mosaic panel index, for a mosaic entry.
    public var panel: Int?

    public init(night: Date, hours: Double, panel: Int? = nil) {
        self.night = night
        self.hours = hours
        self.panel = panel
    }
}

public struct PlanEntry: Codable, Sendable, Equatable, Identifiable {
    public var id: UUID
    public var targetID: String
    public var targetName: String
    public var filter: ImagingFilter
    /// The level this entry is shot to (spec: "When an entry reaches its chosen level").
    public var goal: ResultLevel
    public var logs: [HourLog]
    /// Set when the entry is a mosaic (spec, Phase 5: a mosaic is one plan entry).
    public var mosaic: MosaicSpec?

    public init(id: UUID = UUID(), targetID: String, targetName: String, filter: ImagingFilter,
                goal: ResultLevel = .clean, logs: [HourLog] = [], mosaic: MosaicSpec? = nil) {
        self.id = id
        self.targetID = targetID
        self.targetName = targetName
        self.filter = filter
        self.goal = goal
        self.logs = logs
        self.mosaic = mosaic
    }

    /// "NGC 7000" or "NGC 7000, 2 × 2 mosaic".
    public var displayName: String { mosaic.map { "\(targetName), \($0.label) mosaic" } ?? targetName }

    public var loggedHours: Double { logs.reduce(0) { $0 + $1.hours } }

    public func loggedHours(panel: Int) -> Double { logs.filter { $0.panel == panel }.reduce(0) { $0 + $1.hours } }

    private static func sameNight(_ a: Date, _ b: Date) -> Bool { abs(a.timeIntervalSince(b)) < 3600 }

    /// Hours on one night (all panels together when `panel` is nil).
    public func hours(on night: Date, panel: Int? = nil) -> Double {
        logs.filter { Self.sameNight($0.night, night) && (panel == nil || $0.panel == panel) }.reduce(0) { $0 + $1.hours }
    }

    /// Sets the hours for one night (and panel, for a mosaic); 0 removes the log.
    public mutating func setHours(_ hours: Double, on night: Date, panel: Int? = nil) {
        logs.removeAll { Self.sameNight($0.night, night) && $0.panel == panel }
        if hours > 0 { logs.append(HourLog(night: night, hours: hours, panel: panel)); logs.sort { $0.night < $1.night } }
    }
}

public enum PlanStatus: String, Codable, Sendable, CaseIterable {
    case active, paused, finished

    public var label: String {
        switch self {
        case .active: "Active"
        case .paused: "Paused"
        case .finished: "Finished"
        }
    }
}

/// An ordered list of 1 to 4 targets kept for several nights (spec, Keeping a plan).
public struct Plan: Codable, Sendable, Equatable, Identifiable {
    public static let maxEntries = 4

    public var id: UUID
    public var name: String
    public var rigID: String
    public var entries: [PlanEntry]
    public var created: Date
    /// Noon of the first night.
    public var firstNight: Date
    public var nights: Int
    public var status: PlanStatus

    public init(id: UUID = UUID(), name: String, rigID: String, entries: [PlanEntry], created: Date = .now,
                firstNight: Date, nights: Int = 5, status: PlanStatus = .active) {
        self.id = id
        self.name = name
        self.rigID = rigID
        self.entries = entries
        self.created = created
        self.firstNight = firstNight
        self.nights = nights
        self.status = status
    }

    /// 1 on the first night; counts calendar nights, clear or not.
    public func nightNumber(of night: Date, timeZone: TimeZone) -> Int {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = timeZone
        let d = cal.dateComponents([.day], from: cal.startOfDay(for: firstNight), to: cal.startOfDay(for: night)).day ?? 0
        return d + 1
    }

    public func isOver(at night: Date, timeZone: TimeZone) -> Bool { nightNumber(of: night, timeZone: timeZone) > nights }
}

/// The user's own records, stored as JSON beside the settings: plans, calibration entries and hours
/// captured outside plans. (The spec says SwiftData; JSON keeps it in PlannerCore and testable, and the
/// widgets get what they need from the feed.)
public struct UserLog: Codable, Sendable, Equatable {
    public var plans: [Plan] = []
    public var calibration: [CalibrationEntry] = []
    /// Hours captured outside any plan, entered on the target page, by target id.
    public var manualHours: [String: Double] = [:]

    public init() {}

    enum CodingKeys: String, CodingKey { case plans, calibration, manualHours }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        plans = try c.decodeIfPresent([Plan].self, forKey: .plans) ?? []
        calibration = try c.decodeIfPresent([CalibrationEntry].self, forKey: .calibration) ?? []
        manualHours = try c.decodeIfPresent([String: Double].self, forKey: .manualHours) ?? [:]
    }

    public var activePlan: Plan? { plans.first { $0.status == .active } }

    /// Every hour logged for a target: plan entries plus manual hours.
    public func loggedHours(for targetID: String) -> Double {
        plans.flatMap(\.entries).filter { $0.targetID == targetID }.reduce(0) { $0 + $1.loggedHours }
            + (manualHours[targetID] ?? 0)
    }

    /// Makes `plan` the one active plan (others that were active are paused).
    public mutating func activate(_ id: UUID) {
        for i in plans.indices {
            if plans[i].id == id { plans[i].status = .active }
            else if plans[i].status == .active { plans[i].status = .paused }
        }
    }

    public static func load(from url: URL) -> UserLog {
        guard let data = try? Data(contentsOf: url) else { return UserLog() }
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return (try? d.decode(UserLog.self, from: data)) ?? UserLog()
    }

    public func save(to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        try e.encode(self).write(to: url, options: .atomic)
    }
}

/// A plan entry's timing on one night.
public struct EntryTiming: Sendable, Equatable {
    public var entryID: UUID
    public var start: Date?
    public var end: Date?
    public var dropped: DropReason?
    public var meanAltitude: Double?
    public var moonSeparation: Double?

    public var hours: Double { (start != nil && end != nil) ? end!.timeIntervalSince(start!) / 3600 : 0 }
}

extension Plan {
    /// Re-times this plan on one night: same order, new hand-offs, short entries dropped for the night.
    public func timings(tracks: [PlanTrack], steps: [Date], config: PlannerConfig) -> [EntryTiming] {
        let index = Dictionary(tracks.enumerated().map { ($1.targetID, $0) }, uniquingKeysWith: { a, _ in a })
        let order = entries.compactMap { index[$0.targetID] }
        let result = Planner.retime(order: order, tracks: tracks, config: config)
        let stepSeconds = NightContext.stepMinutes * 60
        return entries.map { entry in
            guard let ti = index[entry.targetID] else {
                return EntryTiming(entryID: entry.id, dropped: .notUp)
            }
            if let block = result.option?.blocks.first(where: { $0.track == ti }), !steps.isEmpty {
                let t = tracks[ti]
                let range = block.start..<block.end
                let alt = range.map { t.altitude[$0] }.reduce(0, +) / Double(max(range.count, 1))
                let seps = range.compactMap { t.moonSeparation[$0] }
                return EntryTiming(entryID: entry.id, start: steps[block.start],
                                   end: steps[block.end - 1].addingTimeInterval(stepSeconds), dropped: nil,
                                   meanAltitude: alt,
                                   moonSeparation: seps.isEmpty ? nil : seps.reduce(0, +) / Double(seps.count))
            }
            let reason = result.dropped.first { $0.track == ti }?.reason ?? .tooShort
            return EntryTiming(entryID: entry.id, dropped: reason)
        }
    }
}
