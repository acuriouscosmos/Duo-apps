import PlannerCore
import SwiftUI

/// "Also in this field" on the target page (audit F15; Jake, 2026-12-19: "also in this field with recommended
/// framing"): catalog targets that share the active rig's frame with this one at its fixed rotation, and a group
/// centre that holds more of them whole, with Frame on map, the centre for the ASIAIR and Add to plan.
/// The group is worked out in PlannerCore (`FieldGroup`) and cached on the model; the page starts it with
/// `loadFieldGroup` (on the framing section, which is always there).
struct FieldNeighboursSection: View {
    @Environment(AppModel.self) private var model
    let target: Target
    @State private var message: String?

    var body: some View {
        if let group = model.fieldGroup(for: target), !group.neighbours.isEmpty {
            Section {
                ForEach(group.neighbours) { n in
                    NavigationLink {
                        TargetDetailView(id: n.target.id)
                    } label: {
                        row(n, group: group)
                    }
                }
            } header: {
                Text("Also in this field on \(model.rig.id)")
            } footer: {
                Text(footer(group))
            }

            if let centre = group.recommendedCentre {
                recommended(group, centre: centre)
                CoordinateCopySection(title: "Group centre for the ASIAIR", position: centre)
            }
        }
    }

    private func row(_ n: FieldNeighbour, group: FieldGroup) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            KindIcon(kind: n.target.kind)
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline) {
                    Text(n.target.displayName)
                    if let name = n.target.commonName {
                        Text(name).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                Text("\(n.directionText) · \(String(format: "%.0f′", n.target.majArcmin)) · \(n.target.kind.label)")
                    .font(.caption).foregroundStyle(.secondary)
                Text(placementText(n, group: group))
                    .font(.caption)
                    .foregroundStyle(n.onTarget == .whole || n.recommended == .whole ? Color.green : Color.secondary)
            }
        }
    }

    /// "In the frame", or both framings where they differ.
    private func placementText(_ n: FieldNeighbour, group: FieldGroup) -> String {
        guard let rec = n.recommended, rec != n.onTarget else { return n.onTarget.label }
        return "\(n.onTarget.label) centred on \(target.displayName); \(rec.label.lowercased()) with the group centre"
    }

    @ViewBuilder
    private func recommended(_ group: FieldGroup, centre: Equatorial) -> some View {
        let gained = group.wholeRecommended.filter { $0.onTarget != .whole }
        Section {
            Text(summary(group, gained: gained)).font(.callout)
            if model.skyMap.packStatus == .ready {
                FramingSkyView(target: target, rig: model.rig,
                               spec: MosaicSpec(rows: 1, columns: 1, angle: group.angle, centre: centre), height: 220,
                               others: group.wholeRecommended.map(\.target))
            }
            Button {
                model.startGroupFraming(group, openMap: true)
            } label: {
                Label("Frame the group on the map", systemImage: "viewfinder")
            }
            Button {
                message = model.addToPlan(target, filter: model.defaultFilter(for: target), centre: centre)
            } label: {
                Label("Add to plan with the group centre", systemImage: "calendar.badge.plus")
            }
            if let message { Text(message).font(.caption).foregroundStyle(.secondary) }
        } header: {
            Text("Recommended framing on \(model.rig.id)")
        } footer: {
            Text("The plan keeps this centre for \(target.displayName); its ASIAIR row and Frame on map use it.")
        }
    }

    private func summary(_ group: FieldGroup, gained: [FieldNeighbour]) -> String {
        let moved = group.recommendedOffsetArcmin.map(FieldGroup.arcText) ?? ""
        let way = group.recommendedBearing.map(FieldGroup.compass) ?? ""
        let names = gained.prefix(4).map { $0.target.commonName ?? $0.target.displayName }
        var list = names.joined(separator: ", ")
        if gained.count > names.count { list += " and \(gained.count - names.count) more" }
        let kept = group.wholeOnTarget.count
        return "Centre \(moved) \(way) of \(target.displayName): the frame adds \(list) whole"
            + (kept > 0 ? ", keeps the \(kept) already in it," : "") + " and still holds all of \(target.displayName)."
    }

    private func footer(_ group: FieldGroup) -> String {
        let rig = model.rig
        return "Catalog targets in the \(rig.name) frame at rotation \(Int(Rig.rotation(forLongSide: group.angle).rounded()))° "
            + "(\(rig.canRotate ? "as set" : "fixed")), centred on \(target.displayName). Listed: nebulae, clusters and "
            + "galaxies to magnitude 13 at least \(String(format: "%.1f", FieldGroup.minimumSize(rig)))′ across, dark nebulae "
            + "with moderate or dense dust. Whole means the outline sits inside the frame with a small margin."
    }
}

/// Dust inside a dark or reflection nebula's outline (audit D5), on the target page's Brightness section.
struct DustRows: View {
    let dust: DustMeasure

    var body: some View {
        Text(dust.summary).font(.callout.weight(.semibold))
        Grid(alignment: .trailing, horizontalSpacing: 10, verticalSpacing: 6) {
            GridRow {
                Text("").gridColumnAlignment(.leading)
                Text("Outline")
                Text("Around it")
                Text("Densest\ntenth")
            }
            .font(.caption2.bold())
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.trailing)
            GridRow {
                Text("Visual extinction,\nmagnitudes").gridColumnAlignment(.leading).multilineTextAlignment(.leading)
                Text(Self.mag(dust.extinction))
                Text(dust.extinctionBackground.map(Self.mag) ?? "—")
                Text(dust.extinctionP90.map(Self.mag) ?? "—")
            }
            GridRow {
                Text("Far-infrared 857 GHz,\nmegajanskys per steradian").gridColumnAlignment(.leading)
                    .multilineTextAlignment(.leading)
                Text(Self.fir(dust.farInfrared))
                Text(dust.farInfraredBackground.map(Self.fir) ?? "—")
                Text(dust.farInfraredP90.map(Self.fir) ?? "—")
            }
        }
        .font(.callout.monospacedDigit())
        .lineLimit(2)
        .minimumScaleFactor(0.7)
        .padding(.vertical, 2)
    }

    static func mag(_ v: Double) -> String { v < 1 ? String(format: "%.2f", v) : String(format: "%.1f", v) }
    static func fir(_ v: Double) -> String { v < 10 ? String(format: "%.1f", v) : String(format: "%.0f", v) }

    static func footer(_ t: Target) -> String {
        "Dust: Planck's 857 gigahertz far-infrared map (about 5′ across, the sky map's dust layer), averaged inside the "
            + "outline and in a ring just outside it. Visual extinction is converted from it with the SFD reddening "
            + "map's scale: approximate, and low in the coldest cores. The word (dense, moderate, thin) and the ranking "
            + "use the outline less half of the dust around it, so a cloud on a dusty background reads lighter than its "
            + "own figure. "
            + (t.isRankedOnDust
               ? "Ranking uses it: denser dust ranks a dark nebula as easier, on the same range the Lynds opacity class used to give."
               : "Shown only: a reflection nebula's light comes from its star, so ranking keeps its surface brightness.")
    }
}
