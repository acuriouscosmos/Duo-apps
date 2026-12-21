import PlannerCore
import SwiftUI

/// Integration results for one target on its page: what PixInsight measured, with hours and filter
/// (Jake, 2026-12-17). Record only.
struct TargetResultsRows: View {
    @Environment(AppModel.self) private var model
    let target: Target
    @State private var adding = false
    @State private var removing: IntegrationResult?

    var body: some View {
        let mine = model.userLog.results.filter { $0.targetID == target.id }.sorted { $0.date > $1.date }
        ForEach(mine) { r in
            ResultRow(result: r, showTarget: false)
                .swipeActions {
                    Button("Remove", role: .destructive) { removing = r }
                }
        }
        Button("Add integration result", systemImage: "waveform.path.ecg") { adding = true }
            .sheet(isPresented: $adding) { AddResultSheet(target: target) }
            .removeResultDialog($removing)
    }
}

struct ResultRow: View {
    let result: IntegrationResult
    let showTarget: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text((showTarget ? "\(result.targetName), " : "") + "\(result.filter.rawValue) on \(result.rigID)")
                .font(.headline)
            Text(String(format: "%.2f dB at %.1f hours", result.snrDB, result.hours)
                 + " · " + result.date.formatted(date: .abbreviated, time: .omitted))
                .font(.callout.monospacedDigit())
            if !result.note.isEmpty {
                Text(result.note).font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

struct AddResultSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let target: Target
    @State private var filter = ImagingFilter.d1
    @State private var rigID = ""
    @State private var snrDB: Double?
    @State private var hours = 0.0
    @State private var date = Date()
    @State private var note = ""

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("Filter", selection: $filter) {
                        ForEach(model.planFilters(for: target)) { Text($0.rawValue).tag($0) }
                    }
                    Picker("Rig", selection: $rigID) {
                        ForEach(model.settings.rigs) { Text($0.name).tag($0.id) }
                    }
                    LabeledContent("Signal-to-noise (dB)") {
                        TextField("e.g. 32.5", value: $snrDB, format: .number.precision(.fractionLength(0...3)))
                            .keyboardType(.decimalPad)
                            .multilineTextAlignment(.trailing)
                    }
                    Stepper(value: $hours, in: 0...1000, step: 0.25) {
                        Text("Hours integrated: \(hours, specifier: "%.2f")").monospacedDigit()
                    }
                    DatePicker("Date", selection: $date, displayedComponents: .date)
                    TextField("Note (sub length, gain, processing)", text: $note, axis: .vertical)
                } footer: {
                    Text("The signal-to-noise PixInsight reports for the fully calibrated integration. Hours start at what you've logged in plans for this filter. Kept for comparing with integration time later; the app doesn't use it for anything else.")
                }
            }
            .navigationTitle(target.displayName)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        guard let snrDB else { return }
                        model.userLog.results.append(IntegrationResult(
                            date: date, targetID: target.id, targetName: target.displayName, rigID: rigID,
                            filter: filter, snrDB: snrDB, hours: hours, note: note.trimmingCharacters(in: .whitespacesAndNewlines)))
                        dismiss()
                    }
                    .disabled(snrDB == nil || hours <= 0)
                }
            }
            .onAppear {
                if rigID.isEmpty { rigID = model.rig.id }
                filter = model.defaultFilter(for: target)
                hours = model.userLog.loggedHours(for: target.id, filter: filter)
            }
            .onChange(of: filter) { _, f in hours = model.userLog.loggedHours(for: target.id, filter: f) }
        }
    }
}

extension View {
    /// Code audit C2: removing an integration result asks first.
    func removeResultDialog(_ result: Binding<IntegrationResult?>) -> some View {
        modifier(RemoveResultDialog(result: result))
    }
}

private struct RemoveResultDialog: ViewModifier {
    @Environment(AppModel.self) private var model
    @Binding var result: IntegrationResult?

    func body(content: Content) -> some View {
        content.confirmationDialog("Remove this result?", isPresented: Binding(get: { result != nil }, set: { if !$0 { result = nil } }),
                                   titleVisibility: .visible, presenting: result) { r in
            Button("Remove", role: .destructive) { model.userLog.results.removeAll { $0.id == r.id } }
            Button("Cancel", role: .cancel) {}
        } message: { r in
            Text(String(format: "%.2f dB at %.1f hours, ", r.snrDB, r.hours) + "\(r.filter.rawValue) on \(r.rigID), \(r.targetName). It can't be undone.")
        }
    }
}

/// Every integration result, newest first (the Logbook's Results page). The CSV is in the Logbook's share menu.
struct AllResultsRows: View {
    @Environment(AppModel.self) private var model
    /// The list that shows these rows asks before removing (`removeResultDialog`).
    @Binding var removing: IntegrationResult?

    var body: some View {
        if model.userLog.results.isEmpty {
            Text("Add results from a target's page, under Integration results.").foregroundStyle(.secondary)
        }
        ForEach(model.userLog.results.sorted { $0.date > $1.date }) { r in
            ResultRow(result: r, showTarget: true)
                .swipeActions {
                    Button("Remove", role: .destructive) { removing = r }
                }
        }
    }
}
