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
                Capsule().fill(value >= 0.7 ? Theme.good : value >= 0.4 ? Theme.marginal : Theme.poor)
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
                        Image(systemName: "hourglass").foregroundStyle(.secondary).accessibilityLabel("In progress")
                    } else if model.settings.flags[row.target.id] == .shortlist {
                        Image(systemName: "bookmark.fill").foregroundStyle(.secondary).accessibilityLabel("Shortlist")
                    }
                }
                HStack(spacing: 10) {
                    // No filter here: the model's pick carried no information for emission targets (audit B11).
                    Text(String(format: "%.1f hours", row.usableHours))
                    Text("Transit \(model.time(row.track.transit))")
                    Text(String(format: "%.0f%% fill", row.fill * 100))
                    if let m = row.mosaicSpec {
                        Label("Mosaic \(m.label)", systemImage: "square.grid.2x2").labelStyle(.titleAndIcon)
                    } else if row.mosaic {
                        Label("Mosaic", systemImage: "square.grid.2x2").labelStyle(.titleAndIcon)
                    }
                }
                .font(.caption.monospacedDigit())
                FactorStrip(row: row)
                // Audit F2: leaves its season (under two dark hours above your horizon) within 30 nights.
                if let end = model.seasonEnds[row.target.id] {
                    Label("Season ends \(model.day(end))", systemImage: "calendar.badge.exclamationmark")
                        .font(.caption.bold()).foregroundStyle(Theme.warning)
                }
                let tags = LineTag.allCases.filter(row.target.lineTags.contains)
                if !tags.isEmpty {
                    Text(tags.map(\.label).joined(separator: " · "))
                        .font(.caption.bold())
                        .foregroundStyle(LineTagChip.color(tags[0]))
                }
                if let line = IntensityLine.text(row.target) {
                    Text(line)
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }
                Text(row.reason)
                    .font(.caption)
                    .foregroundStyle(.secondary)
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
            Text(error).font(.note).foregroundStyle(Theme.warning)
        }
    }
}

/// Line intensities on a row: "Hydrogen-alpha 650 · oxygen under 3.2 · sulfur about 60 rayleighs". Each value
/// is marked for what it is: plain = measured or published, "under" = survey limit, "about" = estimate (audit B7).
enum IntensityLine {
    static func text(_ t: Target) -> String? {
        if let l = t.lineIntensities { return l.rowText }
        if t.isRankedOnDust, let d = t.dust {
            return "\(d.density.label), visual extinction about " + DustMeasure.magnitudes(d.extinction)
        }
        if let mu = t.sbV, !t.kind.isCluster {
            return String(format: "Surface brightness %.1f", mu) + (t.isBrightnessEstimate ? " (estimate)" : "")
        }
        return nil
    }

    static func fmt(_ r: Double) -> String { r >= 10 ? String(format: "%.0f", r) : String(format: "%.1f", r) }
}

/// "From now" (audit F1): rank and re-time only the rest of tonight. Off for other nights.
struct FromNowToggle: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        Toggle(isOn: $model.fromNow) {
            VStack(alignment: .leading, spacing: 2) {
                Text("From now")
                Text("Count only the rest of tonight").font(.caption).foregroundStyle(.secondary)
            }
        }
        .disabled(model.nightOffset != 0)
    }
}

/// What "From now" is counting, under the lists it changes.
struct FromNowNote: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if model.fromNow, model.nightOffset == 0, let tracks = model.tracks {
            let c = tracks.context
            Label(text(tracks, c), systemImage: "clock.arrow.circlepath")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private func text(_ tracks: NightTracks, _ c: NightContext) -> String {
        if tracks.startStep >= c.steps.count {
            return "From now: tonight's dark window is over. Turn From now off to see the whole night."
        }
        if !tracks.isPartial { return "From now: it isn't dark yet, so the whole night counts." }
        return "From now: counting \(model.time(c.steps[tracks.startStep])) to \(model.time(c.darkEnd)); updates every 10 minutes."
    }
}
