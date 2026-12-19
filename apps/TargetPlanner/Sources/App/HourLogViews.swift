import PlannerCore
import SwiftUI

/// Audit F9 (package 5): every night's hours for one plan entry, newest night first, with totals per filter and,
/// for a mosaic, per panel. Any night can be added, corrected or removed; hours can be entered as subs × seconds.
struct HourLogSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let planID: UUID
    let entryID: UUID
    @State private var editing: LogEdit?

    /// The log being edited (nil `log` = a new one).
    struct LogEdit: Identifiable {
        let id = UUID()
        let log: HourLog?
    }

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
                        Text("Totals over every night. Tap a night's row to correct it.")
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
                                    LogRow(log: log, entry: entry, panelNumber: panelNumbers(entry, plan: plan)[log.panel ?? -1])
                                }
                                .foregroundStyle(.primary)
                                .swipeActions {
                                    Button("Delete", role: .destructive) {
                                        model.deleteLog(log, plan: planID, entry: entryID)
                                    }
                                }
                            }
                        }
                    }
                }
            }
            .navigationTitle("Hours log")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .sheet(item: $editing) { edit in
                HourLogEditor(planID: planID, entryID: entryID, original: edit.log)
            }
        }
    }

    /// "Tue 16 Dec · night 3 of the plan"
    private func nightTitle(_ night: Date, plan: Plan) -> String {
        let n = plan.nightNumber(of: night, timeZone: model.timeZone)
        return "Night of " + model.day(night, format: "EEE d MMM") + (n >= 1 ? " · plan night \(n)" : "")
    }

    private func panelNumbers(_ entry: PlanEntry, plan: Plan) -> [Int: Int] {
        guard let spec = entry.mosaic, let t = model.target(entry.targetID) else { return [:] }
        let center = Equatorial(ra: t.raDeg, dec: t.decDeg)
        let rig = model.rigNamed(plan.rigID)
        return Mosaic.shootingNumbers(Mosaic.panels(spec.shot(by: rig), rig: rig, center: center), center: center)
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

/// One log: filter, panel, subs × seconds when entered that way, and hours.
private struct LogRow: View {
    let log: HourLog
    let entry: PlanEntry
    let panelNumber: Int?

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(([(log.filter ?? entry.filter).rawValue] + (panelNumber.map { ["Panel \($0)"] } ?? [])).joined(separator: " · "))
                if let subs = log.subs, let seconds = log.subSeconds {
                    Text("\(subs) subs of \(Int(seconds.rounded())) seconds").font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer()
            Text(String(format: "%.2f hours", log.hours)).monospacedDigit()
            Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
        }
    }
}

/// Add or correct one night's hours: the night, the filter, the panel for a mosaic, and hours or subs × seconds.
struct HourLogEditor: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let planID: UUID
    let entryID: UUID
    let original: HourLog?

    enum Mode: String, CaseIterable, Identifiable {
        case hours = "Hours", subs = "Subs × seconds"
        var id: String { rawValue }
    }

    @State private var date = Date.now
    @State private var filter = ImagingFilter.d1
    @State private var panel = 0
    @State private var mode = Mode.hours
    @State private var hours = 1.0
    @State private var subs = 6
    @State private var seconds = 600.0
    @State private var loaded = false

    var body: some View {
        NavigationStack {
            Form {
                if let plan = model.userLog.plans.first(where: { $0.id == planID }),
                   let entry = plan.entries.first(where: { $0.id == entryID }) {
                    let log = current(entry)
                    Section {
                        DatePicker("Night of", selection: $date, in: ...model.logNight().addingTimeInterval(3600),
                                   displayedComponents: .date)
                            .environment(\.timeZone, model.timeZone)
                        Picker("Filter", selection: $filter) {
                            ForEach(filterChoices(entry)) { Text($0.rawValue).tag($0) }
                        }
                        if let spec = entry.mosaic {
                            let numbers = panelNumbers(entry, spec: spec, plan: plan)
                            Picker("Panel", selection: $panel) {
                                ForEach((0..<spec.panels).sorted { (numbers[$0] ?? $0) < (numbers[$1] ?? $1) }, id: \.self) { i in
                                    Text("Panel \(numbers[i] ?? i + 1)").tag(i)
                                }
                            }
                        }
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
                        if let other = entry.conflict(for: log, replacing: original) {
                            Text(String(format: "%.2f hours are already logged for this night", other.hours)
                                 + " with \(filter.rawValue)" + (entry.mosaic != nil ? " on this panel" : "")
                                 + ". Saving replaces them.")
                                .foregroundStyle(.orange)
                        }
                    }
                    if original != nil {
                        Section {
                            Button("Delete this log", role: .destructive) {
                                if let original { model.deleteLog(original, plan: planID, entry: entryID) }
                                dismiss()
                            }
                        }
                    }
                }
            }
            .navigationTitle(original == nil ? "Add hours" : "Correct hours")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { save() }.disabled(!canSave)
                }
            }
            .onAppear(perform: load)
        }
    }

    private var entry: (plan: Plan, entry: PlanEntry)? {
        guard let plan = model.userLog.plans.first(where: { $0.id == planID }),
              let entry = plan.entries.first(where: { $0.id == entryID }) else { return nil }
        return (plan, entry)
    }

    private var canSave: Bool {
        guard let e = entry?.entry else { return false }
        let h = current(e).hours
        return h > 0 || original != nil
    }

    /// The log as the fields stand.
    private func current(_ entry: PlanEntry) -> HourLog {
        let night = model.nightNoon(of: date)
        let p = entry.mosaic == nil ? nil : panel
        switch mode {
        case .hours: return HourLog(night: night, hours: hours, panel: p, filter: filter)
        case .subs: return HourLog(night: night, subs: subs, subSeconds: seconds, panel: p, filter: filter)
        }
    }

    private func save() {
        guard let e = entry?.entry else { return }
        model.saveLog(current(e), replacing: original, plan: planID, entry: entryID)
        dismiss()
    }

    /// The entry's goal filters, else its own filter; plus the wheel's filters and any filter already logged.
    private func filterChoices(_ entry: PlanEntry) -> [ImagingFilter] {
        let goals = Set(entry.goals.map(\.filter))
        let logged = Set(entry.logs.map { $0.filter ?? entry.filter })
        return SNRModel.displayOrder.filter {
            $0 == entry.filter || goals.contains($0) || logged.contains($0) || model.settings.filtersInWheel.contains($0)
                || $0 == filter
        }
    }

    private func panelNumbers(_ entry: PlanEntry, spec: MosaicSpec, plan: Plan) -> [Int: Int] {
        guard let t = model.target(entry.targetID) else { return [:] }
        let center = Equatorial(ra: t.raDeg, dec: t.decDeg)
        let rig = model.rigNamed(plan.rigID)
        return Mosaic.shootingNumbers(Mosaic.panels(spec.shot(by: rig), rig: rig, center: center), center: center)
    }

    private func load() {
        guard !loaded, let found = entry else { return }
        let plan = found.plan, e = found.entry
        loaded = true
        seconds = model.rigNamed(plan.rigID).subSeconds
        if let o = original {
            date = o.night
            filter = o.filter ?? e.filter
            panel = o.panel ?? 0
            hours = o.hours
            if let s = o.subs, let sec = o.subSeconds {
                mode = .subs
                subs = s
                seconds = sec
            }
        } else {
            date = model.logNight()
            filter = e.goals.isEmpty ? e.filter : model.filterTonight(e)
            subs = max(Int((3600 / max(seconds, 1)).rounded()), 1)
        }
    }
}
