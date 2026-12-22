import PlannerCore
import SwiftUI

extension View {
    /// The rig, and the night when the screen follows the night picker, under the screen title: "FRA400 · Sunday
    /// night". Both stay in sight when the outer display moves the toolbar's pickers into its side bar or the
    /// overflow menu (aesthetics audit C1).
    func rigSubtitle(_ model: AppModel, night: Bool) -> some View {
        navigationSubtitle(night ? "\(model.rig.id) · \(model.nightName)" : model.rig.id)
    }
}

extension AppModel {
    /// "Tonight", or the evening's weekday for a later night: "Sunday night".
    var nightName: String {
        nightOffset == 0 ? "Tonight" : DateLabels.string(nightDay(nightOffset), format: "EEEE", timeZone: timeZone) + " night"
    }
}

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

/// The object type as a small glyph in the text colour (aesthetics audit A3). Drawn for the purpose: no clouds,
/// because clouds mean weather in this app, and no colour, because colour means verdicts and lines.
struct KindIcon: View {
    let kind: TargetKind

    var body: some View {
        KindGlyph(kind: kind)
            .frame(width: 18, height: 18)
            .accessibilityLabel(kind.label)
    }
}

/// One closed outline per type, filled with the foreground style:
/// emission nebula a solid patch; dark nebula the same patch hollow; reflection nebula a hollow patch around a
/// star; planetary nebula a ring around a star; supernova remnant a broken ring; galaxy a tilted ellipse with a
/// core; open cluster loose stars; globular cluster a core in a ring of stars; cluster with nebula stars in a patch.
// nonisolated: `Shape` is Sendable, so its conformance can't be tied to the main actor (the app target's default).
nonisolated struct KindGlyph: Shape {
    let kind: TargetKind

    func path(in rect: CGRect) -> Path {
        let s = min(rect.width, rect.height)
        let origin = CGPoint(x: rect.midX - s / 2, y: rect.midY - s / 2)
        func dot(_ x: CGFloat, _ y: CGFloat, _ r: CGFloat) -> Path {
            Path(ellipseIn: CGRect(x: origin.x + (x - r) * s, y: origin.y + (y - r) * s, width: 2 * r * s, height: 2 * r * s))
        }
        let line = StrokeStyle(lineWidth: 0.09 * s, lineCap: .round, lineJoin: .round)
        let patch = dot(0.36, 0.42, 0.24).union(dot(0.63, 0.40, 0.22)).union(dot(0.52, 0.63, 0.24))
        var p = Path()
        switch kind {
        case .emission:
            p = patch
        case .dark:
            p = patch.strokedPath(line)
        case .reflection:
            p = patch.strokedPath(line)
            p.addPath(dot(0.50, 0.48, 0.08))
        case .pn:
            p = dot(0.5, 0.5, 0.33).strokedPath(line)
            p.addPath(dot(0.5, 0.5, 0.09))
        case .snr:
            p = dot(0.5, 0.5, 0.35).strokedPath(StrokeStyle(lineWidth: 0.09 * s, lineCap: .round,
                                                           dash: [0.24 * s, 0.17 * s]))
        case .galaxy:
            let ellipse = Path(ellipseIn: CGRect(x: -0.44 * s, y: -0.18 * s, width: 0.88 * s, height: 0.36 * s))
            let turn = CGAffineTransform(translationX: rect.midX, y: rect.midY).rotated(by: -.pi / 6)
            p = ellipse.applying(turn).strokedPath(line)
            p.addPath(dot(0.5, 0.5, 0.10))
        case .openCluster:
            for (x, y) in [(0.24, 0.30), (0.62, 0.20), (0.46, 0.52), (0.78, 0.58), (0.28, 0.76)] as [(CGFloat, CGFloat)] {
                p.addPath(dot(x, y, 0.08))
            }
        case .globular:
            p = dot(0.5, 0.5, 0.17)
            for i in 0..<8 {
                let a = CGFloat(i) * .pi / 4
                p.addPath(dot(0.5 + 0.36 * cos(a), 0.5 + 0.36 * sin(a), 0.05))
            }
        case .clusterNebula:
            p = patch.strokedPath(line)
            for (x, y) in [(0.38, 0.42), (0.60, 0.40), (0.52, 0.62)] as [(CGFloat, CGFloat)] {
                p.addPath(dot(x, y, 0.07))
            }
        }
        return p
    }
}

/// The score as a small ring: how full says how high, the colour says good, marginal or poor (aesthetics audit
/// B3). The only colour on a target row.
struct ScoreRing: View {
    let score: Double
    var band: ScoreBand
    var dimmed = false
    /// 38 in a list row; larger in the target page's header.
    var size: CGFloat = 38

    static func colour(_ band: ScoreBand) -> Color {
        switch band {
        case .good: Theme.good
        case .marginal: Theme.marginal
        case .poor: Theme.poor
        }
    }

    var body: some View {
        let line: CGFloat = size > 44 ? 5 : 4
        ZStack {
            Circle().stroke(Color(.tertiarySystemFill), lineWidth: line)
            Circle().trim(from: 0, to: min(max(score / 100, 0), 1))
                .stroke(dimmed ? Color.secondary : Self.colour(band), style: StrokeStyle(lineWidth: line, lineCap: .round))
                .rotationEffect(.degrees(-90))
            Text(String(format: "%.0f", score))
                .font((size > 44 ? Font.title3 : Font.footnote).monospacedDigit().weight(.semibold))
                .foregroundStyle(dimmed ? .secondary : .primary)
                .contentTransition(.numericText(value: score))
        }
        .padding(line / 2)
        .frame(width: size, height: size)
        // The number rolls and the ring sweeps to a new score when the night or the rig changes (audit D1).
        .motion(value: score)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Score \(Int(score.rounded()))")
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
                Capsule().fill(ScoreRing.colour(ScoreBand(fraction: value)))
                    .frame(width: 24 * max(0, min(value, 1)))
            }
            .frame(width: 24, height: 5)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(label) \(Int((value * 100).rounded())) percent")
    }
}

/// The four score factors on the target page (aesthetics audit B7): two by two, each with its name, its value out
/// of 100 and a bar in the score's colours.
struct FactorBars: View {
    let row: ScoredTarget

    var body: some View {
        Grid(horizontalSpacing: Theme.Space.large, verticalSpacing: Theme.Space.small) {
            GridRow { bar(.time); bar(.framing) }
            GridRow { bar(.brightness); bar(.seeing) }
        }
    }

    private func bar(_ factor: ScoreFactor) -> some View {
        let value = max(0, min(row.value(of: factor), 1))
        return VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text(factor.label).font(.label).foregroundStyle(.secondary)
                Spacer(minLength: Theme.Space.tight)
                Text("\(Int((value * 100).rounded()))").font(.value)
            }
            GeometryReader { g in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color(.tertiarySystemFill))
                    Capsule().fill(ScoreRing.colour(ScoreBand(fraction: value))).frame(width: g.size.width * value)
                }
            }
            .frame(height: 5)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(factor.label) \(Int((value * 100).rounded())) out of 100")
    }
}

/// A small tile: what it is, its value, and an optional second line (aesthetics audit E1, B7).
struct FactTile: View {
    let label: String
    let value: String
    var detail: String?
    var symbol: String?
    /// Take the height the row offers, so tiles side by side end level when one value wraps.
    var fillHeight = false

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            if let symbol {
                Label(label, systemImage: symbol).font(.note).foregroundStyle(.secondary)
            } else {
                Text(label).font(.note).foregroundStyle(.secondary)
            }
            Text(value).font(.value).lineLimit(2).minimumScaleFactor(0.8)
            if let detail {
                Text(detail).font(.note.monospacedDigit()).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.8)
            }
        }
        .padding(Theme.Space.small)
        .frame(maxWidth: .infinity, minHeight: 54, maxHeight: fillHeight ? .infinity : nil, alignment: .topLeading)
        .background(Color(.tertiarySystemFill), in: RoundedRectangle(cornerRadius: Theme.Corner.chip))
        .accessibilityElement(children: .combine)
    }
}

/// One row of the ranked list, three lines (aesthetics audit B3): the name and the score ring; what decides the
/// night (usable hours, peak altitude, transit); then only what is notable. The factor bars and line strengths
/// are on the target page, where there is room to label them.
struct TargetRow: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dynamicTypeSize) private var typeSize
    @AppStorage(TargetImageModel.key) private var picturesOn = true
    let row: ScoredTarget

    /// The very large text sizes need the width for the words.
    private var showsPicture: Bool { picturesOn && !typeSize.isAccessibilitySize }

    var body: some View {
        HStack(spacing: Theme.Space.medium) {
            if showsPicture { TargetThumbnail(target: row.target).opacity(row.hidden != nil ? 0.6 : 1) }
            lines
        }
        .padding(.vertical, 2)
    }

    private var lines: some View {
        let hidden = row.hidden != nil
        return VStack(alignment: .leading, spacing: Theme.Space.tight) {
            HStack(spacing: Theme.Space.small) {
                // The type glyph sits on the picture's corner when there is one.
                if !showsPicture { KindIcon(kind: row.target.kind).foregroundStyle(.secondary) }
                Text(row.target.displayName).font(.rowTitle).lineLimit(1).layoutPriority(1)
                if let name = row.target.commonName {
                    Text(name).font(.subheadline).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.85)
                }
                if model.settings.flags[row.target.id] == .inProgress {
                    Image(systemName: "hourglass").font(.footnote).foregroundStyle(.secondary).accessibilityLabel("In progress")
                } else if model.settings.flags[row.target.id] == .shortlist {
                    Image(systemName: "bookmark.fill").font(.footnote).foregroundStyle(.secondary).accessibilityLabel("Shortlist")
                }
                Spacer(minLength: Theme.Space.small)
                ScoreRing(score: row.score, band: row.band, dimmed: hidden)
            }
            // No filter here: the model's pick carried no information for emission targets (audit B11).
            Text(facts)
                .font(.value)
                .foregroundStyle(hidden ? .secondary : .primary)
                .lineLimit(1)
                .minimumScaleFactor(0.85)
            notable
        }
    }

    /// "5.2 hours · peak 72° · transit 11:40 PM"
    private var facts: String {
        var parts = [String(format: "%.1f hours", row.usableHours), String(format: "peak %.0f°", row.track.maxAltitude)]
        if row.track.transit != nil { parts.append("transit \(model.time(row.track.transit))") }
        return parts.joined(separator: " · ")
    }

    private var hasNotable: Bool {
        row.hidden != nil || row.limitNote != nil || model.seasonEnds[row.target.id] != nil || row.mosaic
            || row.mosaicSpec != nil || LineTag.allCases.contains(where: row.target.lineTags.contains)
    }

    /// Line 3: a hidden row's reason; else the limiting factor, line tags, mosaic and a season about to end.
    @ViewBuilder private var notable: some View {
        if row.hidden != nil {
            Label(row.reason, systemImage: "eye.slash").font(.note).foregroundStyle(.secondary).lineLimit(2)
        } else if hasNotable {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: Theme.Space.small) { notableItems }
                VStack(alignment: .leading, spacing: Theme.Space.tight) { notableItems }
            }
        }
    }

    @ViewBuilder private var notableItems: some View {
        if let note = row.limitNote {
            Text(note).font(.note).foregroundStyle(.secondary).lineLimit(1)
        }
        ForEach(LineTag.allCases.filter(row.target.lineTags.contains)) { LineTagChip(tag: $0, compact: true) }
        if let m = row.mosaicSpec {
            StateChip(text: "Mosaic \(m.label)", systemImage: "square.grid.2x2")
        } else if row.mosaic {
            StateChip(text: "Mosaic", systemImage: "square.grid.2x2")
        }
        // Audit F2: leaves its season (under two dark hours above your horizon) within 30 nights.
        if let end = model.seasonEnds[row.target.id] {
            Label("Season ends \(model.day(end))", systemImage: "calendar.badge.exclamationmark")
                .font(.note.weight(.semibold)).foregroundStyle(Theme.warning).lineLimit(1)
        }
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
