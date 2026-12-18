import PlannerCore
import SwiftUI
import UIKit

/// Spec, Phase 5: edit a mosaic for a target (grid, overlap, camera angle), see it over the target
/// ellipse, copy each panel's centre, and add it to the plan as one entry.
struct MosaicEditorSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let target: Target
    let filter: ImagingFilter?
    @State private var spec: MosaicSpec
    @State private var message: String?

    init(target: Target, filter: ImagingFilter?, rig: Rig, start: MosaicSpec? = nil) {
        self.target = target
        self.filter = filter
        // A target that fits one frame starts at two panels side by side; one too big for nine panels at 3 × 3.
        // Grids start at the rig's fixed camera angle (Jake, 2026-12-17: no rotator).
        let angle = rig.cameraAngle
        let suggested = Mosaic.suggest(for: target, rig: rig)
            .map { $0.panels > 1 ? $0 : MosaicSpec(rows: 1, columns: 2, angle: angle) }
            ?? MosaicSpec(rows: 3, columns: 3, angle: angle)
        _spec = State(initialValue: start ?? suggested)
    }

    var body: some View {
        let rig = model.rig
        let center = Equatorial(ra: target.raDeg, dec: target.decDeg)
        let panels = Mosaic.panels(spec, rig: rig, center: center)
        let cov = spec.coverage(rig: rig)
        let covers = Mosaic.covers(spec, rig: rig, target: target)
        NavigationStack {
            List {
                Section {
                    MosaicPreview(rig: rig, target: target, spec: spec, panels: panels)
                    Text(String(format: "Covers %.1f° × %.1f°; the target is %.1f° × %.1f°.", cov.long, cov.short,
                                target.majArcmin / 60, target.minArcmin / 60))
                        .font(.callout.monospacedDigit())
                    if !covers {
                        Text("This grid doesn't cover the whole target.").font(.callout).foregroundStyle(.orange)
                    }
                    if target.paDeg == nil {
                        Text("Orientation unknown: the catalog has no position angle, so the outline is drawn along the grid.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Button("Use the smallest grid that covers it", systemImage: "wand.and.stars") {
                        if let s = Mosaic.suggest(for: target, rig: rig, overlap: spec.overlap) { spec = s }
                    }
                } header: {
                    Text("\(spec.label) on \(rig.id), north up, east left")
                }
                Section("Grid") {
                    Stepper("Columns along the long side: \(spec.columns)", value: $spec.columns, in: 1...5)
                    Stepper("Rows along the short side: \(spec.rows)", value: $spec.rows, in: 1...5)
                    VStack(alignment: .leading) {
                        Text("Overlap \(Int((spec.overlap * 100).rounded()))%")
                        Slider(value: $spec.overlap, in: 0.05...0.4, step: 0.01)
                    }
                    VStack(alignment: .leading) {
                        Text("Camera angle \(Int(spec.angle.rounded()))° (long side, from north through east)")
                        Slider(value: $spec.angle, in: 0...179, step: 1)
                    }
                }
                Section {
                    ForEach(Array(Mosaic.shootingOrder(panels, center: center).enumerated()), id: \.element.id) { i, p in
                        PanelCoordinateRow(number: i + 1, panel: p)
                    }
                } header: {
                    Text("Panels in shooting order (western first)")
                }
                Section {
                    Button("Add to plan as a mosaic", systemImage: "calendar.badge.plus") {
                        message = model.addToPlan(target, filter: filter ?? model.defaultFilter(for: target), mosaic: spec)
                    }
                    if let message { Text(message).font(.caption).foregroundStyle(.secondary) }
                }
            }
            .navigationTitle("\(target.displayName) mosaic")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
    }
}

/// A panel's centre (J2000) with a copy button, for entry into the ASIAIR by hand.
struct PanelCoordinateRow: View {
    let number: Int
    let panel: MosaicPanel
    var trailing: String? = nil
    @State private var copied = false

    var body: some View {
        let ra = CoordinateFormat.ra(panel.center.ra), dec = CoordinateFormat.dec(panel.center.dec)
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text("Panel \(number): \(panel.label)" + (trailing.map { " · \($0)" } ?? "")).font(.callout.bold())
                Text("Right ascension \(ra)").font(.caption.monospacedDigit())
                Text("Declination \(dec)").font(.caption.monospacedDigit())
            }
            Spacer()
            Button {
                UIPasteboard.general.string = "RA \(ra)  Dec \(dec)"
                copied = true
            } label: {
                Image(systemName: copied ? "checkmark" : "doc.on.doc")
            }
            .buttonStyle(.borderless)
            .accessibilityLabel("Copy panel \(number) coordinates")
        }
    }
}

/// The grid over the target ellipse on the tangent plane: north up, east left (as on the sky).
struct MosaicPreview: View {
    let rig: Rig
    let target: Target
    let spec: MosaicSpec
    let panels: [MosaicPanel]

    var body: some View {
        let tint = KindIcon.color(target.kind)
        Canvas { ctx, size in
            let cov = spec.coverage(rig: rig)
            let span = max(cov.long, cov.short, target.majArcmin / 60) * 1.15
            let k = min(size.width, size.height) / span
            let c = CGPoint(x: size.width / 2, y: size.height / 2)
            func point(_ xi: Double, _ eta: Double) -> CGPoint { CGPoint(x: c.x - xi * k, y: c.y - eta * k) }

            // Target ellipse (along the grid when the catalog has no position angle, audit B3).
            var ellipse = Path()
            for (i, q) in Mosaic.ellipseOutline(target, gridAngle: spec.angle).enumerated() {
                let p = point(q.xi, q.eta)
                i == 0 ? ellipse.move(to: p) : ellipse.addLine(to: p)
            }
            ctx.fill(ellipse, with: .color(tint.opacity(0.3)))
            ctx.stroke(ellipse, with: .color(tint), lineWidth: 1)

            // Panels, numbered in shooting order like the list below (audit B2).
            let numbers = Mosaic.shootingNumbers(panels, center: Equatorial(ra: target.raDeg, dec: target.decDeg))
            for p in panels {
                var rect = Path()
                for (i, corner) in Mosaic.corners(p, spec: spec, rig: rig).enumerated() {
                    let q = point(corner.xi, corner.eta)
                    i == 0 ? rect.move(to: q) : rect.addLine(to: q)
                }
                rect.closeSubpath()
                ctx.stroke(rect, with: .color(.accentColor), lineWidth: 1.5)
                ctx.draw(Text("\(numbers[p.index] ?? p.index + 1)").font(.caption2.bold()).foregroundColor(.accentColor), at: point(p.xi, p.eta))
            }
            ctx.draw(Text("North").font(.caption2).foregroundColor(.secondary), at: CGPoint(x: c.x, y: 8))
            ctx.draw(Text("East").font(.caption2).foregroundColor(.secondary), at: CGPoint(x: 18, y: c.y))
        }
        .frame(height: 240)
    }
}

/// Mosaic panels of a plan entry tonight: each with its share of the block, coordinates and logging.
struct MosaicPanelsList: View {
    @Environment(AppModel.self) private var model
    let plan: Plan
    let entry: PlanEntry
    let timing: EntryTiming?
    /// Filter the panel hours are logged with, for an entry with hour goals (default: tonight's filter).
    @State private var chosenFilter: ImagingFilter?

    var body: some View {
        if let spec = entry.mosaic, let t = model.target(entry.targetID) {
            let goalFilters = entry.goals.map { $0.filter }
            let logFilter: ImagingFilter? = goalFilters.isEmpty ? nil
                : (chosenFilter.flatMap { goalFilters.contains($0) ? $0 : nil } ?? model.filterTonight(entry))
            let center = Equatorial(ra: t.raDeg, dec: t.decDeg)
            let panels = Mosaic.panels(spec, rig: model.rigNamed(plan.rigID), center: center)
            let order = Mosaic.shootingOrder(panels, center: center)
            let schedule: [Int: (Date, Date)] = {
                guard let s = timing?.start, let e = timing?.end else { return [:] }
                return Dictionary(uniqueKeysWithValues: Mosaic.schedule(start: s, end: e, panels: panels, center: center)
                    .map { ($0.panel.index, ($0.start, $0.end)) })
            }()
            DisclosureGroup("\(spec.panels) panels, western first") {
                if goalFilters.count > 1, let logFilter {
                    Picker("Logging hours with", selection: Binding(get: { logFilter }, set: { chosenFilter = $0 })) {
                        ForEach(goalFilters) { Text($0.rawValue).tag($0) }
                    }
                }
                ForEach(Array(order.enumerated()), id: \.element.id) { i, p in
                    VStack(alignment: .leading, spacing: 4) {
                        PanelCoordinateRow(number: i + 1, panel: p,
                                           trailing: schedule[p.index].map { "\(model.time($0.0)) to \(model.time($0.1))" })
                        Stepper(value: Binding(get: { entry.hours(on: model.logNight(), panel: p.index, filter: logFilter) },
                                               set: { model.logHours($0, plan: plan.id, entry: entry.id, panel: p.index, filter: logFilter) }),
                                in: 0...14, step: 0.25) {
                            Text("\(model.logNightLabel)\(logFilter.map { " with \($0.rawValue)" } ?? "") \(entry.hours(on: model.logNight(), panel: p.index, filter: logFilter), specifier: "%.2f") · total \(entry.loggedHours(panel: p.index), specifier: "%.2f") hours")
                                .font(.caption.monospacedDigit())
                        }
                    }
                }
            }
            .font(.callout)
        }
    }
}
