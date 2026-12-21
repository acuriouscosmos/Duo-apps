import Foundation

/// The framing last used on a target with one rig (feature audit FS6): kept after its plan ends and offered again.
public struct SavedFraming: Codable, Sendable, Equatable {
    public var filter: ImagingFilter
    /// The mosaic grid, with its own moved centre; nil for a single frame.
    public var mosaic: MosaicSpec?
    /// A single frame's centre moved off the target, J2000 degrees.
    public var centreRA: Double?
    public var centreDec: Double?

    public init(filter: ImagingFilter, mosaic: MosaicSpec? = nil, centre: Equatorial? = nil) {
        self.filter = filter
        self.mosaic = mosaic
        centreRA = centre?.ra
        centreDec = centre?.dec
    }

    public init(_ entry: PlanEntry) {
        self.init(filter: entry.filter, mosaic: entry.mosaic, centre: entry.mosaic == nil ? entry.centre : nil)
    }

    public var centre: Equatorial? { centreRA.flatMap { ra in centreDec.map { Equatorial(ra: ra, dec: $0) } } }

    /// A mosaic, or a frame moved off the target: worth offering again. A plain frame on the target is the default.
    public var isCustom: Bool { mosaic != nil || centre != nil }

    /// "2 × 2 mosaic", "2 × 2 mosaic, centre moved" or "centre moved".
    public var label: String {
        if let mosaic { return "\(mosaic.label) mosaic" + (mosaic.centre != nil ? ", centre moved" : "") }
        return centre != nil ? "centre moved" : "single frame"
    }
}

/// Everything kept about one target (feature audit FS1, FS6): its logged nights, hour goals, notes and the
/// framing last used. Belongs to the target, not to a plan, so deleting a plan loses nothing.
public struct TargetRecord: Codable, Sendable, Equatable {
    /// The name when it was last in a plan or logged (the catalog can rename a target).
    public var targetName: String
    /// Every logged night, oldest first; one log per night, rig, filter, panel and grid.
    public var logs: [HourLog]
    /// Hours with no date: the old "Hours captured outside plans" number. Counted in the total, in no plan's goals.
    public var undatedHours: Double
    /// Hours wanted per filter (raw value), by project (`TargetRecord.projectKey`): the goals last set in a plan.
    public var goals: [String: [String: Double]]
    public var notes: String
    /// The custom framing last used, by rig id.
    public var framings: [String: SavedFraming]

    public init(targetName: String = "") {
        self.targetName = targetName
        logs = []
        undatedHours = 0
        goals = [:]
        notes = ""
        framings = [:]
    }

    enum CodingKeys: String, CodingKey { case targetName, logs, undatedHours, goals, notes, framings }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let l = decoder.isLenient
        targetName = try c.field(String.self, .targetName, lenient: l) ?? ""
        logs = try c.list(HourLog.self, .logs, lenient: l) ?? []
        undatedHours = try c.field(Double.self, .undatedHours, lenient: l) ?? 0
        goals = try c.dict([String: Double].self, .goals, lenient: l) ?? [:]
        notes = try c.field(String.self, .notes, lenient: l) ?? ""
        framings = try c.dict(SavedFraming.self, .framings, lenient: l) ?? [:]
    }

    /// "FRA400" for a single frame, "FRA400|2x3" for a mosaic grid: hours and goals are counted per project.
    public static func projectKey(rigID: String, mosaic: MosaicSpec?) -> String {
        mosaic.map { "\(rigID)|\($0.gridKey)" } ?? rigID
    }

    /// Nothing worth keeping (an entry was added to a plan and removed again).
    public var isEmpty: Bool {
        logs.isEmpty && undatedHours <= 0 && goals.isEmpty && framings.isEmpty
            && notes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    public var datedHours: Double { logs.reduce(0) { $0 + $1.hours } }
    /// Every hour on the target: logged nights plus hours with no date.
    public var totalHours: Double { datedHours + undatedHours }

    public func hours(filter: ImagingFilter) -> Double { logs.filter { $0.filter == filter }.reduce(0) { $0 + $1.hours } }

    /// The logs a plan entry counts: the plan's rig and the entry's framing (single frame: logs without a panel;
    /// mosaic: logs with a panel on the same grid).
    public func logs(rigID: String, mosaic: MosaicSpec?) -> [HourLog] {
        let grid = mosaic?.gridKey
        return logs.filter { $0.rigID == rigID && (grid == nil ? $0.panel == nil : ($0.panel != nil && $0.grid == grid)) }
    }

    /// The rig and mosaic grid a project key names ("FRA400" or "FRA400|2x3").
    public static func projectParts(_ key: String) -> (rigID: String, grid: String?) {
        let parts = key.split(separator: "|", maxSplits: 1).map(String.init)
        return (parts.first ?? key, parts.count > 1 ? parts[1] : nil)
    }

    /// The logs that count for a project key: that rig, and a single frame or that grid's panels.
    public func logs(projectKey key: String) -> [HourLog] {
        let p = Self.projectParts(key)
        return logs.filter { $0.rigID == p.rigID && (p.grid == nil ? $0.panel == nil : ($0.panel != nil && $0.grid == p.grid)) }
    }

    /// A log already in the slot `new` would take, other than `old` itself (the editor warns before replacing it).
    public func conflict(for new: HourLog, replacing old: HourLog?) -> HourLog? {
        logs.first { $0.sameRecordSlot(as: new) && $0 != old }
    }

    /// Saves an edited or new log: removes `old` (when editing), then puts `new` in its slot, replacing any log
    /// that was there. A log with no hours is removed instead.
    public mutating func replaceLog(_ old: HourLog?, with new: HourLog) {
        if let old, let i = logs.firstIndex(of: old) { logs.remove(at: i) }
        logs.removeAll { $0.sameRecordSlot(as: new) }
        if new.hours > 0 {
            logs.append(new)
            sortLogs()
        }
    }

    public mutating func removeLog(_ log: HourLog) {
        if let i = logs.firstIndex(of: log) { logs.remove(at: i) }
    }

    /// Adds a log, summing into the slot when one is there already (moving logs from two plans that both logged
    /// the same night). The summed log keeps no subs count.
    mutating func addMerging(_ log: HourLog) {
        guard log.hours > 0 else { return }
        if let i = logs.firstIndex(where: { $0.sameRecordSlot(as: log) }) {
            logs[i].hours += log.hours
            logs[i].subs = nil
            logs[i].subSeconds = nil
        } else {
            logs.append(log)
        }
    }

    mutating func sortLogs() {
        logs.sort { a, b in
            if abs(a.night.timeIntervalSince(b.night)) >= 3600 { return a.night < b.night }
            return (a.rigID ?? "", a.panel ?? -1, a.filter?.rawValue ?? "") < (b.rigID ?? "", b.panel ?? -1, b.filter?.rawValue ?? "")
        }
    }
}
