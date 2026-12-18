import PlannerCore
import SwiftUI
import UIKit

/// The Map tab. One map view stays in place under every layout, so folding never rebuilds it and the sky does not
/// jump: the camera (centre and degrees per point) lives in the model and only the visible area changes.
/// Inner display: full-window map across the hinge; with the panel open the map takes the first half and the panel
/// the second, split on the hinge. Outer display and book posture: full-screen map, panel as a bottom sheet.
struct SkyMapScreen: View {
    @Environment(AppModel.self) private var model
    @Environment(\.horizontalSizeClass) private var horizontal
    @State private var showPanel = false

    var body: some View {
        let map = model.skyMap
        GeometryReader { proxy in
            let insets = proxy.safeAreaInsets
            let full = CGSize(width: proxy.size.width + insets.leading + insets.trailing,
                              height: proxy.size.height + insets.top + insets.bottom)
            let split = horizontal == .regular && showPanel
            let landscape = full.width > full.height
            // Map and panel frames in full-window coordinates; the hinge is the window's middle.
            let mapFrame = split ? (landscape ? CGRect(x: 0, y: 0, width: full.width / 2, height: full.height)
                                              : CGRect(x: 0, y: 0, width: full.width, height: full.height / 2))
                                 : CGRect(origin: .zero, size: full)
            let panelFrame = landscape ? CGRect(x: full.width / 2, y: 0, width: full.width / 2, height: full.height)
                                       : CGRect(x: 0, y: full.height / 2, width: full.width, height: full.height / 2)
            // Controls stay inside the safe area and at least 22 points off the hinge.
            let controls = controlInsets(full: full, insets: insets, split: split, landscape: landscape,
                                         regular: horizontal == .regular)

            ZStack(alignment: .topLeading) {
                SkyMapView(map: map)
                    .frame(width: mapFrame.width, height: mapFrame.height)
                    .offset(x: mapFrame.minX, y: mapFrame.minY)
                if map.settings.alignmentDiagnostics {
                    MapDiagnosticsCanvas(map: map)
                        .frame(width: mapFrame.width, height: mapFrame.height)
                        .offset(x: mapFrame.minX, y: mapFrame.minY)
                        .allowsHitTesting(false)
                }
                MapControls(map: map, showPanel: $showPanel)
                    .padding(controls)
                    .frame(width: mapFrame.width, height: mapFrame.height)
                    .offset(x: mapFrame.minX, y: mapFrame.minY)
                if split {
                    NavigationStack { MapPanel(map: map, showPanel: $showPanel) }
                        .padding(EdgeInsets(top: landscape ? insets.top : 0, leading: 0, bottom: insets.bottom,
                                            trailing: insets.trailing))
                        .frame(width: panelFrame.width, height: panelFrame.height)
                        .background(Color(.systemBackground))
                        .offset(x: panelFrame.minX, y: panelFrame.minY)
                }
            }
            .frame(width: full.width, height: full.height, alignment: .topLeading)
            .offset(x: -insets.leading, y: -insets.top)
        }
        .background(Color.black)
        .sheet(isPresented: Binding(get: { showPanel && horizontal != .regular }, set: { showPanel = $0 })) {
            NavigationStack { MapPanel(map: map, showPanel: $showPanel) }
                .presentationDetents([.fraction(0.4), .large])
                .presentationBackgroundInteraction(.enabled(upThrough: .fraction(0.4)))
        }
        .task { await map.start() }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didReceiveMemoryWarningNotification)) { _ in
            map.engine?.memoryWarning()
        }
    }

    private func controlInsets(full: CGSize, insets: EdgeInsets, split: Bool, landscape: Bool,
                               regular: Bool) -> EdgeInsets {
        var e = EdgeInsets(top: insets.top + 8, leading: insets.leading + 8, bottom: insets.bottom + 8,
                           trailing: insets.trailing + 8)
        if split {
            // The map's far edge is the hinge.
            if landscape { e.trailing = 22 } else { e.bottom = 22 }
        }
        return e
    }
}

/// Centre readout (tap to copy), field width, pack status and the panel button.
struct MapControls: View {
    let map: SkyMapModel
    @Binding var showPanel: Bool
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading) {
            HStack(alignment: .top) {
                Button {
                    let c = map.camera
                    UIPasteboard.general.string = "\(CoordinateFormat.ra(c.ra)) \(CoordinateFormat.dec(c.dec))"
                    copied = true
                    Task {
                        try? await Task.sleep(for: .seconds(1.5))
                        copied = false
                    }
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Right ascension \(CoordinateFormat.ra(map.camera.ra))")
                        Text("Declination \(CoordinateFormat.dec(map.camera.dec))")
                        Text(copied ? "Copied (J2000)" : "Field \(fieldText) · J2000")
                            .foregroundStyle(.secondary)
                    }
                    .font(.caption.monospacedDigit())
                    .padding(8)
                    .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 10))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Map centre. Tap to copy right ascension and declination.")
                Spacer(minLength: 0)
            }
            Spacer(minLength: 0)
            HStack(alignment: .bottom) {
                PackStatusBadge(map: map)
                Spacer(minLength: 0)
                Button {
                    showPanel.toggle()
                } label: {
                    Label("Layers", systemImage: "square.3.layers.3d")
                        .padding(10)
                        .background(.ultraThinMaterial, in: Capsule())
                }
                .buttonStyle(.plain)
            }
        }
    }

    private var fieldText: String {
        let w = map.camera.fieldWidth(size: map.viewSize)
        return w >= 10 ? String(format: "%.0f°", w) : w >= 1 ? String(format: "%.1f°", w) : String(format: "%.0f′", w * 60)
    }
}

struct PackStatusBadge: View {
    let map: SkyMapModel

    var body: some View {
        switch map.packStatus {
        case .idle, .ready:
            EmptyView()
        case .downloading(let done, let total):
            badge("Downloading the sky \(Int(Double(done) / Double(max(total, 1)) * 100))%", systemImage: "arrow.down.circle")
        case .failed(let message):
            Button {
                Task { await map.retry() }
            } label: {
                badge("Sky download failed. Tap to retry. \(message)", systemImage: "exclamationmark.triangle")
            }
            .buttonStyle(.plain)
        case .unavailable(let message):
            badge(message, systemImage: "exclamationmark.triangle")
        }
    }

    private func badge(_ text: String, systemImage: String) -> some View {
        Label(text, systemImage: systemImage)
            .font(.caption)
            .lineLimit(3)
            .padding(8)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 10))
            .frame(maxWidth: 320, alignment: .leading)
    }
}

/// Layers and status. Phase C adds the line switches, palette and Brightness; Phase D the targets picker.
struct MapPanel: View {
    @Bindable var map: SkyMapModel
    @Binding var showPanel: Bool

    var body: some View {
        List {
            Section("Layers") {
                Toggle("Emission (hydrogen-alpha red, oxygen green and blue)", isOn: $map.settings.showEmission)
                Toggle("Stars (to magnitude 9)", isOn: $map.settings.showStars)
            }
            Section {
                LabeledContent("Status", value: statusText)
                LabeledContent("On this phone", value: ByteCountFormatter.string(fromByteCount: map.packBytesOnDisk,
                                                                                    countStyle: .file))
                if let m = map.manifest { LabeledContent("Survey", value: m.survey) }
            } header: {
                Text("Sky tiles")
            } footer: {
                Text("The whole sky downloads once on first open. Detail packs come in a later update.")
            }
            Section("Diagnostics") {
                Toggle("Map alignment", isOn: $map.settings.alignmentDiagnostics)
            }
            Section {
                NavigationLink("Sky map credits") { SkyCreditsView() }
            }
        }
        .navigationTitle("Map")
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Done") { showPanel = false }
            }
        }
    }

    private var statusText: String {
        switch map.packStatus {
        case .idle: "Not started"
        case .downloading(let done, let total):
            "\(ByteCountFormatter.string(fromByteCount: done, countStyle: .file)) of \(ByteCountFormatter.string(fromByteCount: total, countStyle: .file))"
        case .ready: "Whole sky ready"
        case .failed(let m): "Failed: \(m)"
        case .unavailable(let m): m
        }
    }
}

/// Licences and credits for the bundled and downloaded sky data (SKY-CREDITS.md).
struct SkyCreditsView: View {
    var body: some View {
        ScrollView {
            Text(credits)
                .font(.footnote)
                .textSelection(.enabled)
                .padding()
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .navigationTitle("Sky map credits")
    }

    private var credits: AttributedString {
        let text = Bundle.main.url(forResource: "SKY-CREDITS", withExtension: "md")
            .flatMap { try? String(contentsOf: $0, encoding: .utf8) } ?? "Credits file missing."
        let opts = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        return (try? AttributedString(markdown: text, options: opts)) ?? AttributedString(text)
    }
}
