import PlannerCore
import SwiftUI
import UIKit

/// The framing's card (sky map Phase F, framework "Framing and mosaics on the map"): the active rig's true frame, or a
/// mosaic of them, at a fixed point of the map while the sky moves beneath it. Centre and panel coordinates copy for
/// the ASIAIR; Add to plan makes the same entry as the mosaic editor, and a mosaic keeps a moved centre.
struct MapFramePanel: View {
    @Environment(AppModel.self) private var model
    let close: () -> Void
    @State private var message: String?
    @State private var copiedPanels = false

    var body: some View {
        if let f = model.skyMap.framing {
            content(f)
        }
    }

    private func content(_ f: MapFraming) -> some View {
        let map = model.skyMap
        let rig = model.rig
        let spec = f.spec.shot(by: rig)
        let centre = map.framingCentre()
        // The catalog is read through the observed property so the card names the target once it has loaded.
        let target = f.targetID.flatMap { id in model.catalog.flatMap { _ in model.target(id) } }
        let frames = Footprint.frames(spec, rig: rig, centre: centre).sorted { $0.number < $1.number }
        let offset = f.offsetArcmin(centre)
        let moved = (offset ?? 0) >= MapFraming.movedThresholdArcmin
        return List {
            Section {
                VStack(alignment: .leading, spacing: 2) {
                    Text(target.map(MapOverlay.label) ?? "Frame here").font(.headline)
                    Text(String(format: "%@: rotation %.0f° as the ASIAIR shows it%@ · field %.2f° × %.2f°", rig.name,
                                Rig.rotation(forLongSide: spec.angle), rig.canRotate ? "" : " (fixed)",
                                rig.fovLongDeg, rig.fovShortDeg))
                        .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }
                if let offset {
                    if moved {
                        Text("Centre moved \(Self.arcText(offset)) from the target.").font(.callout)
                        Button("Recentre on the target", systemImage: "scope") { model.recentreFraming() }
                    } else {
                        Label("On the target", systemImage: "scope").font(.callout)
                    }
                } else {
                    Text("No target: this frame gives coordinates only.").font(.callout).foregroundStyle(.secondary)
                }
                InfoRow(title: "Moving the frame", text: "Pan the map to move the frame; the sky moves beneath it. A long press moves it to that spot; a tap on a target outside the frame moves it onto that target; a tap on a target inside the frame makes it the frame's target and leaves the frame where it is.")
            } footer: {
                Text("Pan the map to move the frame.")
            }

            CoordinateCopySection(title: f.isMosaic ? "Mosaic centre for the ASIAIR" : "Frame centre for the ASIAIR",
                                  position: centre)

            // Audit F15: the target's group centre, when one holds more of its neighbours whole, and the trade-off
            // centre, which gives some up for clearly more (Jake, 2026-12-20).
            if !f.isMosaic, let t = target, let group = model.fieldGroup(for: t),
               group.recommendedCentre != nil || group.tradeOffCentre != nil {
                Section {
                    if let c = group.recommendedCentre {
                        let names = group.wholeRecommended.prefix(4).map { $0.target.commonName ?? $0.target.displayName }
                        Text("Centred \(FieldGroup.arcText(group.recommendedOffsetArcmin ?? 0)) \(FieldGroup.compass(group.recommendedBearing ?? 0)) of the target, the frame holds \(names.joined(separator: ", "))\(group.wholeRecommended.count > names.count ? " and more" : "") whole with it.")
                            .font(.callout)
                        let atGroup = FieldGroup.separationDeg(centre, c) * 60 < 0.5
                        Button(atGroup ? "At the group centre" : "Move to the group centre", systemImage: "rectangle.3.group") {
                            model.moveFramingToGroupCentre(group)
                        }
                        .disabled(atGroup)
                    }
                    if let c = group.tradeOffCentre {
                        let adds = group.tradeOffAdds.prefix(3).map { $0.commonName ?? $0.displayName }
                        let drops = FieldNeighboursSection.nameList(group.tradeOffDrops.map(\.target), limit: 3)
                        Text("A trade-off centre \(FieldGroup.arcText(group.offsetArcmin(.tradeOff) ?? 0)) \(FieldGroup.compass(group.bearing(.tradeOff) ?? 0)) adds \(adds.joined(separator: ", "))\(group.tradeOffAdds.count > adds.count ? " and more" : ""), and drops \(drops).")
                            .font(.callout)
                        let atTradeOff = FieldGroup.separationDeg(centre, c) * 60 < 0.5
                        Button(atTradeOff ? "At the trade-off centre" : "Move to the trade-off centre",
                               systemImage: "arrow.left.arrow.right") {
                            model.moveFramingToGroupCentre(group, at: .tradeOff)
                        }
                        .disabled(atTradeOff)
                    }
                } header: {
                    Text("Also in this field")
                }
            }

            if let i = f.selectedPanel, let frame = frames.first(where: { $0.panel.index == i }) {
                Section("Tapped panel") {
                    PanelCoordinateRow(number: frame.number, panel: frame.panel)
                }
            }

            gridSection(f, spec: spec, rig: rig, centre: centre, target: target)

            if f.isMosaic {
                Section {
                    ForEach(frames) { frame in
                        PanelCoordinateRow(number: frame.number, panel: frame.panel)
                    }
                    Button(copiedPanels ? "Copied: paste into the ASIAIR's Plan, Import" : "Copy panels for the ASIAIR",
                           systemImage: copiedPanels ? "checkmark" : "doc.on.clipboard") {
                        let name = target?.displayName ?? "Frame"
                        UIPasteboard.general.string = ASIAIRPlan.text(frames.map {
                            ASIAIRPlan.Row(name: "\(name) panel \($0.number)", position: $0.panel.center)
                        })
                        copiedPanels = true
                    }
                } header: {
                    Text("Panels in shooting order (western first)")
                } footer: {
                    Text("Tap a panel on the map to see its centre at the top. The ASIAIR imports these as one plan target per panel (J2000).")
                }
            }

            Section {
                Button(f.isMosaic ? "Add to plan as a mosaic" : "Add to plan", systemImage: "calendar.badge.plus") {
                    message = model.addFramingToPlan()
                }
                .disabled(target == nil)
                if let message { Text(message).font(.caption).foregroundStyle(.secondary) }
            } footer: {
                if target == nil {
                    Text("Add to plan needs a target: close the frame, tap a target on the map, then Frame on its card.")
                } else if moved && !f.isMosaic {
                    Text("The plan keeps this moved centre; the plan's ASIAIR row uses it.")
                } else if moved {
                    Text("The plan keeps this moved centre with the mosaic; its panels and ASIAIR rows use it.")
                }
            }
        }
        .navigationTitle(f.isMosaic ? "Mosaic \(spec.label)" : "Frame")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Close", action: close)
            }
        }
        .onChange(of: f.spec) { copiedPanels = false }
        .task(id: "\(f.targetID ?? "") \(rig.id) \(rig.cameraAngle)") {
            if let t = target { await model.loadFieldGroup(for: t) }
        }
    }

    @ViewBuilder
    private func gridSection(_ f: MapFraming, spec: MosaicSpec, rig: Rig, centre: Equatorial, target: Target?) -> some View {
        let check = f.isMosaic ? Mosaic.overlapCheck(spec, rig: rig, center: centre) : nil
        Section {
            Toggle("Mosaic", isOn: Binding(get: { f.isMosaic }, set: { setMosaic($0, rig: rig, target: target) }))
            if f.isMosaic {
                Stepper("Columns along the long side: \(spec.columns)", value: gridBinding(\.columns), in: 1...5)
                Stepper("Rows along the short side: \(spec.rows)", value: gridBinding(\.rows), in: 1...5)
                VStack(alignment: .leading) {
                    Text("Overlap \(Int((spec.overlap * 100).rounded()))%")
                    Slider(value: specBinding(\.overlap), in: 0.05...0.4, step: 0.01)
                }
                let cov = spec.coverage(rig: rig)
                Text(String(format: "Covers %.1f° × %.1f°.", cov.long, cov.short)).font(.callout.monospacedDigit())
                if let check {
                    // Audit B17: a fixed camera follows local north at each panel.
                    if check.maxTurn >= 1 {
                        Text(String(format: "Frames turn up to %.0f° against each other here; the map shows the real frames.", check.maxTurn))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    if check.isShort {
                        Text(String(format: "The turn leaves %.0f%% overlap at the worst corner, under half the %.0f%% set.",
                                    max(check.worst, 0) * 100, spec.overlap * 100))
                            .font(.callout).foregroundStyle(Theme.warning)
                        if let needed = Mosaic.overlapNeeded(spec, rig: rig, center: centre) {
                            Button("Raise the overlap to \(Int((needed * 100).rounded()))%", systemImage: "arrow.up.left.and.arrow.down.right") {
                                model.skyMap.framing?.spec.overlap = needed
                            }
                        } else {
                            Text("No overlap up to 50% fixes it this close to the pole; a rotator, or one frame per target, would.")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            if rig.canRotate {
                VStack(alignment: .leading) {
                    let rotation = Binding(get: { Rig.rotation(forLongSide: spec.angle) },
                                           set: { model.skyMap.framing?.spec.angle = Rig.longSide(forRotation: $0) })
                    Text("Camera rotation \(Int(rotation.wrappedValue.rounded()))° (as the ASIAIR shows it)")
                    Slider(value: rotation, in: 0...179, step: 1)
                }
            }
        } header: {
            Text("Grid")
        } footer: {
            if f.isMosaic { Text("Numbers on the map are the shooting order, western first.") }
        }
    }

    /// Turns the mosaic on (the smallest grid that covers the target, at least two panels) or off, keeping the centre
    /// and zooming to fit.
    private func setMosaic(_ on: Bool, rig: Rig, target: Target?) {
        let map = model.skyMap
        guard var g = map.framing else { return }
        let centre = map.framingCentre()
        if on {
            let suggested = target.flatMap { Mosaic.suggest(for: $0, rig: rig, overlap: g.spec.overlap) }
            var s = suggested.flatMap { $0.panels > 1 ? $0 : nil }
                ?? MosaicSpec(rows: 1, columns: 2, overlap: g.spec.overlap, angle: g.spec.angle)
            if !rig.canRotate { s.angle = rig.cameraAngle }
            g.spec = s
        } else {
            g.spec.rows = 1
            g.spec.columns = 1
        }
        g.selectedPanel = nil
        map.framing = g
        map.placeFraming(at: centre, rig: rig, fit: true)
    }

    private func specBinding<T>(_ key: WritableKeyPath<MosaicSpec, T>) -> Binding<T> {
        Binding(get: { (model.skyMap.framing?.spec ?? MosaicSpec(rows: 1, columns: 1))[keyPath: key] },
                set: { model.skyMap.framing?.spec[keyPath: key] = $0 })
    }

    /// Rows and columns: the tapped panel is cleared and the zoom fits the new grid about the same centre.
    private func gridBinding(_ key: WritableKeyPath<MosaicSpec, Int>) -> Binding<Int> {
        Binding(get: { model.skyMap.framing?.spec[keyPath: key] ?? 1 },
                set: { value in
                    let map = model.skyMap
                    let centre = map.framingCentre()
                    map.framing?.spec[keyPath: key] = max(1, value)
                    map.framing?.selectedPanel = nil
                    map.placeFraming(at: centre, rig: model.rig, fit: true)
                })
    }

    static func arcText(_ arcmin: Double) -> String {
        arcmin >= 60 ? String(format: "%.2f°", arcmin / 60) : String(format: "%.1f′", arcmin)
    }
}

/// Right ascension and declination of a J2000 position with the J2000/JNow switch and a copy button for each, as on
/// the target card.
struct CoordinateCopySection: View {
    let title: String
    let position: Equatorial
    @State private var jnow = false
    @State private var copied: String?

    var body: some View {
        let p = CoordinateFormat.position(position, jnow: jnow)
        let ra = CoordinateFormat.ra(p.ra), dec = CoordinateFormat.dec(p.dec)
        Section(title) {
            LabeledContent("Right ascension") { Text(ra).monospacedDigit() }
            LabeledContent("Declination") { Text(dec).monospacedDigit() }
            Picker("Epoch", selection: $jnow) {
                Text("J2000").tag(false)
                Text("JNow").tag(true)
            }
            .pickerStyle(.segmented)
            Button {
                copy(ra, label: "ra")
            } label: {
                Label { Text(copied == "ra" ? "Copied" : "Copy right ascension") } icon: { CopySymbol(copied: copied == "ra") }
            }
            Button {
                copy(dec, label: "dec")
            } label: {
                Label { Text(copied == "dec" ? "Copied" : "Copy declination") } icon: { CopySymbol(copied: copied == "dec") }
            }
        }
    }

    private func copy(_ text: String, label: String) {
        UIPasteboard.general.string = text
        copied = label
        Task {
            try? await Task.sleep(for: .seconds(1.5))
            if copied == label { copied = nil }
        }
    }
}
