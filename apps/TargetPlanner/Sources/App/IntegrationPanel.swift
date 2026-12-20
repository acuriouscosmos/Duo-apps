import PlannerCore
import SwiftUI

/// Imaging on the active rig: hours logged so far, the line ratios behind the filter choice, hours captured
/// outside plans and Add to plan, then recommended hours as ranges from the measured constants (Phase 5, 2026-12-19;
/// hours were hidden from 2026-12-17 until the model passed its check on held-out stacks).
struct IntegrationPanel: View {
    @Environment(AppModel.self) private var model
    let row: ScoredTarget

    var body: some View {
        let t = row.target
        Section {
            LabeledContent("Hours logged", value: String(format: "%.2f hours", model.userLog.loggedHours(for: t.id)))
                .monospacedDigit()
            SIIRow(target: t)
            ManualHoursRow(targetID: t.id)
            AddToPlanButton(target: t, filter: row.filter)
        } header: {
            Text("Imaging on \(model.rig.id)")
        }
        IntegrationHoursSection(target: t)
        Section {
            TargetResultsRows(target: t)
        } header: {
            Text("Integration results")
        } footer: {
            Text("Signal-to-noise of finished integrations from PixInsight, kept with their hours. Record only.")
        }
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
