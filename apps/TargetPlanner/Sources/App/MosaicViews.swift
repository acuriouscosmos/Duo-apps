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
    @State private var copiedPanels = false

    init(target: Target, filter: ImagingFilter?, rig: Rig, start: MosaicSpec? = nil) {
        self.target = target
        self.filter = filter
        // A target that fits one frame starts at two panels side by side; one too big for nine panels at 3 × 3.
        // Grids start at the rig's camera angle (Jake, 2026-12-17: no rotator). Without a rotator a saved grid at
        // another angle can't be shot, so it is turned to the camera (audit F14, package 7).
        let angle = rig.cameraAngle
        let suggested = Mosaic.suggest(for: target, rig: rig)
            .map { $0.panels > 1 ? $0 : MosaicSpec(rows: 1, columns: 2, angle: angle) }
            ?? MosaicSpec(rows: 3, columns: 3, angle: angle)
        var initial = start ?? suggested
        if !rig.canRotate { initial.angle = angle }
        _spec = State(initialValue: initial)
    }

    var body: some View {
        let rig = model.rig
        // Phase F: a centre moved on the map stays with the grid.
        let center = spec.centre(for: target)
        let panels = Mosaic.panels(spec, rig: rig, center: center)
        let cov = spec.coverage(rig: rig)
        let covers = Mosaic.covers(spec, rig: rig, target: target)
        let check = Mosaic.overlapCheck(spec, rig: rig, center: center)
        NavigationStack {
            List {
                Section {
                    MosaicPreview(rig: rig, target: target, spec: spec, panels: panels)
                    if spec.centre != nil {
                        let moved = MapFraming(targetPosition: Equatorial(ra: target.raDeg, dec: target.decDeg), spec: spec)
                            .offsetArcmin(center) ?? 0
                        Text("Centre moved \(MapFramePanel.arcText(moved)) from the target (set on the map).").font(.callout)
                        Button("Use the target's centre", systemImage: "scope") { spec.centre = nil }
                    }
                    Text(String(format: "Covers %.1f° × %.1f°; the target is %.1f° × %.1f°.", cov.long, cov.short,
                                target.majArcmin / 60, target.minArcmin / 60))
                        .font(.callout.monospacedDigit())
                    if !covers {
                        Text("This grid doesn't cover the whole target.").font(.callout).foregroundStyle(Theme.warning)
                    }
                    // Audit B17: a fixed camera follows local north at each panel, so frames turn against each
                    // other at high declination and eat into the overlap.
                    if spec.panels > 1, check.maxTurn >= 1 {
                        Text(String(format: "Frames turn up to %.0f° against each other here (the camera keeps its angle to north at each panel); the drawing shows the real frames.", check.maxTurn))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    if check.isShort {
                        Text(String(format: "The turn leaves %.0f%% overlap at the worst corner, under half the %.0f%% set.",
                                    max(check.worst, 0) * 100, spec.overlap * 100))
                            .font(.callout).foregroundStyle(Theme.warning)
                        if let needed = Mosaic.overlapNeeded(spec, rig: rig, center: center) {
                            Button("Raise the overlap to \(Int((needed * 100).rounded()))%", systemImage: "arrow.up.left.and.arrow.down.right") {
                                spec.overlap = needed
                            }
                        } else {
                            Text("No overlap up to 50% fixes it this close to the pole; a rotator, or one frame per target, would.")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    if target.paDeg == nil {
                        Text("Orientation unknown: the catalog has no position angle, so the outline is drawn along the grid.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Button("Use the smallest grid that covers it", systemImage: "wand.and.stars") {
                        if var s = Mosaic.suggest(for: target, rig: rig, overlap: spec.overlap) {
                            s.centre = spec.centre
                            spec = s
                        }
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
                    if rig.canRotate {
                        VStack(alignment: .leading) {
                            let rotation = Binding(get: { Rig.rotation(forLongSide: spec.angle) },
                                                   set: { spec.angle = Rig.longSide(forRotation: $0) })
                            Text("Camera rotation \(Int(rotation.wrappedValue.rounded()))° (as the ASIAIR shows it)")
                            Slider(value: rotation, in: 0...179, step: 1)
                        }
                    } else {
                        Text("Camera rotation \(Int(rig.rotationDeg.rounded()))° (as the ASIAIR shows it), fixed on \(rig.name). Turn on Camera can rotate in Settings, Rigs and filters, to turn the grid.")
                            .font(.callout).foregroundStyle(.secondary)
                    }
                }
                Section {
                    ForEach(Array(Mosaic.shootingOrder(panels, center: center).enumerated()), id: \.element.id) { i, p in
                        PanelCoordinateRow(number: i + 1, panel: p)
                    }
                    Button(copiedPanels ? "Copied: paste into the ASIAIR's Plan, Import" : "Copy panels for the ASIAIR",
                           systemImage: copiedPanels ? "checkmark" : "doc.on.clipboard") {
                        UIPasteboard.general.string = ASIAIRPlan.text(ASIAIRPlan.rows(name: target.displayName, target: target,
                                                                                      mosaic: spec, rig: rig))
                        copiedPanels = true
                    }
                } header: {
                    Text("Panels in shooting order (western first)")
                } footer: {
                    Text("The ASIAIR imports these as one plan target per panel (J2000). Its import box recommends an overlap of at least 15%.")
                }
                Section {
                    Button("Add to plan as a mosaic", systemImage: "calendar.badge.plus") {
                        message = model.addToPlan(target, filter: filter ?? model.defaultFilter(for: target), mosaic: spec)
                    }
                    // Phase F: the same grid on the map, to move it over the sky.
                    Button("Frame on map", systemImage: "viewfinder") {
                        model.startFraming(target.id, spec: spec, openMap: true)
                        dismiss()
                    }
                    if let message { Text(message).font(.caption).foregroundStyle(.secondary) }
                }
            }
            .appBackground()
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
    @Environment(AppModel.self) private var model
    let rig: Rig
    let target: Target
    let spec: MosaicSpec
    let panels: [MosaicPanel]

    var body: some View {
        // Phase F: real sky from the map's engine and layers once the whole-sky pack is in; the schematic until then.
        Group {
            if model.skyMap.packStatus == .ready {
                FramingSkyView(target: target, rig: rig, spec: spec, height: 260)
            } else {
                schematic
            }
        }
        .task { await model.skyMap.start() }
    }

    private var schematic: some View {
        // The target's outline, in a neutral tint (type colours went with the cloud icons, aesthetics audit A3).
        let tint = Color(white: 0.78)
        return Canvas { ctx, size in
            let cov = spec.coverage(rig: rig)
            let center = spec.centre(for: target)
            // The target sits off the grid's centre when the centre was moved on the map.
            let off = TangentPlane.project(Equatorial(ra: target.raDeg, dec: target.decDeg), center: center) ?? (0, 0)
            let reach = 2 * (off.xi * off.xi + off.eta * off.eta).squareRoot()
            let span = max(cov.long, cov.short, target.majArcmin / 60 + reach) * 1.15
            let k = min(size.width, size.height) / span
            let c = CGPoint(x: size.width / 2, y: size.height / 2)
            func point(_ xi: Double, _ eta: Double) -> CGPoint { CGPoint(x: c.x - xi * k, y: c.y - eta * k) }

            // Target ellipse (along the grid when the catalog has no position angle, audit B3).
            var ellipse = Path()
            for (i, q) in Mosaic.ellipseOutline(target, gridAngle: spec.angle).enumerated() {
                let p = point(q.xi + off.xi, q.eta + off.eta)
                i == 0 ? ellipse.move(to: p) : ellipse.addLine(to: p)
            }
            ctx.fill(ellipse, with: .color(tint.opacity(0.3)))
            ctx.stroke(ellipse, with: .color(tint), lineWidth: 1)

            // Panels, numbered in shooting order like the list below (audit B2).
            let numbers = Mosaic.shootingNumbers(panels, center: center)
            for p in panels {
                var rect = Path()
                // The frame the camera really takes (audit B17), turned with local north at the panel.
                for (i, corner) in Mosaic.frameCorners(p, spec: spec, rig: rig, center: center).enumerated() {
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
            // Code audit C5: with no hour goals the panel steppers log the entry's own filter (not "any filter").
            let logFilter: ImagingFilter? = goalFilters.isEmpty ? entry.filter
                : (chosenFilter.flatMap { goalFilters.contains($0) ? $0 : nil } ?? model.filterTonight(entry))
            let center = spec.centre(for: t)
            let rig = model.rigNamed(plan.rigID)
            let panels = Mosaic.panels(spec.shot(by: rig), rig: rig, center: center)
            let order = Mosaic.shootingOrder(panels, center: center)
            // Audit F13: the block goes to the one or two panels with the fewest hours, not to every panel.
            let tonight = model.panelsTonight(entry, plan: plan, timing: timing)
            let schedule: [Int: (Date, Date)] = {
                guard let s = timing?.start, let e = timing?.end else { return [:] }
                return Dictionary(uniqueKeysWithValues: Mosaic.schedule(start: s, end: e, panels: tonight, center: center)
                    .map { ($0.panel.index, ($0.start, $0.end)) })
            }()
            if let names = model.panelNumbersText(entry, plan: plan, timing: timing), timing?.start != nil {
                Text("Tonight: \(names), fewest hours first (at least \(Scorer.formatHours(model.settings.minimumPanelHours)) each)")
                    .font(.callout)
            }
            DisclosureGroup("\(spec.panels) panels, western first") {
                if goalFilters.count > 1, let logFilter {
                    Picker("Logging hours with", selection: Binding(get: { logFilter }, set: { chosenFilter = $0 })) {
                        ForEach(goalFilters) { Text($0.rawValue).tag($0) }
                    }
                }
                ForEach(Array(order.enumerated()), id: \.element.id) { i, p in
                    VStack(alignment: .leading, spacing: 4) {
                        PanelCoordinateRow(number: i + 1, panel: p,
                                           trailing: schedule[p.index].map { "\(model.time($0.0)) to \(model.time($0.1))" }
                                               ?? (schedule.isEmpty ? nil : "not tonight"))
                        Stepper(value: Binding(get: { entry.hours(on: model.logNight(), panel: p.index, filter: logFilter) },
                                               set: { model.logHours($0, plan: plan.id, entry: entry.id, panel: p.index, filter: logFilter) }),
                                in: 0...14, step: 0.25) {
                            Text("\(model.logNightLabel)\(logFilter.map { " with \($0.rawValue)" } ?? "") \(entry.hours(on: model.logNight(), panel: p.index, filter: logFilter), specifier: "%.2f") · total \(entry.loggedHours(panel: p.index), specifier: "%.2f") hours")
                                .font(.caption.monospacedDigit())
                        }
                        // The stepper is drawn taller than a one-line label's row (NOTES, audit build PR 7).
                        .frame(minHeight: PlanEntryRow.stepperRow)
                    }
                }
            }
            .font(.callout)
        }
    }
}
