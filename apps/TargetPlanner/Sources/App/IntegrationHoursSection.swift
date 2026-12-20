import PlannerCore
import SwiftUI

/// Recommended integration on the active rig as hour ranges (integration-time Phase 5; Jake, 2026-12-19: "Yes, hours as
/// ranges"). D1 and D2 only: the other filters have no measured constants yet.
struct IntegrationHoursSection: View {
    @Environment(AppModel.self) private var model
    let target: Target

    var body: some View {
        let filters = SNRModel.displayOrder.filter { model.settings.filtersInWheel.contains($0) }
        let goal = model.settings.integrationGoal
        let rows = IntegrationHours.lineHours(for: target, rig: model.rig, site: model.settings.site, filters: filters,
                                              goal: goal)
        if !IntegrationHours.isMeasured(model.rig), target.haR != nil,
           filters.contains(where: { !IntegrationHours.lines($0).isEmpty }) {
            Section {
                Text("Hours are measured for the FRA400 so far. \(model.rig.name) gets them once a few of its stacks have been measured the same way.")
                    .font(.callout).foregroundStyle(.secondary)
            } header: {
                Text("Integration time on \(model.rig.id)")
            }
        } else if !rows.isEmpty {
            Section {
                ForEach(rows) { row in
                    LineHoursRow(row: row, logged: model.userLog.loggedHours(for: target.id, filter: row.filter))
                }
            } header: {
                Text("Integration time on \(model.rig.id)")
            } footer: {
                Text(footer(goal))
            }
        }
    }

    private func footer(_ goal: IntegrationGoal) -> String {
        func pct(_ f: ImagingFilter) -> Int { Int((MeasuredConstants.yourMoonUpShare(f) * 100).rounded()) }
        return "Goal: as deep as your \(goal.name), signal-to-noise "
            + String(format: "%.1f", goal.signalToNoise)
            + " on a 30 arc-second patch at each line's typical brightness (change it in Settings, Planning). A line brighter than "
            + String(format: "%.0f", IntegrationGoal.brightnessCeiling)
            + " rayleighs, the brightest of your goal fields, keeps the depth the goal gives there instead of getting even shorter. "
            + "Hours are subs kept in the stack. "
            + "Each range is how far the model missed on your own stacks it wasn't fitted to: hydrogen-alpha was checked on 5 fields, "
            + "oxygen and sulfur on 2 each, so theirs are provisional. Nights like yours: the average sky of your own subs through "
            + "that filter, Moon, twilight and haze included (the Moon was up for \(pct(.d1))% of your D1 subs and \(pct(.d2))% of D2)."
    }
}

/// One line through one filter: both skies, hours left after what's logged, and anything that weakens the figure.
struct LineHoursRow: View {
    let row: LineHours
    let logged: Double

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline) {
                Text("\(row.filter.rawValue), \(row.line.name)").font(.headline)
                Spacer()
                if row.provisional {
                    Text("Provisional")
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(Color.orange.opacity(0.2), in: Capsule())
                }
            }
            ForEach(row.ranges, id: \.sky) { r in
                LabeledContent(r.sky.label, value: r.text).monospacedDigit()
            }
            Text(String(format: "Typical brightness %@ rayleighs", IntegrationHoursFormat.rayleighs(row.brightness)))
                .font(.caption).foregroundStyle(.secondary)
            if logged > 0, let yours = row.ranges.last {
                Text(left(yours)).font(.callout.monospacedDigit())
            }
            ForEach(row.notes, id: \.self) { note in
                Text(note).font(.caption).foregroundStyle(.orange)
            }
        }
        .padding(.vertical, 2)
    }

    private func left(_ r: HourRange) -> String {
        let done = String(format: "Logged on %@: %.1f hours", row.filter.rawValue, logged)
        if r.atLeast { return done + "." }
        guard let rest = r.remaining(after: logged) else { return done + ", likely at the goal." }
        if rest.low <= 0 { return done + ", up to " + IntegrationHours.format(rest.high) + " more hours." }
        return done + ", about " + IntegrationHours.format(rest.low) + " to " + IntegrationHours.format(rest.high) + " more hours."
    }
}

enum IntegrationHoursFormat {
    static func rayleighs(_ r: Double) -> String { r >= 10 ? String(format: "%.0f", r) : String(format: "%.1f", r) }
}
