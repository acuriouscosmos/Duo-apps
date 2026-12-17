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
            ContentUnavailableView("Not in tonight's list", systemImage: "scope",
                                   description: Text("This target never clears your horizon from this site."))
        }
    }

    private func content(_ row: ScoredTarget) -> some View {
        let t = row.target
        let p = CoordinateFormat.position(of: t, jnow: jnow)
        let ra = CoordinateFormat.ra(p.ra), dec = CoordinateFormat.dec(p.dec)
        return List {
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
                        Label(copied == "both" ? "Copied" : "Copy both", systemImage: "doc.on.doc")
                    }
                }
                .padding(.vertical, 4)
            } header: {
                Text("Coordinates for the ASIAIR")
            }

            Section("Tonight on \(model.rig.id)") {
                LabeledContent("Score", value: String(format: "%.0f", row.score))
                FactorStrip(row: row)
                Text(row.reason).font(.callout).foregroundStyle(row.hidden == nil ? Color.secondary : Color.orange)
                LabeledContent("Usable", value: String(format: "%.1f of %.1f hours up", row.usableHours, row.track.upMinutes / 60))
                LabeledContent("Transit", value: model.time(row.track.transit))
                LabeledContent("Highest", value: String(format: "%.0f°", row.track.maxAltitude))
                if let filter = row.filter {
                    LabeledContent("Suggested filter", value: filter.rawValue)
                }
                if let sky = row.track.skyMu {
                    LabeledContent("Mean sky", value: String(format: "%.2f mag/arcsec²", sky))
                }
                if let sep = row.track.moonSeparation {
                    LabeledContent("Moon", value: String(format: "%.0f%% lit, %.0f° away",
                                                         (model.tracks?.context.moonIllumination ?? 0) * 100, sep))
                }
                LabeledContent("Fill", value: String(format: "%.0f%% of the short side", row.fill * 100)
                               + (row.mosaicSpec.map { " as a \($0.label) mosaic" } ?? (row.mosaic ? " (mosaic)" : "")))
            }

            // Mosaics on for this rig: every target can be planned as one; otherwise only targets wider than the frame.
            if row.mosaic || row.mosaicSpec != nil || t.majArcmin / 60 > model.rig.fovLongDeg
                || model.settings.mosaicRigIDs.contains(model.rig.id) {
                Section {
                    if let m = row.mosaicSpec {
                        LabeledContent("Suggested grid", value: "\(m.label), \(Int((m.overlap * 100).rounded()))% overlap")
                    } else if !model.settings.mosaicRigIDs.contains(model.rig.id) {
                        Text("Mosaics are off for \(model.rig.id), so this target is ranked as a single frame. Turn them on in Settings, Rigs.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Button("Plan as mosaic", systemImage: "square.grid.2x2") { showMosaic = true }
                } header: {
                    Text("Mosaic on \(model.rig.id)")
                }
            }

            IntegrationPanel(row: row)

            if let context = model.tracks?.context {
                Section("Altitude tonight") {
                    AltitudeChart(points: NightTracks.curve(for: t, in: context))
                        .environment(\.timeZone, model.timeZone)
                }
            }

            Section("Framing on \(model.rig.name)") {
                FramingPreview(rig: model.rig, target: t)
            }

            BrightnessSection(target: t)

            if let survey = t.survey {
                SurveySection(target: t, survey: survey)
            }

            Section("About") {
                LabeledContent("Type", value: t.kind.label)
                if let c = t.constellation { LabeledContent("Constellation", value: c) }
                LabeledContent("Size", value: String(format: "%.1f′ × %.1f′", t.majArcmin, t.minArcmin))
                if let v = t.vmag { LabeledContent("V magnitude", value: String(format: "%.1f", v)) }
                if let b = t.bmag { LabeledContent("B magnitude", value: String(format: "%.1f", b)) }
                if let sb = t.sbV { LabeledContent("Surface brightness", value: String(format: "%.1f mag/arcsec²", sb)) }
                if t.isBrightnessEstimate {
                    Text("Brightness is a type default, not a catalog value.").font(.footnote).foregroundStyle(.orange)
                }
                let names = (t.otherNames + t.aliases).filter { !$0.isEmpty }
                if !names.isEmpty {
                    Text(names.joined(separator: ", ")).font(.footnote).foregroundStyle(.secondary)
                }
            }

            Section("History") {
                Picker("Status", selection: flagBinding) {
                    Text("None").tag(TargetFlag?.none)
                    ForEach(TargetFlag.allCases, id: \.self) { flag in
                        Text(flag.label).tag(TargetFlag?.some(flag))
                    }
                }
                .pickerStyle(.segmented)
            }
        }
        .navigationTitle(t.displayName)
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $showMosaic) {
            MosaicEditorSheet(target: t, filter: row.filter, rig: model.rig,
                              start: row.mosaicSpec ?? model.userLog.activePlan?.entries.first { $0.targetID == t.id }?.mosaic)
                .environment(model)
        }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) { RigPicker() }
        }
    }

    private var flagBinding: Binding<TargetFlag?> {
        Binding(get: { model.settings.flags[id] }, set: { model.setFlag($0, for: id) })
    }

    private func coordinateLine(_ label: String, _ value: String) -> some View {
        HStack(alignment: .lastTextBaseline) {
            VStack(alignment: .leading, spacing: 2) {
                Text(label).font(.caption).foregroundStyle(.secondary)
                Text(value).font(.title2.monospacedDigit().weight(.semibold)).textSelection(.enabled)
            }
            Spacer()
            Button {
                copy(value, label: label)
            } label: {
                Image(systemName: copied == label ? "checkmark" : "doc.on.doc")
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

/// Altitude through the dark window against the horizon profile, with the Moon.
struct AltitudeChart: View {
    let points: [CurvePoint]

    var body: some View {
        Chart {
            ForEach(points.indices, id: \.self) { i in
                let p = points[i]
                LineMark(x: .value("Time", p.date), y: .value("Altitude", clamp(p.altitude)),
                         series: .value("Series", "Target"))
                    .foregroundStyle(by: .value("Series", "Target"))
                LineMark(x: .value("Time", p.date), y: .value("Altitude", clamp(p.horizon)),
                         series: .value("Series", "Horizon"))
                    .foregroundStyle(by: .value("Series", "Horizon"))
                LineMark(x: .value("Time", p.date), y: .value("Altitude", clamp(p.moonAltitude)),
                         series: .value("Series", "Moon"))
                    .foregroundStyle(by: .value("Series", "Moon"))
                    .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 3]))
            }
        }
        .chartForegroundStyleScale(["Target": Color.yellow, "Horizon": Color.gray, "Moon": Color.cyan])
        .chartYScale(domain: 0...90)
        .chartYAxis { AxisMarks(values: [0, 30, 60, 90]) }
        .frame(height: 180)
    }

    private func clamp(_ v: Double) -> Double { min(max(v, 0), 90) }
}

/// The rig's field of view with the target ellipse to scale (schematic; no survey images).
struct FramingPreview: View {
    let rig: Rig
    let target: Target
    @State private var angle = 0.0

    var body: some View {
        let tint = KindIcon.color(target.kind)
        return VStack(alignment: .leading) {
            Canvas { ctx, size in
                let fovW = rig.fovLongDeg * 60, fovH = rig.fovShortDeg * 60
                let spanW = max(fovW, target.majArcmin) * 1.15
                let spanH = max(fovH, target.majArcmin) * 1.15
                let scale = min(size.width / spanW, size.height / spanH)
                let c = CGPoint(x: size.width / 2, y: size.height / 2)
                let frame = CGRect(x: c.x - fovW * scale / 2, y: c.y - fovH * scale / 2,
                                   width: fovW * scale, height: fovH * scale)
                ctx.stroke(Path(frame), with: .color(.accentColor), lineWidth: 2)
                let a = target.majArcmin * scale, b = target.minArcmin * scale
                let rotation = ((target.paDeg ?? 0) - angle) * .pi / 180
                let transform = CGAffineTransform(translationX: c.x, y: c.y).rotated(by: -rotation)
                let ellipse = Path(ellipseIn: CGRect(x: -b / 2, y: -a / 2, width: b, height: a)).applying(transform)
                ctx.fill(ellipse, with: .color(tint.opacity(0.3)))
                ctx.stroke(ellipse, with: .color(tint), lineWidth: 1)
            }
            .frame(height: 180)
            Slider(value: $angle, in: 0...180, step: 1) { Text("Camera angle") }
            Text(String(format: "Camera angle %.0f° · field %.2f° × %.2f°", angle, rig.fovLongDeg, rig.fovShortDeg))
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
        }
    }
}

/// Line brightness measured inside the target's outline from an all-sky survey (sky map plan, Phase 1).
/// Relative intensity at a glance (Jake, 2026-12-17: no hour estimates; relative intensities are enough):
/// Hα, OIII and SII in rayleighs with their sources, and where the target sits among comparable ones.
struct BrightnessSection: View {
    @Environment(AppModel.self) private var model
    let target: Target

    var body: some View {
        if target.lineIntensities != nil || target.sbV != nil {
            Section {
                if let l = target.lineIntensities {
                    line("Hydrogen-alpha", l.haR, l.haSource)
                    line("Oxygen III", l.oiiiR, l.oiiiSource)
                    line("Sulfur II", l.siiR, l.siiSource)
                } else if let mu = target.sbV {
                    LabeledContent("Surface brightness", value: String(format: "%.1f mag/arcsec²", mu)
                                   + (target.isBrightnessEstimate ? " (estimate)" : ""))
                }
                if let p = model.catalog?.brightnessPercentile(of: target) {
                    Text(percentileText(p)).font(.callout)
                }
            } header: {
                Text("Brightness")
            } footer: {
                Text(target.lineIntensities != nil
                     ? "Mean over the outline in rayleighs. Survey values are measured; published values come from papers; estimates are by object type."
                     : "Mean surface brightness over the outline (V magnitudes per square arc-second; smaller is brighter).")
            }
        }
    }

    private func line(_ name: String, _ r: Double, _ source: RatioSource) -> some View {
        LabeledContent(name, value: (r >= 10 ? String(format: "%.0f", r) : String(format: "%.1f", r))
                       + " rayleighs (\(source.shortLabel))")
            .monospacedDigit()
    }

    private func percentileText(_ p: Double) -> String {
        let pct = Int((p * 100).rounded())
        return target.lineIntensities != nil
            ? "Brighter in hydrogen-alpha than \(pct)% of the catalog's nebulae"
            : "Brighter than \(pct)% of the catalog's \(target.kind.label.lowercased())s"
    }
}

struct SurveySection: View {
    let target: Target
    let survey: SurveyEmission

    var body: some View {
        Section {
            line("Hydrogen-alpha", survey.haR, survey.haSNR)
            if survey.source == .nsns {
                line("Oxygen III", survey.oiiiR, survey.oiiiSNR)
                line("Sulfur II", survey.siiR, survey.siiSNR)
                if let fill = survey.haFill {
                    LabeledContent("Outline above 5 rayleighs in hydrogen-alpha",
                                   value: fill.formatted(.percent.precision(.fractionLength(0))))
                }
            }
            if let catalog = survey.catalogHaR, target.isSurveyMeasured {
                LabeledContent("Catalog estimate it replaces", value: String(format: "%.0f rayleighs", catalog))
                    .foregroundStyle(.secondary)
            }
        } header: {
            Text("Survey brightness")
        } footer: {
            Text(footer)
        }
    }

    private var footer: String {
        if target.isRadioRemnant {
            return "Brightness above a ring around the outline, from the \(survey.source.label): most remnants in Green's catalogue are found in radio and sit on the Milky Way's diffuse hydrogen-alpha. \(target.isSurveyMeasured ? "Ranking and hours use these values." : "Not separable from that glow, so ranking uses a guess of 10 rayleighs.")"
        }
        return switch survey.source {
        case .nsns:
            "Mean inside the outline from the \(survey.source.label) (DR0.2, about 10″). Oxygen and sulfur are calibrated to about ±30%. \(target.isSurveyMeasured ? "Ranking and hours use these values." : "This target keeps its catalog value: it is too small for the survey.")"
        case .finkbeiner:
            "Mean inside the outline from the \(survey.source.label) (6′), south of the narrowband survey. Hydrogen-alpha only."
        }
    }

    @ViewBuilder
    private func line(_ name: String, _ value: Double?, _ snr: Double?) -> some View {
        if let value {
            let detected = (snr ?? .infinity) >= SurveyEmission.minLineSNR && value > 0
            if detected {
                LabeledContent(name, value: String(format: "%.1f rayleighs", value))
            } else if let snr, snr != 0, value != 0 {
                LabeledContent(name, value: String(format: "under %.1f rayleighs", 3 * abs(value / snr)))
            } else {
                LabeledContent(name, value: "not detected")
            }
        }
    }
}
