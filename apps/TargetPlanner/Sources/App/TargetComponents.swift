import PlannerCore
import SwiftUI

/// Rig switcher for the top bar of every screen (spec, Settings model: Rigs).
struct RigPicker: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        Menu {
            Picker("Rig", selection: $model.settings.activeRigID) {
                ForEach(model.settings.rigs) { rig in
                    Text(rig.name).tag(rig.id)
                }
            }
        } label: {
            Label(model.rig.id, systemImage: "telescope")
                .labelStyle(.titleAndIcon)
        }
    }
}

/// Night picker: tonight plus two nights the forecast covers, later nights astronomy only.
struct NightPicker: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        Menu {
            Picker("Night", selection: $model.nightOffset) {
                ForEach(0..<3, id: \.self) { offset in
                    Text(model.nightLabel(offset)).tag(offset)
                }
            }
            Menu("Later (astronomy only)") {
                Picker("Later", selection: $model.nightOffset) {
                    ForEach(3...60, id: \.self) { offset in
                        Text(model.nightLabel(offset)).tag(offset)
                    }
                }
            }
        } label: {
            Label(model.nightLabel(model.nightOffset), systemImage: "calendar")
                .labelStyle(.titleAndIcon)
        }
    }
}

struct KindIcon: View {
    let kind: TargetKind

    var body: some View {
        Image(systemName: Self.symbol(kind))
            .foregroundStyle(Self.color(kind))
            .frame(width: 18)
            .accessibilityLabel(kind.label)
    }

    static func symbol(_ kind: TargetKind) -> String {
        switch kind {
        case .galaxy: "hurricane"
        case .emission: "cloud.fill"
        case .reflection: "cloud"
        case .dark: "cloud.fill"
        case .snr: "burst"
        case .pn: "circle.circle"
        case .openCluster: "circle.grid.3x3"
        case .globular: "circle.dotted"
        case .clusterNebula: "circle.hexagongrid"
        }
    }

    static func color(_ kind: TargetKind) -> Color {
        switch kind {
        case .galaxy: .yellow
        case .emission, .clusterNebula: .red
        case .reflection: .blue
        case .dark: .gray
        case .snr: .orange
        case .pn: .teal
        case .openCluster, .globular: .white
        }
    }
}

/// The four score factors as small labelled bars (time, framing, brightness, seeing). Labels are full
/// words (Jake, 2026-12-13); on a narrow screen the strip wraps to two lines.
struct FactorStrip: View {
    let row: ScoredTarget

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 10) {
                bar("Time", row.t)
                bar("Framing", row.f)
                bar("Brightness", row.c)
                bar("Seeing", row.s)
            }
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 10) {
                    bar("Time", row.t)
                    bar("Framing", row.f)
                }
                HStack(spacing: 10) {
                    bar("Brightness", row.c)
                    bar("Seeing", row.s)
                }
            }
        }
        .font(.caption2)
    }

    private func bar(_ label: String, _ value: Double) -> some View {
        HStack(spacing: 3) {
            Text(label).foregroundStyle(.secondary).fixedSize()
            ZStack(alignment: .leading) {
                Capsule().fill(Color.gray.opacity(0.3))
                Capsule().fill(value >= 0.7 ? Color.green : value >= 0.4 ? Color.yellow : Color.red)
                    .frame(width: 24 * max(0, min(value, 1)))
            }
            .frame(width: 24, height: 5)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(label) \(Int((value * 100).rounded())) percent")
    }
}

/// One row of the ranked list (spec, Row display).
struct TargetRow: View {
    @Environment(AppModel.self) private var model
    let row: ScoredTarget

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Text(String(format: "%.0f", row.score))
                .font(.title3.monospacedDigit().bold())
                .foregroundStyle(row.hidden == nil ? Color.primary : Color.secondary)
                .frame(width: 40, alignment: .trailing)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    KindIcon(kind: row.target.kind)
                    Text(row.target.displayName).font(.headline)
                    if let name = row.target.commonName {
                        Text(name).foregroundStyle(.secondary).lineLimit(1)
                    }
                    if model.settings.flags[row.target.id] == .inProgress {
                        Image(systemName: "hourglass").foregroundStyle(.orange)
                    }
                }
                HStack(spacing: 10) {
                    if let filter = row.filter { Text(filter.rawValue).bold() }
                    Text(String(format: "%.1f hours", row.usableHours))
                    Text("Transit \(model.time(row.track.transit))")
                    Text(String(format: "%.0f%% fill", row.fill * 100))
                    if let m = row.mosaicSpec {
                        Text("Mosaic \(m.label)").foregroundStyle(.teal)
                    } else if row.mosaic {
                        Text("Mosaic").foregroundStyle(.orange)
                    }
                }
                .font(.caption.monospacedDigit())
                FactorStrip(row: row)
                if let line = IntensityLine.text(row.target) {
                    Text(line)
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }
                Text(row.reason)
                    .font(.caption)
                    .foregroundStyle(row.hidden == nil ? Color.secondary : Color.orange)
                    .lineLimit(2)
            }
        }
        .padding(.vertical, 2)
    }
}

/// Debug readout of rank time (Phase 2 check: under 1.5 s on the Duo for both rigs).
struct RankTimeReadout: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if let tracks = model.trackSeconds {
            let score = model.scoreSeconds.map { String(format: "%.2f s", $0) } ?? "—"
            Text("\(model.rows.count.formatted()) targets · tracks \(String(format: "%.2f s", tracks)) · scoring \(score) (\(model.rig.id))")
                .font(.caption2.monospacedDigit())
                .foregroundStyle(.secondary)
        } else if model.isRanking {
            Text("Ranking…").font(.caption2).foregroundStyle(.secondary)
        } else if let error = model.catalogError {
            Text(error).font(.caption2).foregroundStyle(.red)
        }
    }
}

/// Line intensities on a row: "Hydrogen-alpha 650 · oxygen 45 · sulfur 60 rayleighs (survey)".
enum IntensityLine {
    static func text(_ t: Target) -> String? {
        if let l = t.lineIntensities {
            let tag = l.haSource == .survey ? "survey" : l.haSource.shortLabel
            return "Hydrogen-alpha \(fmt(l.haR)) · oxygen \(fmt(l.oiiiR)) · sulfur \(fmt(l.siiR)) rayleighs (\(tag))"
        }
        if let mu = t.sbV, !t.kind.isCluster {
            return String(format: "Surface brightness %.1f", mu) + (t.isBrightnessEstimate ? " (estimate)" : "")
        }
        return nil
    }

    static func fmt(_ r: Double) -> String { r >= 10 ? String(format: "%.0f", r) : String(format: "%.1f", r) }
}
