import Charts
import PlannerCore
import SwiftUI
import UIKit

/// Target page (spec, Screens: Target detail). Phase 2: coordinates with copy buttons, score and
/// factors, altitude curve, framing preview, names, history flag; Phase 4 adds the integration panel.
struct TargetDetailView: View {
    @Environment(AppModel.self) private var model
    let id: String
    @State private var jnow = false
    @State private var copied: String?
    @State private var showMosaic = false

    var body: some View {
        if let row = model.row(for: id) {
            content(row)
        } else {
            ContentUnavailableView(model.nightOffset == 0 ? "Not in tonight's list" : "Not in this night's list", systemImage: "scope",
                                   description: Text("This target never clears your horizon from this site."))
        }
    }

    private func content(_ row: ScoredTarget) -> some View {
        let t = row.target
        let p = CoordinateFormat.position(of: t, jnow: jnow)
        let ra = CoordinateFormat.ra(p.ra), dec = CoordinateFormat.dec(p.dec)
        return List {
            // Aesthetics audit B7: the name large, what it is under it, the score ring at the right.
            Section {
                HStack(alignment: .top, spacing: Theme.Space.medium) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(t.commonName ?? t.displayName).font(.title2.bold())
                        Text(Self.subtitle(t)).font(.label).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: Theme.Space.small)
                    ScoreRing(score: row.score, band: row.band, dimmed: row.hidden != nil, size: 56)
                }
                .listRowInsets(EdgeInsets(top: Theme.Space.tight, leading: Theme.Space.tight, bottom: Theme.Space.tight,
                                          trailing: Theme.Space.tight))
                .listRowBackground(Color.clear)
                .accessibilityElement(children: .combine)
            }

            Section {
                VStack(alignment: .leading, spacing: 10) {
                    coordinateLine("Right ascension", ra)
                    coordinateLine("Declination", dec)
                    Picker("Epoch", selection: $jnow) {
                        Text("J2000").tag(false)
                        Text("JNow").tag(true)
                    }
                    .pickerStyle(.segmented)
                    Button {
                        copy("RA \(ra)  Dec \(dec)", label: "both")
                    } label: {
                        Label { Text(copied == "both" ? "Copied" : "Copy both") } icon: { CopySymbol(copied: copied == "both") }
                    }
                    .buttonStyle(.borderless)
                    Button {
                        model.showOnMap(t.id)
                    } label: {
                        Label("Show on map", systemImage: "map")
                    }
                    .buttonStyle(.borderless)
                }
                .padding(.vertical, 4)
            } header: {
                Text("Coordinates for the ASIAIR")
            }

            // Labelled with the night the picker shows, not always "tonight" (audit B4). One compact block (aesthetics
            // audit B7): the four factors with their values, then usable time, transit and the Moon as tiles.
            Section("\(model.nightLabel(model.nightOffset)) on \(model.rig.id)") {
                VStack(alignment: .leading, spacing: Theme.Space.medium) {
                    FactorBars(row: row)
                    HStack(spacing: Theme.Space.small) {
                        FactTile(label: "Usable", value: Scorer.formatHours(row.usableHours),
                                 detail: String(format: "of %.1f up", row.track.upMinutes / 60))
                        FactTile(label: "Transit", value: model.time(row.track.transit),
                                 detail: String(format: "peak %.0f°", row.track.maxAltitude))
                        if let sep = row.track.moonSeparation {
                            FactTile(label: "Moon", value: String(format: "%.0f%% lit", (model.tracks?.context.moonIllumination ?? 0) * 100),
                                     detail: String(format: "%.0f° away", sep))
                        }
                    }
                    Text(row.reason).font(.note).foregroundStyle(.secondary)
                    Text(Self.skyAndFill(row)).font(.note.monospacedDigit()).foregroundStyle(.secondary)
                    // Audit F15: a small target with company reads better with its neighbours named.
                    if let group = model.fieldGroup(for: t), group.mostWhole > 0 {
                        let n = group.mostWhole
                        Text("Shares the field with \(n) more catalog target\(n == 1 ? "" : "s"): see Also in this field.")
                            .font(.note).foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical, Theme.Space.tight)
            }

            IntegrationPanel(row: row)

            if let context = model.tracks?.context {
                Section(model.nightOffset == 0 ? "Altitude tonight" : "Altitude, night of \(model.nightLabel(model.nightOffset))") {
                    AltitudeChart(points: NightTracks.curve(for: t, in: context))
                }
            }

            SeasonSection(target: t)

            // Mosaics on for this rig: every target can be planned as one; otherwise only targets wider than the frame.
            if row.mosaic || row.mosaicSpec != nil || t.majArcmin / 60 > model.rig.fovLongDeg
                || model.settings.mosaicRigIDs.contains(model.rig.id) {
                Section {
                    if let m = row.mosaicSpec {
                        LabeledContent("Suggested grid", value: "\(m.label), \(Int((m.overlap * 100).rounded()))% overlap")
                    } else if !model.settings.mosaicRigIDs.contains(model.rig.id) {
                        Text("Mosaics are off for \(model.rig.id), so this target is ranked as a single frame. Turn them on in Settings, Rigs and filters.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Button("Plan as mosaic", systemImage: "square.grid.2x2") { showMosaic = true }
                } header: {
                    Text("Mosaic on \(model.rig.id)")
                }
            }

            Section("Framing on \(model.rig.name)") {
                FramingPreview(rig: model.rig, target: t)
                    .id("\(model.rig.id) \(model.rig.rotationDeg) \(model.rig.canRotate)")
                Button {
                    model.startFraming(t.id, openMap: true)
                } label: {
                    Label("Frame on map", systemImage: "viewfinder")
                }
            }
            .task(id: "\(t.id) \(model.rig.id) \(model.rig.cameraAngle) \(model.catalog != nil)") {
                await model.loadFieldGroup(for: t)
            }

            FieldNeighboursSection(target: t)

            BrightnessSection(target: t)

            Section("About") {
                LabeledContent("Size", value: String(format: "%.1f′ × %.1f′", t.majArcmin, t.minArcmin))
                if let v = t.vmag { LabeledContent("V magnitude", value: String(format: "%.1f", v)) }
                if let b = t.bmag { LabeledContent("B magnitude", value: String(format: "%.1f", b)) }
                if let sb = t.sbV, !t.isRankedOnDust {
                    LabeledContent("Surface brightness", value: String(format: "%.1f mag/arcsec²", sb))
                }
                if t.isBrightnessEstimate {
                    Text("Brightness is a type default, not a catalog value.").labelText()
                }
                let names = (t.otherNames + t.aliases).filter { !$0.isEmpty }
                if !names.isEmpty {
                    Text(names.joined(separator: ", ")).font(.footnote).foregroundStyle(.secondary)
                }
            }
        }
        .navigationTitle(t.displayName)
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $showMosaic) {
            MosaicEditorSheet(target: t, filter: row.filter, rig: model.rig,
                              start: model.userLog.activePlan?.entries.first { $0.targetID == t.id }?.mosaic ?? row.mosaicSpec)
                .environment(model)
        }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) { RigPicker() }
        }
    }

    /// "NGC 7000 · Emission nebula · Cygnus": the catalogue number only when the title is the common name.
    private static func subtitle(_ t: Target) -> String {
        var parts: [String] = []
        if t.commonName != nil { parts.append(t.displayName) }
        parts.append(t.kind.label)
        if let c = t.constellation { parts.append(Constellation.name(c)) }
        return parts.joined(separator: " · ")
    }

    /// "Mean sky 20.85 mag/arcsec² · fills 64% of the short side as a 2 × 2 mosaic"
    private static func skyAndFill(_ row: ScoredTarget) -> String {
        var parts: [String] = []
        if let sky = row.track.skyMu { parts.append(String(format: "Mean sky %.2f mag/arcsec²", sky)) }
        let fill = String(format: "fills %.0f%% of the short side", row.fill * 100)
        parts.append(fill + (row.mosaicSpec.map { " as a \($0.label) mosaic" } ?? (row.mosaic ? " (mosaic)" : "")))
        return parts.joined(separator: " · ")
    }

    private func coordinateLine(_ label: String, _ value: String) -> some View {
        HStack(alignment: .lastTextBaseline) {
            VStack(alignment: .leading, spacing: 2) {
                Text(label).font(.caption).foregroundStyle(.secondary)
                // One line, fixed-width face: every digit keeps its place when the epoch switches (aesthetics audit F1).
                Text(value).font(.system(.title2, design: .monospaced).weight(.semibold))
                    .lineLimit(1).minimumScaleFactor(0.6).textSelection(.enabled)
            }
            Spacer()
            Button {
                copy(value, label: label)
            } label: {
                CopySymbol(copied: copied == label)
            }
            .buttonStyle(.borderless)
            .accessibilityLabel("Copy \(label)")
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

/// Altitude through the dark window against the horizon profile, with the Moon. Drawn in the shared chart style
/// (aesthetics audit E2): white target, grey horizon, dashed Moon, hours in site time.
struct AltitudeChart: View {
    @Environment(AppModel.self) private var model
    let points: [CurvePoint]

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.small) {
            Chart {
                ForEach(points.indices, id: \.self) { i in
                    let p = points[i]
                    LineMark(x: .value("Time", p.date), y: .value("Altitude", clamp(p.horizon)),
                             series: .value("Series", "Horizon"))
                        .foregroundStyle(Theme.Series.horizon)
                        .lineStyle(Theme.Series.thinLine)
                    LineMark(x: .value("Time", p.date), y: .value("Altitude", clamp(p.moonAltitude)),
                             series: .value("Series", "Moon"))
                        .foregroundStyle(Theme.Series.moon)
                        .lineStyle(Theme.Series.moonLine)
                    LineMark(x: .value("Time", p.date), y: .value("Altitude", clamp(p.altitude)),
                             series: .value("Series", "Target"))
                        .foregroundStyle(Theme.Series.target)
                        .lineStyle(Theme.Series.line)
                }
            }
            .chartYScale(domain: 0...90)
            .nightAxes(values: [0, 30, 60, 90], timeZone: model.timeZone)
            .frame(height: Theme.Chart.full)
            ChartKey(items: [ChartKeyItem(.line(Theme.Series.target), "Target"),
                             ChartKeyItem(.line(Theme.Series.horizon), "Your horizon"),
                             ChartKeyItem(.dashed(Theme.Series.moon), "Moon")])
        }
        .accessibilityLabel("Altitude in degrees through the dark window")
    }

    private func clamp(_ v: Double) -> Double { min(max(v, 0), 90) }
}

/// The rig's field of view with the target ellipse to scale (real sky from Phase F, schematic before), north up and east
/// left like the ASIAIR's sky atlas. The frame's long side lies at the rig's position angle (`Rig.cameraAngle`),
/// so at the ASIAIR's 90° rotation it runs north to south (Jake's NGC 1499 framing, 2026-12-19). Build 177.1 and
/// earlier drew the frame across with the sky turned to it. A target without a position angle is drawn along the
/// long side (audit B3).
struct FramingPreview: View {
    @Environment(AppModel.self) private var model
    let rig: Rig
    let target: Target
    /// Camera rotation as the ASIAIR shows it.
    @State private var rotation: Double

    init(rig: Rig, target: Target) {
        self.rig = rig
        self.target = target
        _rotation = State(initialValue: rig.rotationDeg)
    }

    var body: some View {
        let tint = Color(white: 0.78)
        let longSide = Rig.longSide(forRotation: rotation)
        return VStack(alignment: .leading) {
            // Phase F: real sky from the map's engine and layers once the whole-sky pack is in; the schematic until then.
            if model.skyMap.packStatus == .ready {
                FramingSkyView(target: target, rig: rig, spec: MosaicSpec(rows: 1, columns: 1, angle: longSide), height: 220)
            } else {
                schematic(longSide: longSide, tint: tint)
            }
            // Audit F14 (package 7): the rig's rotation; the slider only with "Camera can rotate" on.
            if rig.canRotate {
                Slider(value: $rotation, in: 0...179, step: 1) { Text("Camera rotation") }
            }
            Text(String(format: "Rotation %.0f° as the ASIAIR shows it%@ · field %.2f° × %.2f° · north up, east left",
                        rotation, rig.canRotate ? "" : " (fixed)", rig.fovLongDeg, rig.fovShortDeg))
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
            if target.paDeg == nil {
                Text("Orientation unknown: the catalog has no position angle, so the outline is drawn along the frame.")
                    .font(.caption).foregroundStyle(.secondary)
            } else if target.isAngleFromSurvey {
                Text("Orientation from the survey: the catalogs have no position angle, so it comes from the outline fitted to the hydrogen-alpha survey.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .task { await model.skyMap.start() }
    }

    /// The schematic (no survey images): the frame and the target ellipse to scale.
    private func schematic(longSide: Double, tint: Color) -> some View {
            Canvas { ctx, size in
                let fovL = rig.fovLongDeg * 60, fovS = rig.fovShortDeg * 60
                // Screen extent of the turned frame, so it always fits.
                let t = longSide * .pi / 180
                let extentW = abs(fovL * sin(t)) + abs(fovS * cos(t))
                let extentH = abs(fovL * cos(t)) + abs(fovS * sin(t))
                let spanW = max(extentW, target.majArcmin) * 1.15
                let spanH = max(extentH, target.majArcmin) * 1.15
                let scale = min(size.width / spanW, size.height / spanH)
                let c = CGPoint(x: size.width / 2, y: size.height / 2)
                // Shapes are built with their long axis up (position angle 0); a position angle turns them
                // counterclockwise on a north-up, east-left chart.
                func turned(_ pa: Double) -> CGAffineTransform {
                    CGAffineTransform(translationX: c.x, y: c.y).rotated(by: -pa * .pi / 180)
                }
                let frame = Path(CGRect(x: -fovS * scale / 2, y: -fovL * scale / 2, width: fovS * scale, height: fovL * scale))
                    .applying(turned(longSide))
                ctx.stroke(frame, with: .color(.accentColor), lineWidth: 2)
                let a = target.majArcmin * scale, b = target.minArcmin * scale
                let pa = Mosaic.outlineAngle(target, gridAngle: longSide)
                let ellipse = Path(ellipseIn: CGRect(x: -b / 2, y: -a / 2, width: b, height: a)).applying(turned(pa))
                ctx.fill(ellipse, with: .color(tint.opacity(0.3)))
                ctx.stroke(ellipse, with: .color(tint), lineWidth: 1)
                ctx.draw(Text("N").font(.caption2.bold()).foregroundStyle(.secondary), at: CGPoint(x: c.x, y: 8))
                ctx.draw(Text("E").font(.caption2.bold()).foregroundStyle(.secondary), at: CGPoint(x: 8, y: c.y))
            }
            .frame(height: Theme.Chart.full)
    }
}

/// Relative intensity at a glance (Jake, 2026-12-17: no hour estimates; relative intensities are enough).
/// Audit package 3: the lines in words with tags (F5), four numbers per line where the survey measured the target
/// (F6), a percentile per line among measured targets that frame on the active rig (D8), and the brightness ladder
/// with Jake's own results beside known targets (F7, display only).
struct BrightnessSection: View {
    @Environment(AppModel.self) private var model
    let target: Target

    private var survey: SurveyEmission? { target.survey }

    var body: some View {
        if target.lineIntensities != nil || target.sbV != nil || target.dust != nil {
            Section {
                if let summary = target.lineSummary {
                    Text(summary).font(.callout.weight(.semibold))
                }
                let tags = LineTag.allCases.filter(target.lineTags.contains)
                if !tags.isEmpty {
                    HStack(spacing: 6) { ForEach(tags) { LineTagChip(tag: $0) } }
                }
                if let l = target.lineIntensities {
                    let stats = target.lineStatistics
                    if stats.isEmpty {
                        line(.hydrogen, l, surveyLimit: survey?.haLimit)
                        line(.oxygen, l, surveyLimit: survey?.oiiiLimit)
                        line(.sulfur, l, surveyLimit: survey?.siiLimit)
                    } else {
                        LineStatisticsGrid(stats: stats)
                    }
                    if let ratio = target.sulfurRatio {
                        // Sulfur options A (2026-12-20): the ratio the Sulfur-rich tag reads, and its basis.
                        LabeledContent("Sulfur to hydrogen-alpha", value: ratio.text).monospacedDigit()
                    }
                    if target.hasContinuum, let mu = target.sbV {
                        // Audit B10: also a reflection nebula. Shown only; ranking uses the line values.
                        LabeledContent("Reflected starlight", value: String(format: "about %.1f mag/arcsec²", mu))
                    }
                } else {
                    if let dust = target.dust {
                        DustRows(dust: dust)
                    }
                    if let mu = target.sbV, !target.isRankedOnDust {
                        LabeledContent("Surface brightness", value: String(format: "%.1f mag/arcsec²", mu)
                                       + (target.isBrightnessEstimate ? " (estimate)" : ""))
                    }
                }
                percentiles
                ladderRows
                if let survey, survey.source == .nsns, let fill = survey.haFill {
                    LabeledContent("Outline above 5 rayleighs in hydrogen-alpha",
                                   value: fill.formatted(.percent.precision(.fractionLength(0))))
                }
                // Aesthetics audit B7: how the numbers are made is one tap away, not a paragraph under the section.
                NavigationLink {
                    MethodNoteView(title: "How brightness is measured", text: footer)
                } label: {
                    Label("How these are measured", systemImage: "info.circle")
                }
            } header: {
                Text("Brightness")
            }
        }
    }

    /// One percentile per line among measured or published values of targets that frame on the rig (audit D8), each
    /// as a short line with a bar in the line's colour (aesthetics audit B7).
    @ViewBuilder private var percentiles: some View {
        if let index = model.brightnessIndex(for: model.rig) {
            if target.lineIntensities != nil {
                let lines = EmissionLine.allCases.compactMap { line in
                    index.percentile(of: target, line: line).map { (line: line, p: $0) }
                }
                if !lines.isEmpty {
                    VStack(alignment: .leading, spacing: Theme.Space.small) {
                        ForEach(lines.indices, id: \.self) { i in
                            let item = lines[i]
                            percentileBar(item.line.name, item.p, colour: Self.colour(item.line),
                                          note: "brighter than \(Int((item.p * 100).rounded()))% of \(index.count(item.line).formatted())")
                        }
                        Text("Among measured nebulae that fit \(model.rig.id).").font(.note).foregroundStyle(.secondary)
                    }
                    .padding(.vertical, Theme.Space.tight)
                }
            } else if target.isRankedOnDust, let p = index.percentile(of: target) {
                percentileBar("Dust", p, colour: Theme.Series.target,
                              note: "denser than \(Int((p * 100).rounded()))% of \(index.darkCount.formatted()) measured dark nebulae that fit \(model.rig.id)")
            } else if let p = index.percentile(of: target) {
                percentileBar("Brightness", p, colour: Theme.Series.target,
                              note: "brighter than \(Int((p * 100).rounded()))% of the catalog's \(target.kind.label.lowercased())s that fit \(model.rig.id)")
            }
        }
    }

    private func percentileBar(_ label: String, _ p: Double, colour: Color, note: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline) {
                Text(label).font(.label)
                Spacer(minLength: Theme.Space.small)
                Text(note).font(.note.monospacedDigit()).foregroundStyle(.secondary).lineLimit(2).multilineTextAlignment(.trailing)
            }
            GeometryReader { g in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color(.tertiarySystemFill))
                    Capsule().fill(colour).frame(width: g.size.width * max(0, min(p, 1)))
                }
            }
            .frame(height: 5)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(label): \(note)")
    }

    private static func colour(_ line: EmissionLine) -> Color {
        switch line {
        case .hydrogen: Theme.hydrogen
        case .oxygen: Theme.oxygen
        case .sulfur: Theme.sulfur
        }
    }

    /// Where the target sits among known targets, and the full ladder (audit F7).
    @ViewBuilder private var ladderRows: some View {
        if let rungs = BrightnessLadder.rungs(for: target, results: model.userLog.results, lookup: { model.target($0) }),
           rungs.count > 1 {
            let n = BrightnessLadder.neighbours(in: rungs)
            if let text = neighbourText(n.brighter, n.fainter) {
                Text(text).font(.callout)
            }
            NavigationLink {
                BrightnessLadderView(target: target, rungs: rungs)
            } label: {
                Label("Brightness ladder", systemImage: "chart.bar.doc.horizontal")
            }
        }
    }

    private func neighbourText(_ brighter: LadderRung?, _ fainter: LadderRung?) -> String? {
        func name(_ r: LadderRung) -> String { r.target.commonName ?? r.target.displayName }
        switch (brighter, fainter) {
        case let (b?, f?): return "Between \(name(b)) and \(name(f))"
        case let (b?, nil): return "Fainter than every target on the ladder; next brighter: \(name(b))"
        case let (nil, f?): return "Brighter than every target on the ladder; next fainter: \(name(f))"
        default: return nil
        }
    }

    private var footer: String {
        guard target.lineIntensities != nil else {
            if target.isRankedOnDust { return DustRows.footer(target) }
            let sb = "Mean surface brightness over the outline (V magnitudes per square arc-second; smaller is brighter)."
            return target.dust != nil ? sb + " " + DustRows.footer(target) : sb
        }
        var sources = "Rayleighs. Survey values are measured; published values come from papers; \"about\" marks an estimate by object type and \"under\" the survey's limit where it didn't detect a line."
        if !target.lineStatistics.isEmpty {
            sources += " Outline: the mean inside the outline, which rows and ranking use; it includes the Milky Way's glow along the sight line. Above surroundings: that mean minus a ring just outside the outline. Typical: the median. Bright parts: the brightest tenth."
        }
        if target.sulfurRatio != nil {
            sources += " Sulfur to hydrogen-alpha takes each line's surroundings off where hydrogen-alpha stands at least 30% above them; \"at least\" means hydrogen-alpha is too faint to measure, so its ceiling is used. Sulfur-rich: 0.35 or more, with at least 3 rayleighs of the nebula's own sulfur."
        }
        guard let survey else { return sources }
        if target.isRadioRemnant {
            return sources + " Survey values here are the brightness above a ring around the outline, from the \(survey.source.label): most remnants in Green's catalogue are found in radio and sit on the Milky Way's diffuse hydrogen-alpha."
                + (target.isSurveyMeasured ? "" : " Not separable from that glow, so ranking uses a guess of 10 rayleighs.")
        }
        return switch survey.source {
        case .nsns:
            sources + " Survey: \(survey.source.label) (DR0.2, about 10″); oxygen and sulfur are calibrated to about ±30%."
                + (target.isSurveyMeasured ? "" : " This target keeps its catalog value: it is too small for the survey.")
        case .finkbeiner:
            sources + " Survey: \(survey.source.label) (6′), south of the narrowband survey; hydrogen-alpha only."
        }
    }

    /// One line's intensity and what it is. A survey upper limit reads "under X rayleighs (survey limit)"; an
    /// estimate below a limit the survey set says both (audit B6, B7).
    private func line(_ line: EmissionLine, _ l: LineIntensities, surveyLimit: Double?) -> some View {
        let kind = l.kind(line), r = l.value(line)
        var text = LineStatistics.text(r, kind: kind) + " rayleighs (\(kind.label))"
        if kind != .limit, let surveyLimit {
            text = LineStatistics.text(r, kind: kind) + " rayleighs (\(kind.label); survey under " + LineStatistics.text(surveyLimit) + ")"
        }
        return LabeledContent(line.name, value: text).monospacedDigit()
    }
}

/// A method note on its own page: sentences as separate paragraphs.
struct MethodNoteView: View {
    let title: String
    let text: String

    var body: some View {
        List {
            ForEach(Array(MethodNote.paragraphs(text).enumerated()), id: \.offset) { _, paragraph in
                Text(paragraph).font(.callout)
            }
        }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// Outline, above surroundings, typical and bright parts per line (audit F6).
struct LineStatisticsGrid: View {
    let stats: [LineStatistics]

    var body: some View {
        Grid(alignment: .trailing, horizontalSpacing: 10, verticalSpacing: 6) {
            GridRow {
                Text("Rayleighs").gridColumnAlignment(.leading)
                Text("Outline")
                Text("Above\nsurroundings")
                Text("Typical")
                Text("Bright\nparts")
            }
            .font(.caption2.bold())
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.trailing)
            ForEach(stats) { s in
                GridRow {
                    Text(s.line.name).gridColumnAlignment(.leading)
                    Text(LineStatistics.text(s.outline, kind: s.kind))
                    Text(s.kind == .measured ? LineStatistics.text(s.aboveSurroundings, excess: true) : "—")
                    Text(s.kind == .measured ? LineStatistics.text(s.typical) : "—")
                    Text(s.kind == .measured ? LineStatistics.text(s.brightParts) : "—")
                }
            }
        }
        .font(.callout.monospacedDigit())
        .lineLimit(2)
        .minimumScaleFactor(0.8)
        .padding(.vertical, 2)
    }
}

struct LineTagChip: View {
    let tag: LineTag
    /// The smaller form for a list row.
    var compact = false

    var body: some View {
        Text(tag.label)
            .font(compact ? .caption.weight(.medium) : .caption.bold())
            .lineLimit(1)
            .padding(.horizontal, compact ? 7 : 8)
            .padding(.vertical, compact ? 2 : 3)
            .background(Capsule().fill(Self.color(tag).opacity(0.2)))
            .foregroundStyle(Self.color(tag))
    }

    static func color(_ tag: LineTag) -> Color {
        switch tag {
        case .oxygenRich: Theme.oxygen
        case .sulfurRich: Theme.sulfur
        }
    }
}

/// The target among known ones, brightest first, with Jake's finished integrations beside their targets
/// (audit F7; Jake, 2026-12-17: display only, nothing is computed from them).
struct BrightnessLadderView: View {
    let target: Target
    let rungs: [LadderRung]

    var body: some View {
        List {
            Section {
                ForEach(rungs) { r in
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(alignment: .firstTextBaseline) {
                            Text(r.target.displayName).font(r.isCurrent ? .headline : .body)
                            if let name = r.target.commonName {
                                Text(name).foregroundStyle(.secondary).lineLimit(1)
                            }
                            Spacer()
                            Text(value(r)).monospacedDigit()
                        }
                        ForEach(r.results.prefix(4)) { res in
                            Text("Your \(res.rigID) with \(res.filter.rawValue): \(Scorer.formatHours(res.hours)), \(String(format: "%.1f", res.snrDB)) decibels, \(res.date.formatted(date: .abbreviated, time: .omitted))")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                        if r.results.count > 4 {
                            Text("and \(r.results.count - 4) more").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .listRowBackground(r.isCurrent ? Color.accentColor.opacity(0.18) : nil)
                }
            } footer: {
                Text(BrightnessLadder.scale(for: target) == .surfaceBrightness
                     ? "Mean surface brightness in V magnitudes per square arc-second; smaller is brighter. Your results are the signal-to-noise you logged from PixInsight, shown as a record only."
                     : "Mean hydrogen-alpha inside the outline, in rayleighs. Known targets from the catalog, plus every target you logged a finished integration for. Your results are the signal-to-noise you logged from PixInsight, shown as a record only.")
            }
        }
        .navigationTitle("Brightness ladder")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func value(_ r: LadderRung) -> String {
        switch BrightnessLadder.scale(for: target) {
        case .surfaceBrightness?:
            return String(format: "%.1f", r.value) + (r.kind == .estimate ? " (estimate)" : "")
        default:
            return LineStatistics.text(r.value, kind: r.kind) + " rayleighs"
        }
    }
}
