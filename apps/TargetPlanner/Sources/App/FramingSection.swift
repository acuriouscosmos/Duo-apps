import PlannerCore
import SwiftUI

/// The target page's one Framing section (Jake, 2026-12-21: the framing and the group framing "can be condensed
/// into one section", and "the ability to move the framing slightly without having to go back to the big map").
/// One preview of the rig's single frame, which starts centred on the target, on the group's recommended centre
/// or on its trade-off centre (`FramingChoice.Base`), and four arrows that move it in small steps. Frame on map,
/// Add to plan and the ASIAIR coordinates all use the centre shown. The arithmetic is `FrameNudge` in PlannerCore.
struct FramingSection: View {
    @Environment(AppModel.self) private var model
    let target: Target
    @State private var choice = FramingChoice()
    /// Set once the choice has been taken from the plan's saved centre, or changed by hand.
    @State private var settled = false
    /// Camera rotation as the ASIAIR shows it (a slider only when the rig's camera can rotate).
    @State private var rotation: Double?
    @State private var message: String?

    var body: some View {
        let rig = model.rig
        let group = model.fieldGroup(for: target)
        let entry = model.userLog.activePlan?.entries.first { $0.targetID == target.id }
        let shownRotation = rotation ?? rig.rotationDeg
        let longSide = Rig.longSide(forRotation: shownRotation)
        let bases = FrameNudge.bases(group: group)
        let centre = FrameNudge.centre(choice, target: target, group: group)
        let contents = FrameNudge.contents(target: target, rig: rig, angle: longSide, centre: centre, group: group)
        let step = FrameNudge.step(rig)

        Section {
            if bases.count > 1 {
                Picker("Frame centre", selection: baseBinding) {
                    ForEach(bases) { Text($0.label).tag($0) }
                }
                .pickerStyle(.segmented)
            }
            if let text = summary(group: group, contents: contents) {
                Text(text).font(.callout)
                    .foregroundStyle(contents.target == .whole ? AnyShapeStyle(.primary) : AnyShapeStyle(Theme.warning))
            }
            preview(rig: rig, group: group, contents: contents, longSide: longSide)
            nudgeRow(step: step, group: group)
            // Audit F14 (package 7): the rig's rotation; the slider only with "Camera can rotate" on.
            if rig.canRotate {
                Slider(value: Binding(get: { shownRotation }, set: { rotation = $0 }), in: 0...179, step: 1) {
                    Text("Camera rotation")
                }
            }
            Text(String(format: "Rotation %.0f° as the ASIAIR shows it%@ · field %.2f° × %.2f° · north up, east left",
                        shownRotation, rig.canRotate ? "" : " (fixed)", rig.fovLongDeg, rig.fovShortDeg))
                .font(.note.monospacedDigit())
                .foregroundStyle(.secondary)
            if target.paDeg == nil {
                Text("Orientation unknown: the catalog has no position angle, so the outline is drawn along the frame.")
                    .font(.note).foregroundStyle(.secondary)
            } else if target.isAngleFromSurvey {
                Text("Orientation from the hydrogen-alpha survey's outline: the catalogs have no position angle.")
                    .font(.note).foregroundStyle(.secondary)
            }
            Button {
                // A planned mosaic keeps its own grid on the map while the frame here is untouched.
                let untouched = choice == FramingChoice() && entry?.mosaic != nil
                let spec = MosaicSpec(rows: 1, columns: 1, angle: rig.cameraAngle, centre: contents.isOnTarget ? nil : centre)
                model.startFraming(target.id, spec: untouched ? nil : spec, openMap: true)
            } label: {
                Label("Frame on map", systemImage: "viewfinder")
            }
            if let label = planLabel(entry: entry, contents: contents) {
                Button {
                    message = model.addToPlan(target, filter: entry?.filter ?? model.defaultFilter(for: target),
                                              centre: contents.isOnTarget ? nil : centre)
                } label: {
                    Label(label, systemImage: "calendar.badge.plus")
                }
            }
            if let message { Text(message).font(.note).foregroundStyle(.secondary) }
        } header: {
            Text("Framing on \(rig.name)")
        } footer: {
            if !contents.isOnTarget {
                Text("A plan keeps this centre for \(target.displayName): its ASIAIR row and Frame on map use it.")
            }
        }
        // Another rig or rotation: back to that rig's own frame and to the plan's centre.
        .onChange(of: "\(rig.id) \(rig.rotationDeg) \(rig.canRotate)") {
            rotation = nil
            choice = FramingChoice()
            settled = false
            message = nil
        }
        .task(id: "\(target.id) \(rig.id) \(rig.cameraAngle) \(model.catalog != nil)") {
            await model.loadFieldGroup(for: target)
            // Start on the plan's saved centre, once the group (and so its centres) is known.
            if !settled {
                choice = Self.sceneChoice ?? FrameNudge.choice(for: entry?.mosaic == nil ? entry?.centre : nil,
                                                               target: target, group: model.fieldGroup(for: target))
                settled = true
            }
        }

        if !contents.isOnTarget {
            CoordinateCopySection(title: "Frame centre for the ASIAIR", position: centre)
        }
    }

    /// Launch argument -framingChoice <base>:<east>:<north> (CI screenshots): "group:8:-4" is the group centre moved
    /// 8′ east and 4′ south.
    private static var sceneChoice: FramingChoice? {
        guard let parts = UserDefaults.standard.string(forKey: "framingChoice")?.split(separator: ":"),
              let first = parts.first, let base = FramingChoice.Base(rawValue: String(first)) else { return nil }
        let numbers = parts.dropFirst().compactMap { Double($0) }
        return FramingChoice(base: base, eastArcmin: numbers.first ?? 0, northArcmin: numbers.dropFirst().first ?? 0)
    }

    /// Choosing another centre starts from that centre, without the nudge.
    private var baseBinding: Binding<FramingChoice.Base> {
        Binding(get: { choice.base }, set: {
            choice = FramingChoice(base: $0)
            settled = true
            message = nil
        })
    }

    @ViewBuilder
    private func preview(rig: Rig, group: FieldGroup?, contents: FramingContents, longSide: Double) -> some View {
        // Phase F: real sky from the map's engine and layers once the whole-sky pack is in; the schematic until then.
        if model.skyMap.packStatus == .ready {
            // Neighbours the centred frame holds whole and this one does not are the orange outlines.
            let whole = Set(contents.whole.map(\.id))
            let dropped = (group?.wholeOnTarget ?? []).map(\.target).filter { !whole.contains($0.id) }
            FramingSkyView(target: target, rig: rig,
                           spec: MosaicSpec(rows: 1, columns: 1, angle: longSide,
                                            centre: contents.isOnTarget ? nil : contents.centre),
                           height: 220, others: contents.whole, dropped: dropped)
                .task { await model.skyMap.start() }
        } else {
            let offset = FrameNudge.offset(of: contents.centre, from: Equatorial(ra: target.raDeg, dec: target.decDeg))
            FramingSchematic(rig: rig, target: target, longSide: longSide, eastArcmin: offset.east, northArcmin: offset.north)
                .task { await model.skyMap.start() }
        }
    }

    /// Four arrows that move the frame on the sky (east is left on a north-up chart), and the way back.
    private func nudgeRow(step: Double, group: FieldGroup?) -> some View {
        VStack(alignment: .leading, spacing: Theme.Space.tight) {
            HStack(spacing: Theme.Space.small) {
                // One word that never wraps: "Move the frame" broke into three lines beside the four arrows on the
                // outer display (simulator, run 266).
                Text("Nudge").lineLimit(1).fixedSize()
                Spacer(minLength: Theme.Space.tight)
                arrow("arrow.left", "Move the frame east") { $0.nudge(east: step) }
                arrow("arrow.up", "Move the frame north") { $0.nudge(north: step) }
                arrow("arrow.down", "Move the frame south") { $0.nudge(north: -step) }
                arrow("arrow.right", "Move the frame west") { $0.nudge(east: -step) }
            }
            HStack {
                Text(movedText(step: step)).font(.note).foregroundStyle(.secondary)
                Spacer(minLength: Theme.Space.tight)
                if choice.isMoved {
                    Button("Reset") {
                        choice.reset()
                        message = nil
                    }
                    .font(.label)
                    .buttonStyle(.borderless)
                }
            }
        }
    }

    private func arrow(_ symbol: String, _ label: String, _ move: @escaping (inout FramingChoice) -> Void) -> some View {
        Button {
            move(&choice)
            settled = true
            message = nil
        } label: {
            Image(systemName: symbol).frame(width: 28, height: 28)
        }
        .buttonStyle(.bordered)
        .buttonRepeatBehavior(.enabled)
        .accessibilityLabel(label)
    }

    /// "8′ north-east of the group centre", or the size of a step while the frame sits on its centre.
    private func movedText(step: Double) -> String {
        guard let moved = choice.movedText else { return "\(FieldGroup.arcText(step)) a press" }
        let from: String
        switch choice.base {
        case .target: from = target.displayName
        case .group: from = "the group centre"
        case .tradeOff: from = "the trade-off centre"
        }
        return "Moved \(moved) of \(from)"
    }

    /// The group's own sentence while the frame sits on one of its centres; what the frame holds once it is moved or
    /// when the target has neighbours; nothing for a lone target in its centred frame.
    private func summary(group: FieldGroup?, contents: FramingContents) -> String? {
        if !choice.isMoved, let group {
            switch choice.base {
            case .group where group.recommendedCentre != nil: return Self.groupSummary(group)
            case .tradeOff where group.tradeOffCentre != nil: return Self.tradeOffSummary(group)
            default: break
            }
        }
        if !choice.isMoved, contents.whole.isEmpty { return nil }
        return contents.summary(targetName: target.displayName)
    }

    /// Off the target: add it, or move the plan's entry to this centre. On the target: only when the plan holds
    /// another centre for it.
    private func planLabel(entry: PlanEntry?, contents: FramingContents) -> String? {
        let centre = contents.isOnTarget ? nil : contents.centre
        guard let entry else { return centre == nil ? nil : "Add to plan with this centre" }
        guard entry.mosaic == nil else { return nil }
        let saved = entry.centre
        let same = switch (saved, centre) {
        case (nil, nil): true
        case let (a?, b?): FieldGroup.separationDeg(a, b) * 60 < 0.2
        default: false
        }
        return same ? nil : (centre == nil ? "Centre the plan's frame on the target" : "Use this centre in the plan")
    }

    /// "Centre 89′ north-east of NGC 2237: the frame adds LBN 932, LBN 930 and 2 more whole, keeps the 7 already in
    /// it, and still holds all of NGC 2237."
    static func groupSummary(_ group: FieldGroup) -> String {
        let gained = group.wholeRecommended.filter { $0.onTarget != .whole }
        let moved = group.recommendedOffsetArcmin.map(FieldGroup.arcText) ?? ""
        let way = group.recommendedBearing.map(FieldGroup.compass) ?? ""
        let list = nameList(gained.map(\.target))
        let kept = group.wholeOnTarget.count
        return "Centre \(moved) \(way) of \(group.target.displayName): the frame adds \(list) whole"
            + (kept > 0 ? ", keeps the \(kept) already in it," : "") + " and still holds all of \(group.target.displayName)."
    }

    /// The trade-off framing (Jake, 2026-12-20: "Trade-offs shown, complex kept"): worded so the loss is in the first
    /// sentence; dropped outlines are orange in the preview.
    static func tradeOffSummary(_ group: FieldGroup) -> String {
        let name = group.target.displayName
        let moved = group.offsetArcmin(.tradeOff).map(FieldGroup.arcText) ?? ""
        let way = group.bearing(.tradeOff).map(FieldGroup.compass) ?? ""
        let adds = nameList(group.tradeOffAdds)
        let drops = nameList(group.tradeOffDrops.map(\.target))
        let complexes = group.keptComplexes.map(\.displayName)
        let still = complexes.isEmpty ? "It still holds all of \(name)."
            : "It still holds all of \(name) and of \(ListFormatter.localizedString(byJoining: complexes)) around it."
        return "Centre \(moved) \(way) of \(name): the frame adds \(adds) whole, but no longer holds \(drops) whole "
            + "(orange in the preview). " + still
    }

    /// Up to four names, then "and N more".
    static func nameList(_ targets: [Target], limit: Int = 4) -> String {
        let names = targets.prefix(limit).map { $0.commonName ?? $0.displayName }
        if targets.count > names.count { return names.joined(separator: ", ") + " and \(targets.count - names.count) more" }
        return ListFormatter.localizedString(byJoining: names)
    }
}

/// The schematic (no survey images yet): the frame and the target ellipse to scale, north up and east left, with
/// the frame moved off the target by the nudge.
struct FramingSchematic: View {
    let rig: Rig
    let target: Target
    let longSide: Double
    var eastArcmin = 0.0
    var northArcmin = 0.0

    var body: some View {
        let tint = Color(white: 0.78)
        Canvas { ctx, size in
            let fovL = rig.fovLongDeg * 60, fovS = rig.fovShortDeg * 60
            // Screen extent of the turned frame and of its move, so both always fit.
            let t = longSide * .pi / 180
            let extentW = abs(fovL * sin(t)) + abs(fovS * cos(t)) + 2 * abs(eastArcmin)
            let extentH = abs(fovL * cos(t)) + abs(fovS * sin(t)) + 2 * abs(northArcmin)
            let spanW = max(extentW, target.majArcmin) * 1.15
            let spanH = max(extentH, target.majArcmin) * 1.15
            let scale = min(size.width / spanW, size.height / spanH)
            let c = CGPoint(x: size.width / 2, y: size.height / 2)
            // East is left and north is up.
            let f = CGPoint(x: c.x - eastArcmin * scale, y: c.y - northArcmin * scale)
            // Shapes are built with their long axis up (position angle 0); a position angle turns them
            // counterclockwise on a north-up, east-left chart.
            func turned(_ pa: Double, about p: CGPoint) -> CGAffineTransform {
                CGAffineTransform(translationX: p.x, y: p.y).rotated(by: -pa * .pi / 180)
            }
            let frame = Path(CGRect(x: -fovS * scale / 2, y: -fovL * scale / 2, width: fovS * scale, height: fovL * scale))
                .applying(turned(longSide, about: f))
            ctx.stroke(frame, with: .color(Theme.accent), lineWidth: 2)
            let a = target.majArcmin * scale, b = target.minArcmin * scale
            let pa = Mosaic.outlineAngle(target, gridAngle: longSide)
            let ellipse = Path(ellipseIn: CGRect(x: -b / 2, y: -a / 2, width: b, height: a)).applying(turned(pa, about: c))
            ctx.fill(ellipse, with: .color(tint.opacity(0.3)))
            ctx.stroke(ellipse, with: .color(tint), lineWidth: 1)
            ctx.draw(Text("North").font(.caption2.bold()).foregroundStyle(.secondary), at: CGPoint(x: c.x, y: 8))
            ctx.draw(Text("East").font(.caption2.bold()).foregroundStyle(.secondary), at: CGPoint(x: 20, y: c.y))
        }
        .frame(height: Theme.Chart.full)
    }
}
