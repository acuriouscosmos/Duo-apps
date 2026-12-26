import Foundation

/// The logbook (feature audit FS2): every logged night across all targets, and totals per target, filter, rig and
/// year. Plain functions over `UserLog`, so the screen only lays them out.
public enum Logbook {
    /// One log with the target it belongs to.
    public struct Line: Sendable, Equatable, Identifiable {
        public var targetID: String
        public var targetName: String
        public var log: HourLog

        public var id: String {
            "\(targetID)|\(Int(log.night.timeIntervalSince1970))|\(log.rigID ?? "")|\(log.filter?.rawValue ?? "")|\(log.panel ?? -1)|\(log.grid ?? "")"
        }
    }

    /// One night: its logs over all targets (none for a night with only a note), its note, and the hours in total.
    public struct Night: Sendable, Equatable, Identifiable {
        public var night: Date
        public var lines: [Line]
        public var note: String?
        public var hours: Double { lines.reduce(0) { $0 + $1.log.hours } }
        public var id: Date { night }
    }

    /// Hours under one heading (a filter, a rig, a year), largest first where it is a ranking.
    public struct Total: Sendable, Equatable, Identifiable {
        public var label: String
        public var hours: Double
        public var id: String { label }
    }

    /// One target's totals.
    public struct TargetTotals: Sendable, Equatable, Identifiable {
        public var targetID: String
        public var targetName: String
        public var hours: Double
        public var undatedHours: Double
        public var nights: Int
        public var lastNight: Date?
        public var byFilter: [Total]
        public var byRig: [Total]
        public var byYear: [Total]
        public var id: String { targetID }
    }

    static func name(_ id: String, _ r: TargetRecord) -> String { r.targetName.isEmpty ? id : r.targetName }

    /// Every night with a log or a note, newest first; within a night by target name, then rig, panel and filter.
    public static func nights(_ log: UserLog) -> [Night] {
        var lines: [Line] = []
        for (id, r) in log.records {
            for l in r.logs { lines.append(Line(targetID: id, targetName: name(id, r), log: l)) }
        }
        lines.sort { a, b in
            if abs(a.log.night.timeIntervalSince(b.log.night)) >= 3600 { return a.log.night > b.log.night }
            return (a.targetName, a.log.rigID ?? "", a.log.panel ?? -1, a.log.filter?.rawValue ?? "")
                < (b.targetName, b.log.rigID ?? "", b.log.panel ?? -1, b.log.filter?.rawValue ?? "")
        }
        var out: [Night] = []
        for line in lines {
            if let last = out.indices.last, abs(out[last].night.timeIntervalSince(line.log.night)) < 3600 {
                out[last].lines.append(line)
            } else {
                out.append(Night(night: line.log.night, lines: [line]))
            }
        }
        for note in log.nightNotes {
            if let i = out.firstIndex(where: { HourLog.sameNoon($0.night, note.night) }) {
                out[i].note = note.text
            } else {
                out.append(Night(night: note.night, lines: [], note: note.text))
            }
        }
        return out.sorted { $0.night > $1.night }
    }

    /// Hours per filter in display order (D1, D2, …), filters with no hours left out.
    static func byFilter(_ logs: [HourLog]) -> [Total] {
        var sums: [ImagingFilter: Double] = [:]
        for l in logs { if let f = l.filter { sums[f, default: 0] += l.hours } }
        let order = SNRModel.displayOrder + ImagingFilter.allCases.filter { !SNRModel.displayOrder.contains($0) }
        return order.compactMap { f in sums[f].map { Total(label: f.rawValue, hours: $0) } }
    }

    static func byRig(_ logs: [HourLog]) -> [Total] {
        var sums: [String: Double] = [:]
        for l in logs { sums[l.rigID ?? "No rig", default: 0] += l.hours }
        return sums.map { Total(label: $0.key, hours: $0.value) }.sorted { ($1.hours, $0.label) < ($0.hours, $1.label) }
    }

    /// Hours per calendar year of the night, newest year first.
    static func byYear(_ logs: [HourLog], timeZone: TimeZone) -> [Total] {
        var sums: [Int: Double] = [:]
        for l in logs { sums[NightMath.year(of: l.night, timeZone: timeZone), default: 0] += l.hours }
        return sums.sorted { $0.key > $1.key }.map { Total(label: String($0.key), hours: $0.value) }
    }

    static func nightCount(_ logs: [HourLog]) -> Int {
        var count = 0
        var last: Date?
        for l in logs.sorted(by: { $0.night < $1.night }) {
            if let p = last, abs(p.timeIntervalSince(l.night)) < 3600 { continue }
            count += 1
            last = l.night
        }
        return count
    }

    public static func totals(for id: String, record r: TargetRecord, timeZone: TimeZone) -> TargetTotals {
        TargetTotals(targetID: id, targetName: name(id, r), hours: r.totalHours, undatedHours: r.undatedHours,
                     nights: nightCount(r.logs), lastNight: r.logs.map(\.night).max(), byFilter: byFilter(r.logs),
                     byRig: byRig(r.logs), byYear: byYear(r.logs, timeZone: timeZone))
    }

    /// Targets with hours, the most recently shot first (targets with only undated hours last, by name).
    public static func targets(_ log: UserLog, timeZone: TimeZone) -> [TargetTotals] {
        log.records.filter { $0.value.totalHours > 0 }
            .map { totals(for: $0.key, record: $0.value, timeZone: timeZone) }
            .sorted { a, b in
                switch (a.lastNight, b.lastNight) {
                case (let x?, let y?): x != y ? x > y : a.targetName < b.targetName
                case (_?, nil): true
                case (nil, _?): false
                case (nil, nil): a.targetName < b.targetName
                }
            }
    }

    /// Totals over every target: all hours, nights, and hours per filter, rig and year.
    public struct Overall: Sendable, Equatable {
        public var hours: Double
        public var undatedHours: Double
        public var nights: Int
        public var targets: Int
        public var byFilter: [Total]
        public var byRig: [Total]
        public var byYear: [Total]
    }

    public static func overall(_ log: UserLog, timeZone: TimeZone) -> Overall {
        let logs = log.records.values.flatMap(\.logs)
        let undated = log.records.values.reduce(0) { $0 + $1.undatedHours }
        return Overall(hours: logs.reduce(0) { $0 + $1.hours } + undated, undatedHours: undated, nights: nightCount(logs),
                       targets: log.records.values.filter { $0.totalHours > 0 }.count, byFilter: byFilter(logs),
                       byRig: byRig(logs), byYear: byYear(logs, timeZone: timeZone))
    }

    static let csvHeader = "night,target,name,rig,filter,panel,grid,hours,subs,sub_seconds,moon_lit_percent,"
        + "moon_up_percent,moon_separation_deg,altitude_low_deg,altitude_high_deg,window_start,window_end,"
        + "window_is_plan_block,forecast_verdict,cloud_percent,transparency,seeing,night_note"

    /// Every logged night as CSV, oldest first, then one row per target for hours with no date (empty night). The
    /// night's note is on each of its rows; a night with only a note is a row with no target and no hours.
    /// Nights are the site's calendar date the evening started on; window times are ISO 8601 with the site's offset.
    public static func hoursCSV(_ log: UserLog, timeZone: TimeZone) -> String {
        let stamp = ISO8601DateFormatter()
        stamp.timeZone = timeZone
        stamp.formatOptions = [.withInternetDateTime]
        func num(_ v: Double?, _ format: String) -> String { v.map { String(format: format, $0) } ?? "" }
        var rows: [String] = []
        for night in nights(log).reversed() {
            if night.lines.isEmpty {
                rows.append(CSV.row([CSV.day(night.night, timeZone)] + Array(repeating: "", count: 21) + [night.note ?? ""]))
            }
            for line in night.lines {
                let l = line.log, c = l.conditions
                rows.append(CSV.row([
                    CSV.day(l.night, timeZone), line.targetID, line.targetName, l.rigID ?? "", l.filter?.rawValue ?? "",
                    l.panel.map { String($0 + 1) } ?? "", l.grid ?? "", String(format: "%.2f", l.hours),
                    l.subs.map(String.init) ?? "", num(l.subSeconds, "%.0f"),
                    num(c.map { $0.moonIllumination * 100 }, "%.0f"), num(c.map { $0.moonUpFraction * 100 }, "%.0f"),
                    num(c?.moonSeparation, "%.0f"), num(c?.altitudeLow, "%.0f"), num(c?.altitudeHigh, "%.0f"),
                    c?.windowStart.map(stamp.string(from:)) ?? "", c?.windowEnd.map(stamp.string(from:)) ?? "",
                    c.map { $0.fromPlanBlock ? "yes" : "no" } ?? "", c?.verdict?.rawValue ?? "",
                    num(c?.cloud, "%.0f"), num(c?.transparency, "%.1f"), num(c?.seeing, "%.1f"),
                    night.note ?? "",
                ]))
            }
        }
        for (id, r) in log.records.sorted(by: { $0.key < $1.key }) where r.undatedHours > 0 {
            rows.append(CSV.row(["", id, name(id, r), "", "", "", "", String(format: "%.2f", r.undatedHours)]
                                + Array(repeating: "", count: 15)))
        }
        return ([csvHeader] + rows).joined(separator: "\n") + "\n"
    }
}
