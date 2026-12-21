import PlannerCore
import SwiftUI

/// Audit F9 (package 5): every night's hours for one plan entry, newest night first, with totals per filter and,
/// for a mosaic, per panel. Any night can be added, corrected or removed; hours can be entered as subs × seconds.
/// Since the record (feature audit FS1) the hours belong to the target: this sheet shows the ones that count for
/// the entry (the plan's rig, the entry's framing), whichever plan they were logged in.
struct HourLogSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let planID: UUID
    let entryID: UUID
    @State private var editing: LogEdit?
    @State private var deleting: LogRef?

    var body: some View {
        NavigationStack {
            List {
                if let plan = model.userLog.plans.first(where: { $0.id == planID }),
                   let entry = plan.entries.first(where: { $0.id == entryID }) {
                    Section {
                        Button("Add hours for a night", systemImage: "plus.circle") { editing = LogEdit(log: nil) }
                        ForEach(entry.hoursByFilter, id: \.filter) { f in
                            LabeledContent(f.filter.rawValue, value: String(format: "%.2f hours", f.logged)
                                           + (f.goal.map { String(format: " of %.1f", $0) } ?? ""))
                                .monospacedDigit()
                        }
                    } header: {
                        Text(entry.displayName)
                    } footer: {
                        Text(footer(entry, plan: plan))
                    }
                    if let spec = entry.mosaic {
                        panelTotals(entry, spec: spec, plan: plan)
                    }
                    if entry.logs.isEmpty {
                        Text("Nothing logged yet.").foregroundStyle(.secondary)
                    }
                    ForEach(entry.logsByNight, id: \.night) { group in
                        Section(nightTitle(group.night, plan: plan)) {
                            ForEach(group.logs, id: \.self) { log in
                                Button { editing = LogEdit(log: log) } label: {
                                    LogRow(log: log, panelNumber: panelNumbers(entry, plan: plan)[log.panel ?? -1])
                                }
                                .foregroundStyle(.primary)
                                .swipeActions {
                                    Button("Delete", role: .destructive) { deleting = LogRef(targetID: entry.targetID, log: log) }
                                }
                            }
                        }
                    }
                }
            }
            .appBackground()
            .navigationTitle("Hours log")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            // On the list, not on the rows: an entry with nothing logged yet has no rows to hang them on.
            .sheet(item: $editing) { edit in
                if let plan = model.userLog.plans.first(where: { $0.id == planID }),
                   let entry = plan.entries.first(where: { $0.id == entryID }) {
                    HourLogEditor(targetID: entry.targetID, rigID: plan.rigID, mosaic: entry.mosaic,
                                  preferredFilter: entry.goals.isEmpty ? entry.filter : model.filterTonight(entry),
                                  original: edit.log)
                }
            }
            .deleteLogDialog($deleting)
        }
    }

    /// Says what the list holds, and that hours on another rig or framing are in the Logbook.
    private func footer(_ entry: PlanEntry, plan: Plan) -> String {
        let all = model.userLog.loggedHours(for: entry.targetID)
        let other = all - entry.loggedHours
        var text = "Every night logged for this target with \(plan.rigID)"
            + (entry.mosaic != nil ? " on this mosaic grid" : "") + ". Tap a night's row to correct it."
        if other > 0.005 {
            text += String(format: " Another %.2f hours with a different rig or framing, or with no date, are in the Logbook.", other)
        }
        return text
    }

    /// "Tue 16 Dec · night 3 of the plan"
    private func nightTitle(_ night: Date, plan: Plan) -> String {
        let n = plan.nightNumber(of: night, timeZone: model.timeZone)
        return "Night of " + model.day(night, format: "EEE d MMM") + (n >= 1 ? " · plan night \(n)" : "")
    }

    private func panelNumbers(_ entry: PlanEntry, plan: Plan) -> [Int: Int] {
        guard let spec = entry.mosaic else { return [:] }
        return model.panelNumbers(targetID: entry.targetID, spec: spec, rigID: plan.rigID)
    }

    /// Each panel's total over every night, and its hours per filter, in shooting order.
    private func panelTotals(_ entry: PlanEntry, spec: MosaicSpec, plan: Plan) -> some View {
        let numbers = panelNumbers(entry, plan: plan)
        let totals = entry.panelTotals(panels: spec.panels).sorted { (numbers[$0.panel] ?? $0.panel) < (numbers[$1.panel] ?? $1.panel) }
        return Section("Panel totals") {
            ForEach(totals, id: \.panel) { p in
                VStack(alignment: .leading, spacing: 2) {
                    LabeledContent("Panel \(numbers[p.panel] ?? p.panel + 1)", value: String(format: "%.2f hours", p.total))
                    if p.byFilter.count > 1 || (p.byFilter.first.map { $0.filter != entry.filter } ?? false) {
                        Text(p.byFilter.map { "\($0.filter.rawValue) " + String(format: "%.2f", $0.hours) }.joined(separator: " · "))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                .monospacedDigit()
            }
        }
    }
}

/// The log being edited (nil `log` = a new one).
struct LogEdit: Identifiable {
    let id = UUID()
    let log: HourLog?
}

extension AppModel {
    /// Shooting-order numbers of a mosaic's panels by panel index; empty when the target isn't in the catalog.
    func panelNumbers(targetID: String, spec: MosaicSpec, rigID: String) -> [Int: Int] {
        guard let t = target(targetID) else { return [:] }
        let center = spec.centre(for: t)
        let rig = rigNamed(rigID)
        return Mosaic.shootingNumbers(Mosaic.panels(spec.shot(by: rig), rig: rig, center: center), center: center)
    }

    /// The mosaic a target is being shot as with a rig: the grid of its entry in the active plan, else in a paused one.
    func plannedMosaic(targetID: String, rigID: String) -> MosaicSpec? {
        let plans = userLog.plans.filter { $0.rigID == rigID && $0.status != .finished }
            .sorted { ($0.status == .active ? 0 : 1) < ($1.status == .active ? 0 : 1) }
        return plans.lazy.flatMap(\.entries).first { $0.targetID == targetID && $0.mosaic != nil }?.mosaic
    }
}

extension View {
    /// Code audit C2: removing one night's log asks first, naming the hours.
    func deleteLogDialog(_ log: Binding<LogRef?>) -> some View {
        modifier(DeleteLogDialog(log: log))
    }
}

/// One log and the target whose record holds it.
struct LogRef: Equatable {
    let targetID: String
    let log: HourLog
}

private struct DeleteLogDialog: ViewModifier {
    @Environment(AppModel.self) private var model
    @Binding var log: LogRef?

    func body(content: Content) -> some View {
        content.confirmationDialog("Delete this log?", isPresented: Binding(get: { log != nil }, set: { if !$0 { log = nil } }),
                                   titleVisibility: .visible, presenting: log) { ref in
            Button(String(format: "Delete %.2f hours", ref.log.hours), role: .destructive) {
                model.deleteLog(ref.log, target: ref.targetID)
            }
            Button("Cancel", role: .cancel) {}
        } message: { ref in
            let l = ref.log
            Text("This removes the \(l.filter?.rawValue ?? "") hours logged for the night of \(model.day(l.night, format: "EEE d MMM yyyy")). It can't be undone.")
        }
    }
}

/// One log: filter, rig, panel, subs × seconds when entered that way, and hours.
struct LogRow: View {
    let log: HourLog
    var panelNumber: Int? = nil
    /// Shown in lists that mix rigs (the Logbook); a plan entry's sheet is all one rig.
    var showsRig = false
    var title: String? = nil

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                if let title { Text(title) }
                Text(facts).font(title == nil ? .body : .callout).foregroundStyle(title == nil ? .primary : .secondary)
                if let subs = log.subs, let seconds = log.subSeconds {
                    Text("\(subs) subs of \(Int(seconds.rounded())) seconds").font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer()
            Text(String(format: "%.2f hours", log.hours)).monospacedDigit()
            Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
        }
    }

    private var facts: String {
        var parts = [log.filter?.rawValue ?? "No filter"]
        if showsRig, let rig = log.rigID { parts.append(rig) }
        if let panel = log.panel { parts.append("Panel \(panelNumber ?? panel + 1)") }
        return parts.joined(separator: " · ")
    }
}

/// Add or correct one night's hours on a target: the night, the rig, the filter, the panel for a mosaic, and hours
/// or subs × seconds. Opened from a plan entry (rig and framing fixed), a target's page or the Logbook.
struct HourLogEditor: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let targetID: String
    /// A plan entry's rig: fixed. nil lets the rig be picked (the target page and the Logbook).
    var rigID: String? = nil
    /// A plan entry's mosaic. nil: the grid the target is planned as with the picked rig, if any.
    var mosaic: MosaicSpec? = nil
    var preferredFilter: ImagingFilter? = nil
    let original: HourLog?

    enum Mode: String, CaseIterable, Identifiable {
        case hours = "Hours", subs = "Subs × seconds"
        var id: String { rawValue }
    }

    @State private var date = Date.now
    @State private var filter = ImagingFilter.d1
    @State private var rig = ""
    /// -1 = a single frame.
    @State private var panel = -1
    @State private var mode = Mode.hours
    @State private var hours = 1.0
    @State private var subs = 6
    @State private var seconds = 600.0
    @State private var loaded = false
    @State private var confirmingDelete = false

    var body: some View {
        NavigationStack {
            Form {
                let log = current
                Section {
                    DatePicker("Night of", selection: $date, in: ...model.logNight().addingTimeInterval(3600),
                               displayedComponents: .date)
                        .environment(\.timeZone, model.timeZone)
                    if rigID == nil {
                        Picker("Rig", selection: $rig) {
                            ForEach(rigChoices, id: \.self) { id in Text(model.settings.rigs.first { $0.id == id }?.name ?? id).tag(id) }
                        }
                    } else {
                        LabeledContent("Rig", value: rig)
                    }
                    Picker("Filter", selection: $filter) {
                        ForEach(filterChoices) { Text($0.rawValue).tag($0) }
                    }
                    if let spec = grid {
                        let numbers = model.panelNumbers(targetID: targetID, spec: spec, rigID: rig)
                        Picker("Frame", selection: $panel) {
                            if mosaic == nil { Text("Single frame").tag(-1) }
                            ForEach((0..<spec.panels).sorted { (numbers[$0] ?? $0) < (numbers[$1] ?? $1) }, id: \.self) { i in
                                Text("Panel \(numbers[i] ?? i + 1) of the \(spec.label) mosaic").tag(i)
                            }
                        }
                    } else if let o = original, let p = o.panel {
                        LabeledContent("Frame", value: "Panel \(p + 1)" + (o.grid.map { " of a \($0.replacingOccurrences(of: "x", with: " × ")) grid" } ?? ""))
                    }
                } header: {
                    Text(model.recordDisplayName(targetID))
                } footer: {
                    Text("A night is the date its evening started on.")
                }
                Section {
                    Picker("Enter as", selection: $mode) {
                        ForEach(Mode.allCases) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    switch mode {
                    case .hours:
                        Stepper(value: $hours, in: 0...14, step: 0.25) {
                            Text(String(format: "%.2f hours", hours)).monospacedDigit()
                        }
                    case .subs:
                        LabeledContent("Subs") {
                            TextField("Subs", value: $subs, format: .number)
                                .keyboardType(.numberPad).multilineTextAlignment(.trailing)
                        }
                        LabeledContent("Seconds each") {
                            TextField("Seconds", value: $seconds, format: .number)
                                .keyboardType(.decimalPad).multilineTextAlignment(.trailing)
                        }
                        LabeledContent("Hours", value: String(format: "%.2f", log.hours)).monospacedDigit()
                    }
                } footer: {
                    if let other = model.userLog.conflict(for: log, replacing: original, target: targetID) {
                        Text(String(format: "%.2f hours are already logged for this night", other.hours)
                             + " with \(filter.rawValue) on \(rig)" + (log.panel != nil ? " for this panel" : "")
                             + ". Saving replaces them.")
                            .foregroundStyle(Theme.warning)
                    }
                }
                if let k = original?.conditions {
                    Section("Conditions kept with this night") { ConditionsLines(conditions: k) }
                }
                if original != nil {
                    Section {
                        Button("Delete this log", role: .destructive) { confirmingDelete = true }
                    }
                }
            }
            .appBackground()
            .navigationTitle(original == nil ? "Add hours" : "Correct hours")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { save() }.disabled(!canSave)
                }
            }
            .confirmationDialog("Delete this log?", isPresented: $confirmingDelete, titleVisibility: .visible) {
                Button(String(format: "Delete %.2f hours", original?.hours ?? 0), role: .destructive) {
                    if let original { model.deleteLog(original, target: targetID) }
                    dismiss()
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("It can't be undone.")
            }
            .onAppear(perform: load)
            .onChange(of: rig) { _, _ in
                // Another rig may have no mosaic planned, or another grid.
                if original == nil, mosaic == nil { panel = -1 }
            }
        }
    }

    private var canSave: Bool { current.hours > 0 || original != nil }

    /// The mosaic whose panels can be picked: the entry's, else the grid this target is planned as with the rig.
    /// For a log being corrected, only the grid it was logged on.
    private var grid: MosaicSpec? {
        let spec = mosaic ?? model.plannedMosaic(targetID: targetID, rigID: rig)
        if let o = original, o.panel != nil || mosaic == nil {
            return spec.flatMap { $0.gridKey == o.grid ? $0 : nil }
        }
        return spec
    }

    /// The log as the fields stand.
    private var current: HourLog {
        let night = model.nightNoon(of: date)
        var p: Int? = panel >= 0 ? panel : nil
        var key: String? = p != nil ? grid?.gridKey : nil
        // A corrected log whose grid is no longer planned keeps its panel and grid.
        if grid == nil, let o = original, o.panel != nil {
            p = o.panel
            key = o.grid
        }
        switch mode {
        case .hours: return HourLog(night: night, hours: hours, panel: p, filter: filter, rigID: rig, grid: key)
        case .subs: return HourLog(night: night, subs: subs, subSeconds: seconds, panel: p, filter: filter, rigID: rig, grid: key)
        }
    }

    private func save() {
        var new = current
        // The same night and rig: the conditions kept with the log stay with it.
        if let o = original, HourLog.sameNoon(o.night, new.night), o.rigID == new.rigID { new.conditions = o.conditions }
        model.saveLog(new, replacing: original, target: targetID)
        dismiss()
    }

    private var rigChoices: [String] {
        var ids = model.settings.rigs.map(\.id)
        if !rig.isEmpty, !ids.contains(rig) { ids.append(rig) }
        return ids
    }

    /// The filters this target can use from the wheel, plus any already logged for it and the one in the field.
    private var filterChoices: [ImagingFilter] {
        let wheel = model.target(targetID).map { Set(model.planFilters(for: $0)) } ?? model.settings.filtersInWheel
        let logged = Set(model.userLog.records[targetID]?.logs.compactMap(\.filter) ?? [])
        let all = SNRModel.displayOrder + ImagingFilter.allCases.filter { !SNRModel.displayOrder.contains($0) }
        return all.filter { wheel.contains($0) || logged.contains($0) || $0 == filter }
    }

    private func load() {
        guard !loaded else { return }
        loaded = true
        rig = original?.rigID ?? rigID ?? model.rig.id
        seconds = model.rigNamed(rig).subSeconds
        if let o = original {
            date = o.night
            filter = o.filter ?? preferredFilter ?? .d1
            panel = o.panel ?? -1
            hours = o.hours
            if let s = o.subs, let sec = o.subSeconds {
                mode = .subs
                subs = s
                seconds = sec
            }
        } else {
            date = model.logNight()
            filter = preferredFilter ?? model.target(targetID).map { model.defaultFilter(for: $0) } ?? .d1
            panel = mosaic != nil ? 0 : -1
            subs = max(Int((3600 / max(seconds, 1)).rounded()), 1)
        }
    }
}

/// A logged night's conditions as short lines (feature audit FS5). A record only.
struct ConditionsLines: View {
    @Environment(AppModel.self) private var model
    let conditions: NightConditions

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            if let s = conditions.windowStart, let e = conditions.windowEnd {
                Text((conditions.fromPlanBlock ? "Plan block " : "Above your horizon in the dark ") + "\(model.time(s)) to \(model.time(e))")
            }
            Text(conditions.moonText)
            if let altitude = conditions.altitudeText { Text(altitude) }
            Text(conditions.forecastText ?? "No forecast was kept for this night.")
        }
        .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
    }
}
