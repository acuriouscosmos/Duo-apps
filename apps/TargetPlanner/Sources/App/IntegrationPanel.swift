import PlannerCore
import SwiftUI

/// Spec, Integration-time estimator, Display: hours for each filter and level on the active rig, nights
/// needed, progress from logged hours, and the SII ratio behind the D2 hours.
struct IntegrationPanel: View {
    @Environment(AppModel.self) private var model
    let row: ScoredTarget
    @State private var nightHours: Double?

    var body: some View {
        let t = row.target
        let rig = model.rig
        let levels = ResultLevel.allCases
        let table = Dictionary(uniqueKeysWithValues: levels.map { ($0, model.estimate(t, rig: rig, level: $0)) })
        let filters = SNRModel.displayOrder.filter { table[.clean]?[$0] != nil }
        let logged = model.userLog.loggedHours(for: t.id)
        Section {
            if filters.isEmpty {
                Text("No estimate: this target isn't up in a dark sky tonight.").foregroundStyle(.secondary)
            } else {
                Grid(alignment: .trailing, horizontalSpacing: 12, verticalSpacing: 6) {
                    GridRow {
                        Text("Filter").gridColumnAlignment(.leading)
                        ForEach(levels, id: \.self) { Text($0.label) }
                    }
                    .font(.caption.bold())
                    .foregroundStyle(.secondary)
                    ForEach(filters) { f in
                        GridRow {
                            HStack(spacing: 4) {
                                Text(f.rawValue).bold(f == row.filter)
                                if f == row.filter { Image(systemName: "star.fill").font(.caption2).foregroundStyle(.yellow) }
                            }
                            ForEach(levels, id: \.self) { level in
                                Text(table[level]?[f].map(Self.cell) ?? "—")
                            }
                        }
                        .font(.callout.monospacedDigit())
                    }
                }
                if let f = row.filter, let clean = table[.clean]?[f] {
                    if let nightHours, nightHours > 0 {
                        let nights = max(1, Int((max(clean - logged, 0) / nightHours).rounded(.up)))
                        Text(clean > 150 ? "Not practical from this site."
                             : "About \(nights) clear \(nights == 1 ? "night" : "nights") to Clean with \(f.rawValue), at \(String(format: "%.1f", nightHours)) hours a night over the next 30 days.")
                            .font(.callout)
                    }
                    ProgressLine(logged: logged, goal: clean, level: .clean)
                }
            }
            SIIRow(target: t)
            ManualHoursRow(targetID: t.id)
            AddToPlanButton(target: t, filter: row.filter)
        } header: {
            Text("Integration on \(rig.id)")
        } footer: {
            Text(footer(t))
        }
        .task(id: t.id) { nightHours = await model.clearNightHours(t) }
    }

    private func footer(_ t: Target) -> String {
        var text = "Hours under tonight's sky at this target. Usable shows its typical brightness, Clean makes it smooth, Deep reaches structure a quarter as bright. The star marks the suggested filter."
        if let typical = t.typicalHaR {
            let floor = model.settings.faintStructureR
            text += typical > floor
                ? String(format: " Typical brightness %.0f rayleighs; estimated at the faint-structure level, %.0f rayleighs (Settings).", typical, floor)
                : String(format: " Typical brightness %.0f rayleighs.", typical)
        }
        return text
    }

    static func cell(_ h: Double) -> String {
        if h < 0.5 { return "under 0.5" }
        if h > 150 { return "over 150" }
        return h < 10 ? String(format: "%.1f", h) : String(format: "%.0f", h)
    }
}

/// The SII/Hα ratio behind the D2 estimate and where it came from.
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

/// Hours captured outside any plan (spec, History: hours captured so far, entered by hand).
struct ManualHoursRow: View {
    @Environment(AppModel.self) private var model
    let targetID: String

    var body: some View {
        Stepper(value: Binding(get: { model.userLog.manualHours[targetID] ?? 0 },
                               set: { model.userLog.manualHours[targetID] = $0 > 0 ? $0 : nil }),
                in: 0...500, step: 0.25) {
            Text("Hours captured outside plans: \(model.userLog.manualHours[targetID] ?? 0, specifier: "%.2f")")
                .font(.callout.monospacedDigit())
        }
    }
}

struct AddToPlanButton: View {
    @Environment(AppModel.self) private var model
    let target: Target
    let filter: ImagingFilter?
    @State private var message: String?

    var body: some View {
        VStack(alignment: .leading) {
            Button("Add to plan", systemImage: "calendar.badge.plus") {
                message = model.addToPlan(target, filter: filter ?? model.defaultFilter(for: target))
            }
            if let message { Text(message).font(.caption).foregroundStyle(.secondary) }
        }
    }
}
