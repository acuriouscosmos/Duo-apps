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
                if map.settings.showGround {
                    MapLabelsCanvas(map: map)
                        .frame(width: mapFrame.width, height: mapFrame.height)
                        .offset(x: mapFrame.minX, y: mapFrame.minY)
                        .allowsHitTesting(false)
                }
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
        .task {
            // Map time and site: now at night, otherwise the middle of tonight's dark window.
            while !Task.isCancelled {
                refreshViewpoint()
                try? await Task.sleep(for: .seconds(30))
            }
        }
        .onAppear { refreshViewpoint() }
        .onChange(of: model.settings.site) { refreshViewpoint() }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didReceiveMemoryWarningNotification)) { _ in
            map.engine?.memoryWarning()
        }
    }

    private func refreshViewpoint() {
        model.skyMap.refreshViewpoint(observer: model.site, horizon: model.settings.site.horizon, night: model.night,
                                      timeZone: model.timeZone)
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
                    let c = centre
                    UIPasteboard.general.string = "\(CoordinateFormat.ra(c.ra)) \(CoordinateFormat.dec(c.dec))"
                    copied = true
                    Task {
                        try? await Task.sleep(for: .seconds(1.5))
                        copied = false
                    }
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        if map.camera.mode == .horizon {
                            Text("Azimuth \(Int(map.camera.longitude.rounded()) % 360)° \(Compass.point(azimuth: map.camera.longitude)) · Altitude \(Int(map.camera.latitude.rounded()))°")
                        }
                        Text("Right ascension \(CoordinateFormat.ra(centre.ra))")
                        Text("Declination \(CoordinateFormat.dec(centre.dec))")
                        Text(copied ? "Copied (J2000)" : "Field \(fieldText) · J2000 · \(timeText)")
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
                VStack(alignment: .leading, spacing: 8) {
                    DetailOfferCard(map: map)
                    PackStatusBadge(map: map)
                }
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

    /// J2000 right ascension and declination of the centre (copied for the ASIAIR).
    private var centre: Equatorial { SkyFrames.equatorial(map.camera.centre(map.viewpoint)) }

    private var timeText: String {
        let t = map.viewpoint.date.formatted(Date.FormatStyle(date: .omitted, time: .shortened, timeZone: map.timeZone))
        return map.timeIsNow ? "Sky now" : "Sky at \(t) tonight"
    }

    private var fieldText: String {
        let w = map.camera.fieldWidth(size: map.viewSize)
        return w >= 10 ? String(format: "%.0f°", w) : w >= 1 ? String(format: "%.1f°", w) : String(format: "%.0f′", w * 60)
    }
}

struct PackStatusBadge: View {
    let map: SkyMapModel

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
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
            switch map.detail {
            case .idle:
                EmptyView()
            case .downloading(let p):
                badge("Sky detail \(Int(p.fraction * 100))% · file \(p.file) of \(p.files)", systemImage: "arrow.down.circle")
            case .waitingForWiFi:
                badge("Sky detail waits for Wi-Fi (Storage can allow cellular)", systemImage: "wifi")
            case .failed(let message):
                Button {
                    map.startDetail()
                } label: {
                    badge("Sky detail download stopped. Tap to retry. \(message)", systemImage: "exclamationmark.triangle")
                }
                .buttonStyle(.plain)
            }
            if map.surveyTrouble {
                badge("Finest detail needs a connection; showing the packs.", systemImage: "wifi.slash")
            }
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

/// Offered once the whole sky is in: the detail download with its real size.
struct DetailOfferCard: View {
    @Bindable var map: SkyMapModel

    var body: some View {
        if map.packStatus == .ready, map.settings.detailDownload == .notAsked, map.manifest != nil {
            let detail = map.regionCounts(fine: false)
            let fine = map.regionCounts(fine: true)
            VStack(alignment: .leading, spacing: 8) {
                Text("Sky detail").font(.headline)
                Text("Download the survey area down to 26″ a pixel: \(mb(detail.allBytes - detail.bytes)), on Wi-Fi. The finest detail (13″, about \(mb(fine.allBytes / Int64(max(fine.all, 1)))) a region) then downloads where you zoom in.")
                    .font(.caption)
                    .fixedSize(horizontal: false, vertical: true)
                HStack {
                    Button("Download") { map.settings.detailDownload = .accepted }
                        .buttonStyle(.borderedProminent)
                    Button("Not now") { map.settings.detailDownload = .declined }
                        .buttonStyle(.bordered)
                }
                .font(.callout)
            }
            .padding(12)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 12))
            .frame(maxWidth: 340, alignment: .leading)
        }
    }

    private func mb(_ bytes: Int64) -> String { ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file) }
}

/// Layers and status: view, line switches and Brightness, lines, tiles and storage. Phase D adds the targets picker.
struct MapPanel: View {
    @Bindable var map: SkyMapModel
    @Binding var showPanel: Bool

    var body: some View {
        List {
            Section {
                Picker("View", selection: Binding(get: { map.camera.mode }, set: { map.setMode($0) })) {
                    Text("Horizon").tag(SkyMapMode.horizon)
                    Text("Equatorial").tag(SkyMapMode.equatorial)
                }
                .pickerStyle(.segmented)
            } header: {
                Text("View")
            } footer: {
                Text(map.camera.mode == .horizon ? "Zenith up, as you see the sky from your site."
                                                 : "North up and east left, as in the ASIAIR atlas.")
            }
            Section {
                Toggle("Hydrogen-alpha", isOn: $map.settings.showHydrogen)
                Toggle("Oxygen III", isOn: $map.settings.showOxygen)
                Toggle("Sulfur II", isOn: $map.settings.showSulfur)
                VStack(alignment: .leading) {
                    Text("Brightness")
                    Slider(value: $map.settings.brightness, in: 0...1) {
                        Text("Brightness")
                    } minimumValueLabel: {
                        Image(systemName: "sun.min")
                    } maximumValueLabel: {
                        Image(systemName: "sun.max")
                    }
                }
            } header: {
                Text("Emission lines")
            } footer: {
                Text(EmissionDisplay.paletteDescription(map.settings.lines))
            }
            Section("Layers") {
                Toggle("Stars (to magnitude 9)", isOn: $map.settings.showStars)
            }
            Section {
                Toggle("Ground, horizon and compass points", isOn: $map.settings.showGround)
                Toggle("Meridian", isOn: $map.settings.showMeridian)
                Toggle("Altitude and azimuth grid", isOn: $map.settings.showAltAzGrid)
                Toggle("Equatorial grid (J2000)", isOn: $map.settings.showEquatorialGrid)
            } header: {
                Text("Lines")
            } footer: {
                Text("The shaded band above the ground is your horizon from Settings, Site. The time is now at night; in the day the map shows the middle of tonight's dark hours.")
            }
            Section {
                LabeledContent("Status", value: statusText)
                LabeledContent("On this phone", value: ByteCountFormatter.string(fromByteCount: map.packBytesOnDisk,
                                                                                    countStyle: .file))
                if let m = map.manifest { LabeledContent("Survey", value: m.survey) }
                NavigationLink("Storage") { SkyStorageView(map: map) }
            } header: {
                Text("Sky tiles")
            } footer: {
                Text("The whole sky downloads once on first open. Detail downloads by region; Storage has the sizes.")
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
