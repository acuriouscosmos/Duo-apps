import PlannerCore
import SwiftUI

/// "Also in this field" on the target page (audit F15; Jake, 2026-12-19: "also in this field with recommended
/// framing"): catalog targets that share the active rig's frame with this one at its fixed rotation. The group's
/// centres are choices of the page's one Framing section (`FramingSection`), which also loads the group
/// (`loadFieldGroup`); this is the list, and the line on why there is no group centre.
struct FieldNeighboursSection: View {
    @Environment(AppModel.self) private var model
    let target: Target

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

            // Group centre trade-offs: one line on why there is no centre (Jake, 2026-12-20: "Keep 0.45 and say why").
            if let reason = group.noCentreReason {
                Section {
                    Text(reason.text(targetName: target.displayName))
                        .font(.caption).foregroundStyle(.secondary)
                }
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
                // A short chip for where it falls with the frame on this target; the other centres only when
                // they differ (aesthetics audit F1).
                StateChip(text: n.onTarget == .around
                          ? (n.outlineOnTarget == .whole ? "Around this target, whole in frame" : "Around this target, partly in frame")
                          : n.onTarget.chip,
                          systemImage: n.onTarget.isInFrame ? "viewfinder" : "arrow.up.right.square")
                if let others = otherCentresText(n) {
                    Text(others).font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }

    /// "In the frame", or each framing where it differs: "In the frame centred on M42; outside the frame with the
    /// trade-off centre". A complex around the target says whether the centred frame holds it whole (then both centres
    /// keep it whole).
    /// Where it falls with the other centres, when that differs from the frame centred on this target:
    /// "In the frame with the group centre; outside the frame with the trade-off centre".
    private func otherCentresText(_ n: FieldNeighbour) -> String? {
        var others: [String] = []
        if let rec = n.recommended, rec != n.onTarget { others.append("\(rec.label) with the group centre") }
        if let trade = n.tradeOff, trade != n.onTarget { others.append("\(trade.label.lowercased()) with the trade-off centre") }
        guard let first = others.first else { return nil }
        // Sentence case whichever part comes first.
        return ([first.prefix(1).uppercased() + first.dropFirst()] + others.dropFirst()).joined(separator: "; ")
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
