import PlannerCore
import SwiftUI

/// Imaging on the active rig: the target's hours (every plan, rig and filter; feature audit FS1), logging a night
/// without a plan, notes, the line ratios behind the filter choice and Add to plan. The app shows no hour
/// estimates (Jake, 2026-12-17).
struct IntegrationPanel: View {
    @Environment(AppModel.self) private var model
    let row: ScoredTarget
    @State private var showRecord = false
    @State private var logging: LogEdit?

    var body: some View {
        let t = row.target
        let record = model.userLog.records[t.id]
        Section {
            Button { showRecord = true } label: {
                VStack(alignment: .leading, spacing: 3) {
                    LabeledContent("Hours logged") {
                        HStack(spacing: 6) {
                            Text(String(format: "%.2f hours", record?.totalHours ?? 0)).monospacedDigit()
                            Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
                        }
                    }
                    if let record, record.totalHours > 0 {
                        Text(model.recordSummary(Logbook.totals(for: t.id, record: record, timeZone: model.timeZone)))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            .foregroundStyle(.primary)
            .sheet(isPresented: $showRecord) {
                NavigationStack {
                    TargetRecordView(targetID: t.id, linksToTarget: false)
                        .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { showRecord = false } } }
                }
            }
            Button("Log a night", systemImage: "plus.circle") { logging = LogEdit(log: nil) }
                .sheet(item: $logging) { _ in
                    HourLogEditor(targetID: t.id, preferredFilter: row.filter, original: nil)
                }
            // Aesthetics audit B7: the things Jake changes sit together: hours, the plan, the status.
            AddToPlanButton(target: t, filter: row.filter)
            // A menu: five choices don't fit a segmented control on the outer display.
            Picker("Status", selection: Binding(get: { model.settings.flags[t.id] }, set: { model.setFlag($0, for: t.id) })) {
                Text("None").tag(TargetFlag?.none)
                ForEach(TargetFlag.allCases, id: \.self) { flag in
                    Label(flag.label, systemImage: flag.symbol).tag(TargetFlag?.some(flag))
                }
            }
            SIIRow(target: t)
        } header: {
            Text("Imaging on \(model.rig.id)")
        } footer: {
            Text("Hours belong to the target and stay when a plan is deleted. Logging hours sets In progress; Done and Skip hide it from the Targets list.")
        }
        Section("Notes") {
            RecordNotesField(targetID: t.id)
        }
        Section {
            TargetResultsRows(target: t)
        } header: {
            Text("Integration results")
        } footer: {
            Text("Signal-to-noise of finished integrations from PixInsight, kept with their hours. Record only.")
        }
    }
}

/// Free notes kept with the target (feature audit FS6). Saved when the field loses focus or the page closes.
struct RecordNotesField: View {
    @Environment(AppModel.self) private var model
    let targetID: String
    @State private var text = ""
    @State private var loaded = false
    /// Typed in since the last save. Only then is anything written, so a second copy of this field (the record
    /// sheet over the target's page) never writes its older text back.
    @State private var edited = false
    @FocusState private var focused: Bool

    var body: some View {
        TextField("Framing, exposure, what to try next", text: $text, axis: .vertical)
            .lineLimit(1...8)
            .focused($focused)
            .onAppear {
                guard !loaded else { return }
                loaded = true
                text = model.userLog.records[targetID]?.notes ?? ""
            }
            .onChange(of: text) { _, _ in if focused { edited = true } }
            .onChange(of: focused) { _, now in if !now { save() } }
            // Changed elsewhere (the other copy of the field, an import): show that text.
            .onChange(of: model.userLog.records[targetID]?.notes) { _, new in
                if !focused, !edited { text = new ?? "" }
            }
            .onDisappear(perform: save)
            .toolbar {
                if focused {
                    ToolbarItem(placement: .keyboard) {
                        HStack { Spacer(); Button("Done") { focused = false } }
                    }
                }
            }
    }

    private func save() {
        guard loaded, edited else { return }
        edited = false
        let new = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard new != (model.userLog.records[targetID]?.notes ?? "") else { return }
        var log = model.userLog
        log.updateRecord(targetID, name: model.recordName(targetID)) { $0.notes = new }
        model.userLog = log
    }
}

/// The SII/Hα ratio and where it came from.
struct SIIRow: View {
    let target: Target

    var body: some View {
        if target.haR != nil {
            let r = SIIRatio.resolve(target)
            VStack(alignment: .leading, spacing: 4) {
                LabeledContent("Sulfur to hydrogen-alpha ratio", value: String(format: "%.2f", r.ratio))
                Text("From \(r.source.label)").font(.caption).foregroundStyle(.secondary)
                if r.source == .literature, let e = SIILiterature.value(for: target) {
                    Text(e.source).font(.caption2).foregroundStyle(.secondary)
                }
            }
        }
    }
}

struct AddToPlanButton: View {
    @Environment(AppModel.self) private var model
    let target: Target
    let filter: ImagingFilter?
    @State private var message: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button("Add to plan", systemImage: "calendar.badge.plus") {
                message = model.addToPlan(target, filter: filter ?? model.defaultFilter(for: target))
            }
            // Feature audit FS6: the mosaic or moved centre last used with this rig, offered again.
            if let last = model.userLog.rememberedFraming(for: target.id, rigID: model.rig.id), !inPlan(as: last) {
                Button("Add with the last framing: \(last.label)", systemImage: "viewfinder") {
                    message = model.addToPlan(target, filter: last.filter, mosaic: last.mosaic, centre: last.centre)
                }
            }
            if let message { Text(message).font(.caption).foregroundStyle(.secondary) }
        }
        .buttonStyle(.borderless)
    }

    /// The active plan already holds the target with that framing.
    private func inPlan(as framing: SavedFraming) -> Bool {
        model.userLog.activePlan?.entries.contains {
            $0.targetID == target.id && $0.mosaic == framing.mosaic && ($0.mosaic != nil || $0.centre == framing.centre)
        } ?? false
    }
}
