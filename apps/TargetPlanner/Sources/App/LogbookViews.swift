import CoreTransferable
import PlannerCore
import SwiftUI
import UniformTypeIdentifiers

/// The Logbook tab (feature audit FS2): every logged night across all targets, totals per target, filter, rig and
/// year, the integration results, and CSV files of both. Hours can be logged here for any target, with or without
/// a plan. All of it reads the per-target records (FS1); the arithmetic is `Logbook` in PlannerCore.
struct LogbookView: View {
    @Environment(AppModel.self) private var model

    enum Page: String, CaseIterable, Identifiable {
        case nights = "Nights", targets = "Targets", results = "Results"
        var id: String { rawValue }
    }

    @State private var page = Page.nights
    @State private var path = NavigationPath()
    @State private var picking = false
    @State private var picked: String?
    @State private var adding: LogTarget?
    @State private var editing: LineEdit?
    @State private var deleting: LogRef?
    @State private var removingResult: IntegrationResult?
    @State private var noting: NoteEdit?
    @State private var deletingNote: NightNote?

    var body: some View {
        NavigationStack(path: $path) {
            List {
                if let note = model.recordUpgradeNote {
                    Section {
                        VStack(alignment: .leading, spacing: 6) {
                            Label("Your hours now belong to their targets", systemImage: "checkmark.seal")
                                .font(.headline)
                            Text(note).font(.callout).foregroundStyle(.secondary)
                            Button("Got it") { model.recordUpgradeNote = nil }.buttonStyle(.borderless)
                        }
                    }
                }
                Section {
                    Picker("Show", selection: $page) {
                        ForEach(Page.allCases) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets())
                }
                switch page {
                case .nights: nightsPage
                case .targets: targetsPage
                case .results:
                    Section {
                        AllResultsRows(removing: $removingResult)
                    } footer: {
                        Text("Signal-to-noise of finished integrations from PixInsight, kept with their hours. Record only.")
                    }
                }
            }
            .appBackground()
            .navigationTitle("Logbook")
            .navigationDestination(for: RecordRoute.self) { TargetRecordView(targetID: $0.targetID) }
            .navigationDestination(for: String.self) { TargetDetailView(id: $0) }
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        ShareLink(item: CSVFile(name: "Target Planner hours.csv",
                                                text: Logbook.hoursCSV(model.userLog, timeZone: model.timeZone)),
                                  preview: SharePreview("Logged hours (CSV)")) {
                            Label("Share logged hours (CSV)", systemImage: "tablecells")
                        }
                        ShareLink(item: CSVFile(name: "Target Planner integration results.csv",
                                                text: model.userLog.resultsCSV(timeZone: model.timeZone)),
                                  preview: SharePreview("Integration results (CSV)")) {
                            Label("Share integration results (CSV)", systemImage: "waveform.path.ecg")
                        }
                    } label: {
                        Label("Share", systemImage: "square.and.arrow.up")
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button("Log hours", systemImage: "clock") { picking = true }
                        Button("Add a night note", systemImage: "note.text") {
                            noting = NoteEdit(night: model.logNight(), original: nil)
                        }
                    } label: {
                        Label("Add", systemImage: "plus")
                    }
                }
                SettingsToolbarItem(model: model)
            }
            .sheet(isPresented: $picking, onDismiss: {
                // The editor opens once the picker has closed (one sheet at a time).
                if let id = picked { adding = LogTarget(id: id) }
                picked = nil
            }) {
                LogTargetPicker { id in
                    picked = id
                    picking = false
                }
            }
            .sheet(item: $adding) { target in
                HourLogEditor(targetID: target.id, original: nil)
            }
            .sheet(item: $editing) { edit in
                HourLogEditor(targetID: edit.targetID, original: edit.log)
            }
            .deleteLogDialog($deleting)
            .removeResultDialog($removingResult)
            .nightNoteSheets(editing: $noting, deleting: $deletingNote)
            .task { await applyScene() }
        }
    }

    // MARK: Nights

    @ViewBuilder private var nightsPage: some View {
        let nights = Logbook.nights(model.userLog)
        let all = Logbook.overall(model.userLog, timeZone: model.timeZone)
        if all.hours <= 0 {
            Section {
                Text("Nothing logged yet. Log hours on the Plan tab, on a target's page, or with the plus button here.")
                    .foregroundStyle(.secondary)
            }
        } else {
            Section {
                OverallTotals(all: all)
            } footer: {
                Text("Tap a row to correct it. Each night keeps the Moon, the target's altitude and the forecast as they were.")
            }
        }
        ForEach(nights) { night in
            Section {
                if let text = night.note {
                    NightNoteRow(note: NightNote(night: night.night, text: text), editing: $noting, deleting: $deletingNote)
                }
                ForEach(night.lines) { line in
                    Button { editing = LineEdit(targetID: line.targetID, log: line.log) } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            LogRow(log: line.log, panelNumber: model.panelNumber(targetID: line.targetID, log: line.log), showsRig: true, title: line.targetName)
                            if let k = line.log.conditions {
                                Text([k.moonText, k.forecastText].compactMap { $0 }.joined(separator: " · "))
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                    .foregroundStyle(.primary)
                    .swipeActions {
                        Button("Delete", role: .destructive) { deleting = LogRef(targetID: line.targetID, log: line.log) }
                    }
                }
            } header: {
                HStack {
                    Text("Night of " + model.day(night.night, format: "EEE d MMM yyyy"))
                    Spacer()
                    if !night.lines.isEmpty {
                        Text(String(format: "%.2f hours", night.hours)).monospacedDigit()
                    }
                    if night.note == nil {
                        Button { noting = NoteEdit(night: night.night, original: nil) } label: {
                            Image(systemName: "note.text.badge.plus").padding(.leading, 8).contentShape(.rect)
                        }
                        .buttonStyle(.borderless)
                        .accessibilityLabel("Add a note to this night")
                    }
                }
            }
        }
    }

    // MARK: Targets

    @ViewBuilder private var targetsPage: some View {
        let targets = Logbook.targets(model.userLog, timeZone: model.timeZone)
        if targets.isEmpty {
            Section {
                Text("Targets appear here once they have hours.").foregroundStyle(.secondary)
            }
        }
        Section {
            ForEach(targets) { t in
                NavigationLink(value: RecordRoute(targetID: t.targetID)) {
                    HStack(alignment: .firstTextBaseline) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(t.targetName).font(.headline)
                            Text(model.recordSummary(t)).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Text(String(format: "%.2f hours", t.hours)).monospacedDigit()
                    }
                }
            }
        } footer: {
            if !targets.isEmpty { Text("Most recently imaged first.") }
        }
    }

    /// CI screenshots (simulator only): -logbookScene nights | targets | record | editor | note | newnote, on sample
    /// hours.
    private func applyScene() async {
        #if targetEnvironment(simulator)
        guard let scene = UserDefaults.standard.string(forKey: "logbookScene") else { return }
        for _ in 0..<120 where model.catalog == nil { try? await Task.sleep(for: .milliseconds(250)) }
        let ids = model.seedSampleRecord()
        if scene == "watch" || scene == "mytargets" { model.seedSampleProjects() }
        switch scene {
        case "targets": page = .targets
        case "results": page = .results
        case "record": if let id = ids.first { path.append(RecordRoute(targetID: id)) }
        case "editor":
            if let id = ids.first, let log = model.userLog.records[id]?.logs.first { editing = LineEdit(targetID: id, log: log) }
        case "note":
            if let note = model.userLog.nightNotes.last { noting = NoteEdit(night: note.night, original: note) }
        case "newnote": noting = NoteEdit(night: model.logNight(), original: nil)
        default: break
        }
        #endif
    }
}

struct RecordRoute: Hashable {
    let targetID: String
}

struct LogTarget: Identifiable {
    let id: String
}

/// A log being corrected from a list that mixes targets.
struct LineEdit: Identifiable {
    let id = UUID()
    let targetID: String
    let log: HourLog
}

/// A CSV handed to the share sheet as a named file.
nonisolated struct CSVFile: Transferable, Sendable {
    let name: String
    let text: String

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(exportedContentType: .commaSeparatedText) { file in
            let url = FileManager.default.temporaryDirectory.appending(path: file.name)
            try file.text.write(to: url, atomically: true, encoding: .utf8)
            return SentTransferredFile(url)
        }
    }
}

/// All hours, and how they split by filter, rig and year.
struct OverallTotals: View {
    let all: Logbook.Overall

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline) {
                Text(String(format: "%.2f hours", all.hours)).font(.title2.bold().monospacedDigit())
                Spacer()
                Text("\(all.nights) \(all.nights == 1 ? "night" : "nights") · \(all.targets) \(all.targets == 1 ? "target" : "targets")")
                    .font(.callout).foregroundStyle(.secondary)
            }
            TotalsLine(totals: all.byFilter)
            if all.byRig.count > 1 { TotalsLine(totals: all.byRig) }
            if all.byYear.count > 1 { TotalsLine(totals: all.byYear) }
            if all.undatedHours > 0 {
                Text(String(format: "Includes %.2f hours with no date.", all.undatedHours))
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 2)
    }
}

/// "D1 12.50 · D2 4.00"
struct TotalsLine: View {
    let totals: [Logbook.Total]

    var body: some View {
        if !totals.isEmpty {
            Text(totals.map { "\($0.label) " + String(format: "%.2f", $0.hours) }.joined(separator: " · "))
                .font(.callout.monospacedDigit()).foregroundStyle(.secondary)
        }
    }
}

extension AppModel {
    /// "3 nights, last 14 Dec 2026 · D1 6.50 · D2 2.00"
    func recordSummary(_ t: Logbook.TargetTotals) -> String {
        var parts: [String] = []
        if t.nights > 0 {
            parts.append("\(t.nights) \(t.nights == 1 ? "night" : "nights")"
                         + (t.lastNight.map { ", last " + day($0, format: "d MMM yyyy") } ?? ""))
        }
        parts += t.byFilter.map { "\($0.label) " + String(format: "%.2f", $0.hours) }
        if t.undatedHours > 0 { parts.append(String(format: "no date %.2f", t.undatedHours)) }
        return parts.joined(separator: " · ")
    }

    /// The shooting-order number of a mosaic log's panel, when that grid is still planned for the target.
    func panelNumber(targetID: String, log: HourLog) -> Int? {
        guard let panel = log.panel, let rig = log.rigID,
              let spec = plannedMosaic(targetID: targetID, rigID: rig), spec.gridKey == log.grid else { return nil }
        return panelNumbers(targetID: targetID, spec: spec, rigID: rig)[panel]
    }

    #if targetEnvironment(simulator)
    /// Sample hours for CI screenshots: three targets over the last nights, two rigs, three filters. Only when
    /// nothing is logged yet, and only in the simulator.
    func seedSampleRecord() -> [String] {
        guard let catalog else { return [] }
        let wanted = ["NGC7000", "M42", "IC1396", "M31"].compactMap { target($0) }
        let targets = Array((wanted.count >= 3 ? wanted : Array(catalog.targets.prefix(3))).prefix(3))
        guard userLog.records.isEmpty, targets.count == 3 else { return targets.map(\.id) }
        let rigs = settings.rigs.map(\.id)
        func night(_ back: Int) -> Date { NightMath.noon(logNight(), addingNights: -back, timeZone: timeZone) }
        let rigA = rigs.first ?? "FRA400", rigB = rigs.dropFirst().first ?? rigA
        saveLog(HourLog(night: night(0), hours: 3.5, filter: .d1, rigID: rigA), replacing: nil, target: targets[0].id)
        saveLog(HourLog(night: night(0), hours: 1.25, filter: .d2, rigID: rigA), replacing: nil, target: targets[0].id)
        saveLog(HourLog(night: night(1), subs: 27, subSeconds: 600, filter: .d1, rigID: rigA), replacing: nil, target: targets[0].id)
        saveLog(HourLog(night: night(1), hours: 2, filter: .uvIRCut, rigID: rigB), replacing: nil, target: targets[1].id)
        saveLog(HourLog(night: night(4), hours: 5.25, filter: .d1, rigID: rigA), replacing: nil, target: targets[2].id)
        saveLog(HourLog(night: night(9), hours: 4, filter: .d2, rigID: rigA), replacing: nil, target: targets[0].id)
        var log = userLog
        log.updateRecord(targets[0].id, name: targets[0].displayName) {
            $0.undatedHours = 6
            $0.notes = "Camera at 90 degrees. Sulfur is faint on the east side; give D2 more hours next season."
        }
        log.results.append(IntegrationResult(date: night(0), targetID: targets[0].id, targetName: targets[0].displayName,
                                             rigID: rigA, filter: .d1, snrDB: 31.42, hours: 12.5, note: "600 second subs"))
        log.saveNightNote("Meridian flip failed at 2:10 AM while I was asleep. The mount got lost and pointed at the ground.",
                          on: night(0), replacing: nil)
        log.saveNightNote("Cloud all night, nothing shot.", on: night(2), replacing: nil)
        userLog = log
        return targets.map(\.id)
    }

    /// Sample statuses and a plan with hour goals for the project watch scenes (simulator only).
    func seedSampleProjects() {
        let ids = seedSampleRecord()
        // Not `settings.flags.isEmpty`: the sample hours already set In progress (status follows logged hours), and
        // with that guard the sample plan was never made (seen in run 259: "No active plan" in every Plan scene).
        guard ids.count == 3, let first = target(ids[0]), let third = target(ids[2]) else { return }
        if userLog.plans.isEmpty {
            savePlan(name: "", entries: [PlanEntry(targetID: first.id, targetName: first.displayName, filter: .d1),
                                         PlanEntry(targetID: third.id, targetName: third.displayName, filter: .d1)], nights: 5)
            if let plan = userLog.activePlan {
                updatePlan(plan.id) { $0.entries[0].hourGoals = ["D1": 12, "D2": 6, "UV/IR cut": 4, "IR pass": 4]; $0.entries[1].hourGoals = ["D1": 5] }
            }
        }
        settings.flags = [ids[0]: .inProgress, ids[1]: .shortlist, ids[2]: .inProgress, "M33": .done, "M45": .skip]
    }

    /// A sample run as the active plan (simulator only): two targets and a standby, 30 nights, order chosen each night, no
    /// goals.
    func seedSampleRun() {
        // Launch argument -samplePlan goals: the plan Jake runs since 2026-12-21, kept until its hours are reached.
        if UserDefaults.standard.string(forKey: "samplePlan") == "goals", let t = target("LBN797") {
            guard !userLog.plans.contains(where: { $0.name == "Goal hours" }) else { return }
            var e = PlanEntry(targetID: t.id, targetName: t.displayName, filter: .d1)
            e.hourGoals = ["D1": 6, "D2": 24, "UV/IR cut": 12, "IR pass": 12]
            savePlan(name: "Goal hours", entries: [e], nights: 5)
            return
        }
        // -samplePlan ranges: the same run with hour goals, for its likely finish.
        let goals = UserDefaults.standard.string(forKey: "samplePlan") == "ranges", name = goals ? "Winter goals" : "Winter run"
        guard !userLog.plans.contains(where: { $0.name == name }) else { return }
        let wanted: [(String, [ImagingFilter])] = [("LDN1622", [.uvIRCut, .irPass]), ("IC443", [.d1, .d2]), ("NGC7000", [.d1])]
        let entries = wanted.compactMap { id, filters -> PlanEntry? in
            guard let t = target(id) else { return nil }
            var e = PlanEntry(targetID: id, targetName: t.displayName, filter: filters[0])
            e.chosenFilters = filters
            if id == "NGC7000" { e.standby = true } else if goals { for f in filters { e.setGoal(12, for: f) } }
            return e
        }
        savePlan(name: name, entries: entries, nights: 30, untilGoals: false, orderEachNight: true)
    }
    #endif
}

/// Pick the target a night is logged for: the ones in plans and in the logbook first, then a catalog search.
struct LogTargetPicker: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let onPick: (String) -> Void
    @State private var search = ""

    var body: some View {
        NavigationStack {
            List {
                if search.trimmingCharacters(in: .whitespaces).count < 2 {
                    Section("In your plans and logbook") {
                        if known.isEmpty {
                            Text("Search for a target by name.").foregroundStyle(.secondary)
                        }
                        ForEach(known, id: \.id) { item in
                            Button(item.name) { onPick(item.id) }.foregroundStyle(.primary)
                        }
                    }
                } else {
                    let found = model.searchCatalog(search)
                    if found.isEmpty { ContentUnavailableView.search(text: search) }
                    ForEach(found) { t in
                        Button { onPick(t.id) } label: {
                            HStack(spacing: 6) {
                                KindIcon(kind: t.kind)
                                Text(t.displayName)
                                if let name = t.commonName { Text(name).foregroundStyle(.secondary).lineLimit(1) }
                            }
                        }
                        .foregroundStyle(.primary)
                    }
                }
            }
            .appBackground()
            .searchable(text: $search, placement: .navigationBarDrawer(displayMode: .always), prompt: "Name or alias")
            .navigationTitle("Log a night for")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        }
    }

    /// Targets of the plans that aren't finished (active first), then every target with a record, by name.
    private var known: [(id: String, name: String)] {
        var seen = Set<String>()
        var out: [(id: String, name: String)] = []
        let plans = model.userLog.plans.filter { $0.status != .finished }
            .sorted { ($0.status == .active ? 0 : 1) < ($1.status == .active ? 0 : 1) }
        for e in plans.flatMap(\.entries) where seen.insert(e.targetID).inserted {
            out.append((e.targetID, model.recordDisplayName(e.targetID)))
        }
        let rest = model.userLog.records.keys.filter { !seen.contains($0) }
            .map { (id: $0, name: model.recordDisplayName($0)) }.sorted { $0.name < $1.name }
        return out + rest
    }
}

/// Everything kept about one target (feature audit FS1, FS2, FS5, FS6): totals, hours with no date, every night
/// with its conditions, remembered hour goals and framing, integration results and notes.
struct TargetRecordView: View {
    @Environment(AppModel.self) private var model
    let targetID: String
    /// Off inside a sheet over the target's own page.
    var linksToTarget = true
    @State private var noting: NoteEdit?
    @State private var deletingNote: NightNote?
    @State private var editing: LogEdit?
    @State private var deleting: LogRef?
    @State private var removingResult: IntegrationResult?

    var body: some View {
        let record = model.userLog.records[targetID] ?? TargetRecord()
        let totals = Logbook.totals(for: targetID, record: record, timeZone: model.timeZone)
        List {
            Section {
                LabeledContent("All hours", value: String(format: "%.2f hours", totals.hours)).monospacedDigit().font(.headline)
                ForEach(totals.byFilter) { LabeledContent($0.label, value: String(format: "%.2f hours", $0.hours)).monospacedDigit() }
                if totals.byRig.count > 1 { TotalsLine(totals: totals.byRig) }
                if totals.byYear.count > 1 { TotalsLine(totals: totals.byYear) }
                Button("Log a night", systemImage: "plus.circle") { editing = LogEdit(log: nil) }
            } header: {
                Text("\(totals.nights) \(totals.nights == 1 ? "night" : "nights") logged")
            }
            Section {
                Stepper(value: Binding(get: { record.undatedHours }, set: { setUndated($0) }), in: 0...500, step: 0.25) {
                    Text("Hours with no date: \(record.undatedHours, specifier: "%.2f")").monospacedDigit()
                }
            } footer: {
                Text("For hours captured before you logged nights here. They count in the totals, not toward a plan's hour goals.")
            }
            ForEach(nights(record), id: \.night) { group in
                Section("Night of " + model.day(group.night, format: "EEE d MMM yyyy")) {
                    if let text = model.userLog.nightNote(on: group.night) {
                        NightNoteRow(note: NightNote(night: group.night, text: text), editing: $noting, deleting: $deletingNote)
                    }
                    ForEach(group.logs, id: \.self) { log in
                        Button { editing = LogEdit(log: log) } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                LogRow(log: log, panelNumber: model.panelNumber(targetID: targetID, log: log), showsRig: true)
                                if let k = log.conditions { ConditionsLines(conditions: k) }
                            }
                        }
                        .foregroundStyle(.primary)
                        .swipeActions {
                            Button("Delete", role: .destructive) { deleting = LogRef(targetID: targetID, log: log) }
                        }
                    }
                }
            }
            remembered(record)
            Section("Notes") { RecordNotesField(targetID: targetID) }
            if linksToTarget {
                Section {
                    TargetRecordResults(targetID: targetID, removing: $removingResult)
                } header: {
                    Text("Integration results")
                }
                if model.target(targetID) != nil {
                    Section { NavigationLink("Open the target's page", value: targetID) }
                }
            }
        }
        .appBackground()
        .navigationTitle(model.recordDisplayName(targetID))
        .navigationBarTitleDisplayMode(.inline)
        .sheet(item: $editing) { edit in
            HourLogEditor(targetID: targetID, original: edit.log)
        }
        .deleteLogDialog($deleting)
        .removeResultDialog($removingResult)
        .nightNoteSheets(editing: $noting, deleting: $deletingNote)
    }

    /// The record's logs by night, newest first.
    private func nights(_ record: TargetRecord) -> [(night: Date, logs: [HourLog])] {
        var out: [(night: Date, logs: [HourLog])] = []
        for log in record.logs.sorted(by: { $0.night > $1.night }) {
            if let last = out.indices.last, HourLog.sameNoon(out[last].night, log.night) {
                out[last].logs.append(log)
            } else {
                out.append((log.night, [log]))
            }
        }
        return out
    }

    private func setUndated(_ hours: Double) {
        var log = model.userLog
        log.updateRecord(targetID, name: model.recordName(targetID)) { $0.undatedHours = max(hours, 0) }
        model.userLog = log
    }

    /// The hour goals and framing a new plan entry starts from.
    @ViewBuilder private func remembered(_ record: TargetRecord) -> some View {
        let goals = record.goals.filter { !$0.value.isEmpty }.sorted { $0.key < $1.key }
        let framings = record.framings.filter { $0.value.isCustom }.sorted { $0.key < $1.key }
        if !goals.isEmpty || !framings.isEmpty {
            Section {
                ForEach(goals, id: \.key) { item in
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Hour goals, " + Self.projectName(item.key))
                        Text(Self.goalsText(item.value)).font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                    }
                }
                ForEach(framings, id: \.key) { item in
                    LabeledContent("Last framing, \(item.key)", value: item.value.label)
                }
            } header: {
                Text("Remembered for the next plan")
            } footer: {
                Text("A new plan entry for this target starts from these. Change goals on the Plan tab, under Goals.")
            }
        }
    }

    /// "FRA400" or "FRA400, 2 × 3 mosaic" from a record's project key ("FRA400|2x3" is rows x columns).
    static func projectName(_ key: String) -> String {
        let parts = key.split(separator: "|", maxSplits: 1).map(String.init)
        guard parts.count == 2 else { return key }
        let grid = parts[1].split(separator: "x").map(String.init)
        return grid.count == 2 ? "\(parts[0]), \(grid[1]) × \(grid[0]) mosaic" : "\(parts[0]), \(parts[1]) mosaic"
    }

    static func goalsText(_ byFilter: [String: Double]) -> String {
        let order = SNRModel.displayOrder + ImagingFilter.allCases.filter { !SNRModel.displayOrder.contains($0) }
        return order.compactMap { f in byFilter[f.rawValue].map { "\(f.rawValue) " + String(format: "%.1f hours", $0) } }
            .joined(separator: " · ")
    }
}

/// One target's integration results inside its record.
struct TargetRecordResults: View {
    @Environment(AppModel.self) private var model
    let targetID: String
    @Binding var removing: IntegrationResult?

    var body: some View {
        let mine = model.userLog.results.filter { $0.targetID == targetID }.sorted { $0.date > $1.date }
        if mine.isEmpty {
            Text("None yet. Add them on the target's page.").foregroundStyle(.secondary)
        }
        ForEach(mine) { r in
            ResultRow(result: r, showTarget: false)
                .swipeActions {
                    Button("Remove", role: .destructive) { removing = r }
                }
        }
    }
}
