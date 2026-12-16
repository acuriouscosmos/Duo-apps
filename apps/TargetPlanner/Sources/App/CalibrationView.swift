import PlannerCore
import SwiftUI

/// Integration-estimate settings: share of frames kept, meridian flip, and the calibration log.
struct EstimateSection: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        Section {
            Stepper("Frames kept: \(Int((model.settings.framesKept * 100).rounded()))%",
                    value: $model.settings.framesKept, in: 0.5...1, step: 0.01)
            Button("Back to the spec's 77%") { model.settings.framesKept = SNRModel.defaultFramesKept }
                .disabled(abs(model.settings.framesKept - SNRModel.defaultFramesKept) < 0.001)
            Toggle("Meridian flip costs 10 minutes", isOn: $model.settings.meridianFlipLoss)
            Stepper("Moonlight through D1 and D2: \(Int((model.settings.narrowbandMoonlight * 100).rounded()))%",
                    value: $model.settings.narrowbandMoonlight, in: 0...1, step: 0.05)
            NavigationLink("Calibration log") { CalibrationView() }
        } header: {
            Text("Integration estimates")
        } footer: {
            Text("Frames kept is the share of time on target that ends up in the stack after dithering, downloads and rejected subs. The spec assumes 85% × 90% = 77%; raise it if you rarely lose frames. Moonlight through D1 and D2 is how much of the Moon's sky brightening counts against a narrowband block when planning (100% treats them like broadband).")
        }
    }
}

/// Spec, Calibration: logged finished projects, the factor per rig and filter family, and its spread.
struct CalibrationView: View {
    @Environment(AppModel.self) private var model
    @State private var adding = false

    var body: some View {
        List {
            Section {
                ForEach(families, id: \.self) { family in
                    let fit = Calibration.fit(model.userLog.calibration, family: family)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(family.label).font(.headline)
                        if let fit {
                            Text(String(format: "Factor %.2f from %d %@; typically off by a factor of %.1f",
                                        fit.k, fit.count, fit.count == 1 ? "entry" : "entries", fit.spread))
                                .font(.callout.monospacedDigit())
                            Text(fit.isCalibrated ? "Applied to estimates"
                                 : "Needs \(Calibration.minimumEntries - fit.count) more before it applies")
                                .font(.caption).foregroundStyle(fit.isCalibrated ? Color.green : Color.orange)
                        } else {
                            Text("No entries: uncalibrated").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            } header: {
                Text("Factors")
            } footer: {
                Text("Each entry compares your real hours with the model's hours for the same target under your site's moonless zenith sky. The factor is their geometric mean, applied once a rig and filter family has three entries.")
            }
            Section("Finished projects") {
                if model.userLog.calibration.isEmpty {
                    Text("Log a finished project: target, rig, filter, hours and the level the result reached.")
                        .foregroundStyle(.secondary)
                }
                ForEach(model.userLog.calibration.reversed()) { e in
                    VStack(alignment: .leading, spacing: 2) {
                        Text("\(e.targetName) with \(e.filter.rawValue) on \(e.rigID)").font(.headline)
                        Text(String(format: "%.1f hours to %@; model %.1f hours; ratio %.2f", e.hours, e.level.label,
                                    e.modelHours, e.ratio))
                            .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    }
                    .swipeActions {
                        Button("Remove", role: .destructive) { model.userLog.calibration.removeAll { $0.id == e.id } }
                    }
                }
            }
        }
        .navigationTitle("Calibration log")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("Add", systemImage: "plus") { adding = true }
            }
        }
        .sheet(isPresented: $adding) { AddCalibrationSheet() }
    }

    private var families: [CalibrationFamily] {
        model.settings.rigs.flatMap { [CalibrationFamily(rigID: $0.id, narrowband: true),
                                       CalibrationFamily(rigID: $0.id, narrowband: false)] }
    }
}

struct AddCalibrationSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var search = ""
    @State private var target: Target?
    @State private var rigID = ""
    @State private var filter = ImagingFilter.d1
    @State private var hours = 5.0
    @State private var level = ResultLevel.clean
    @State private var error: String?

    var body: some View {
        NavigationStack {
            Form {
                Section("Target") {
                    if let target {
                        HStack {
                            Text(target.displayName).font(.headline)
                            if let c = target.commonName { Text(c).foregroundStyle(.secondary) }
                            Spacer()
                            Button("Change") { self.target = nil }
                        }
                    } else {
                        TextField("Search by name or alias", text: $search)
                            .autocorrectionDisabled()
                        ForEach(model.searchCatalog(search, limit: 12), id: \.id) { t in
                            Button {
                                target = t
                                filter = model.defaultFilter(for: t)
                            } label: {
                                HStack {
                                    KindIcon(kind: t.kind)
                                    Text(t.displayName)
                                    if let c = t.commonName { Text(c).foregroundStyle(.secondary).lineLimit(1) }
                                }
                            }
                        }
                    }
                }
                Section("Result") {
                    Picker("Rig", selection: $rigID) {
                        ForEach(model.settings.rigs) { Text($0.name).tag($0.id) }
                    }
                    Picker("Filter", selection: $filter) {
                        ForEach(SNRModel.displayOrder.filter(\.hasModel)) { Text($0.rawValue).tag($0) }
                    }
                    Stepper("Hours integrated: \(hours, specifier: "%.2f")", value: $hours, in: 0.25...300, step: 0.25)
                    Picker("Level reached", selection: $level) {
                        ForEach(ResultLevel.allCases, id: \.self) { Text($0.label).tag($0) }
                    }
                    .pickerStyle(.segmented)
                }
                if let error { Text(error).foregroundStyle(.red) }
            }
            .navigationTitle("Finished project")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        guard let target else { return }
                        if model.addCalibration(target: target, rigID: rigID, filter: filter, hours: hours, level: level) {
                            dismiss()
                        } else {
                            error = "The model has no estimate for that filter on this target."
                        }
                    }
                    .disabled(target == nil)
                }
            }
            .onAppear { if rigID.isEmpty { rigID = model.rig.id } }
        }
    }
}
