import Foundation

/// The user's own records, stored as JSON beside the settings: plans, a record per target (logged nights, goals,
/// notes, framing) and integration results.
///
/// Saved format 2 (feature audit FS1, 2026-12-21). Before it, hours lived in `PlanEntry.logs` and in one undated
/// number per target (`manualHours`); deleting a plan deleted its hours. A file without `schema` is read in the
/// old shape and moved across (`migrate`): every log goes to its target's record with the plan's rig, and
/// `manualHours` becomes the record's `undatedHours`. The app writes format 2 to a new file name and never
/// changes the old file, so an older build cannot drop the records.
/// Calibration entries from older versions are ignored (Jake removed calibration, 2026-12-17). The spec says
/// SwiftData; JSON keeps it in PlannerCore and testable, and the widgets get what they need from the feed.
public struct UserLog: Codable, Sendable, Equatable {
    public static let currentSchema = 2

    private var storedPlans: [Plan] = []
    private var storedRecords: [String: TargetRecord] = [:]
    /// Measured results of finished integrations (record only; nothing reads them for estimates).
    public var results: [IntegrationResult] = []
    /// Notes on whole nights, oldest first, one per night. Change them through `saveNightNote` and `removeNightNote`.
    /// Not in files written before 2026-12-26; the format number is unchanged, so an older build still reads the file
    /// (and drops the notes when it next saves).
    public internal(set) var nightNotes: [NightNote] = []

    /// Plans. Each entry's `logs` are filled from the target's record after every change, so plan code reads hours
    /// as before.
    public var plans: [Plan] {
        get { storedPlans }
        set {
            storedPlans = newValue
            sync()
        }
    }

    /// The record of each target, by target id. Change it through the methods below.
    public var records: [String: TargetRecord] { storedRecords }

    public init() {}

    enum CodingKeys: String, CodingKey { case schema, plans, records, manualHours, results, nightNotes }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        // Lenient reads (recovery after a failed strict read, see SafeStore) drop the plans or results that fail.
        let l = decoder.isLenient
        let schema = try c.field(Int.self, .schema, lenient: l) ?? 1
        if schema > Self.currentSchema, !l {
            throw DecodingError.dataCorruptedError(forKey: .schema, in: c,
                                                   debugDescription: "Saved by a newer version of the app (format \(schema))")
        }
        let plans = try c.list(Plan.self, .plans, lenient: l) ?? []
        results = try c.list(IntegrationResult.self, .results, lenient: l) ?? []
        nightNotes = try c.list(NightNote.self, .nightNotes, lenient: l) ?? []
        if schema >= 2 {
            storedRecords = try c.dict(TargetRecord.self, .records, lenient: l) ?? [:]
        } else {
            let manual = try c.dict(Double.self, .manualHours, lenient: l) ?? [:]
            storedRecords = Self.migrate(plans: plans, manualHours: manual)
        }
        storedPlans = plans
        sync()
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(Self.currentSchema, forKey: .schema)
        // An entry's logs are a copy of the record's: written empty so the file holds each hour once.
        var bare = storedPlans
        for i in bare.indices { for j in bare[i].entries.indices { bare[i].entries[j].logs = [] } }
        try c.encode(bare, forKey: .plans)
        try c.encode(storedRecords, forKey: .records)
        try c.encode(results, forKey: .results)
        try c.encode(nightNotes, forKey: .nightNotes)
    }

    // MARK: Moving a file from before the record

    /// Builds the records from plans that still hold their own logs, and the old undated hours per target.
    /// Every hour is kept: the total per target and per filter is the same before and after. Two plans that both
    /// logged the same target, night, filter, rig and panel are added together.
    static func migrate(plans: [Plan], manualHours: [String: Double]) -> [String: TargetRecord] {
        var records: [String: TargetRecord] = [:]
        for plan in plans.sorted(by: { $0.created < $1.created }) {
            for entry in plan.entries {
                var r = records[entry.targetID] ?? TargetRecord(targetName: entry.targetName)
                for log in entry.logs {
                    var moved = log
                    moved.filter = log.filter ?? entry.filter
                    moved.rigID = log.rigID ?? plan.rigID
                    moved.grid = log.panel != nil ? (log.grid ?? entry.mosaic?.gridKey) : nil
                    r.addMerging(moved)
                }
                r.sortLogs()
                records[entry.targetID] = r
            }
        }
        for (id, hours) in manualHours where hours > 0 {
            var r = records[id] ?? TargetRecord()
            r.undatedHours = hours
            records[id] = r
        }
        return records
    }

    // MARK: Keeping plans and records in step

    /// Priority when two plans hold the same target: finished < paused < active, then the newer plan.
    private static func rank(_ p: Plan) -> Int {
        switch p.status {
        case .finished: 0
        case .paused: 1
        case .active: 2
        }
    }

    /// After any change: records learn the goals and framing of the plans' entries (the active plan last, so it
    /// wins; a finished plan only fills gaps), and every entry's `logs` are refilled from its target's record.
    private mutating func sync() {
        let order = storedPlans.sorted { (Self.rank($0), $0.created) < (Self.rank($1), $1.created) }
        for plan in order {
            for e in plan.entries {
                var r = storedRecords[e.targetID] ?? TargetRecord(targetName: e.targetName)
                if !e.targetName.isEmpty { r.targetName = e.targetName }
                let key = TargetRecord.projectKey(rigID: plan.rigID, mosaic: e.mosaic)
                if let goals = e.hourGoals, !goals.isEmpty, plan.status != .finished || r.goals[key] == nil {
                    r.goals[key] = goals
                }
                let framing = SavedFraming(e)
                if framing.isCustom, plan.status != .finished || r.framings[plan.rigID] == nil {
                    r.framings[plan.rigID] = framing
                }
                storedRecords[e.targetID] = r
            }
        }
        // A record with nothing in it is kept only while its target is in a plan.
        let planned = Set(storedPlans.flatMap { $0.entries.map(\.targetID) })
        storedRecords = storedRecords.filter { !$0.value.isEmpty || planned.contains($0.key) }
        for i in storedPlans.indices {
            for j in storedPlans[i].entries.indices {
                let e = storedPlans[i].entries[j]
                storedPlans[i].entries[j].logs = storedRecords[e.targetID]?
                    .logs(rigID: storedPlans[i].rigID, mosaic: e.mosaic) ?? []
            }
        }
    }

    // MARK: Changing a target's record

    /// Changes one target's record (made if missing, dropped if left empty) and refills the plans' copies.
    public mutating func updateRecord(_ targetID: String, name: String? = nil, _ change: (inout TargetRecord) -> Void) {
        var r = storedRecords[targetID] ?? TargetRecord()
        if let name, !name.isEmpty { r.targetName = name }
        change(&r)
        let inPlan = storedPlans.contains { $0.entries.contains { $0.targetID == targetID } }
        storedRecords[targetID] = r.isEmpty && !inPlan ? nil : r
        sync()
    }

    /// Saves a new or edited log on a target (any night, rig, filter and panel); replaces whatever was in that slot.
    public mutating func saveLog(_ new: HourLog, replacing old: HourLog?, target: String, name: String? = nil) {
        updateRecord(target, name: name) { $0.replaceLog(old, with: new) }
    }

    public mutating func removeLog(_ log: HourLog, target: String) {
        updateRecord(target) { $0.removeLog(log) }
    }

    /// Sets the hours in one slot (the slot is `slot`'s night, rig, filter, panel and grid); 0 removes the log.
    /// A log already there keeps its conditions unless `slot` brings its own.
    public mutating func setHours(_ hours: Double, slot: HourLog, target: String, name: String? = nil) {
        updateRecord(target, name: name) { r in
            var new = slot
            new.hours = hours
            new.subs = nil
            new.subSeconds = nil
            if new.conditions == nil { new.conditions = r.logs.first { $0.sameRecordSlot(as: slot) }?.conditions }
            r.replaceLog(nil, with: new)
        }
    }

    public func conflict(for new: HourLog, replacing old: HourLog?, target: String) -> HourLog? {
        storedRecords[target]?.conflict(for: new, replacing: old)
    }

    // MARK: Reading

    /// Hours logged for a target with one filter (hours with no date carry no filter).
    public func loggedHours(for targetID: String, filter: ImagingFilter) -> Double {
        storedRecords[targetID]?.hours(filter: filter) ?? 0
    }

    /// Every hour on a target: logged nights plus hours with no date.
    public func loggedHours(for targetID: String) -> Double { storedRecords[targetID]?.totalHours ?? 0 }

    /// The hour goals last set for a target with this rig and framing, to start a new plan entry from.
    public func rememberedGoals(for targetID: String, rigID: String, mosaic: MosaicSpec?) -> [String: Double]? {
        storedRecords[targetID]?.goals[TargetRecord.projectKey(rigID: rigID, mosaic: mosaic)].flatMap { $0.isEmpty ? nil : $0 }
    }

    /// The custom framing last used on a target with this rig (feature audit FS6).
    public func rememberedFraming(for targetID: String, rigID: String) -> SavedFraming? {
        storedRecords[targetID]?.framings[rigID].flatMap { $0.isCustom ? $0 : nil }
    }

    /// Results as CSV, oldest first, for keeping or analysing elsewhere. Dates are the site's calendar days
    /// (code audit C4: they were UTC days, a day late for an evening entry).
    public func resultsCSV(timeZone: TimeZone) -> String {
        let rows = results.sorted { $0.date < $1.date }.map { r in
            CSV.row([CSV.day(r.date, timeZone), r.targetID, r.targetName, r.rigID, r.filter.rawValue,
                     String(format: "%.2f", r.snrDB), String(format: "%.2f", r.hours), r.note])
        }
        return (["date,target,name,rig,filter,snr_db,hours,note"] + rows).joined(separator: "\n") + "\n"
    }

    public var activePlan: Plan? { storedPlans.first { $0.status == .active } }

    /// Makes `plan` the one active plan (others that were active are paused).
    public mutating func activate(_ id: UUID) {
        var all = storedPlans
        for i in all.indices {
            if all[i].id == id { all[i].status = .active }
            else if all[i].status == .active { all[i].status = .paused }
        }
        plans = all
    }

    /// Empty when the file is missing or unreadable. The app uses `loadSafely`, which keeps an unreadable file.
    public static func load(from url: URL) -> UserLog {
        guard let data = try? Data(contentsOf: url) else { return UserLog() }
        return (try? SafeStore.decoder(lenient: false).decode(UserLog.self, from: data)) ?? UserLog()
    }

    /// Reads the file; a file that fails a strict read is copied to `keepIn` and reported (audit B1).
    public static func loadSafely(from url: URL, keepIn: URL, now: Date = .now) -> LoadOutcome<UserLog> {
        SafeStore.load(UserLog.self, from: url, keepIn: keepIn, empty: UserLog(), now: now)
    }

    public func save(to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try SafeStore.encoder().encode(self).write(to: url, options: .atomic)
    }
}

/// CSV fields: quoted when they hold a comma, a quote or a line break (code audit C4).
public enum CSV {
    public static func field(_ s: String) -> String {
        guard s.contains(where: { $0 == "," || $0 == "\"" || $0.isNewline }) else { return s }
        return "\"" + s.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }

    public static func row(_ fields: [String]) -> String { fields.map(field).joined(separator: ",") }

    /// "2026-12-20" in a time zone.
    public static func day(_ date: Date, _ timeZone: TimeZone) -> String {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = timeZone
        let c = cal.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }
}
