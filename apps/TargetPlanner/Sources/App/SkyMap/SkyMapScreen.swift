import PlannerCore
import SwiftUI
import UIKit

/// The Map tab. One map view stays in place under every layout, so folding never rebuilds it and the sky does not
/// jump: the camera (centre and degrees per point) lives in the model and only the visible area changes.
/// Inner display: full-window map across the hinge; with the panel open (Layers, Search or a selected target's card)
/// the map takes the first half and the panel the second, split on the hinge. Outer display and book posture:
/// full-screen map, panel as a bottom sheet.
struct SkyMapScreen: View {
    @Environment(AppModel.self) private var model
    @Environment(\.horizontalSizeClass) private var horizontal
    @State private var panel: MapPanelKind?

    /// The panel shows Layers or Search when asked for, otherwise the framing's card or the selected target's card.
    private var showPanel: Bool { panel != nil || model.skyMap.framing != nil || model.skyMap.selectedID != nil }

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
                MapOverlayCanvas()
                    .frame(width: mapFrame.width, height: mapFrame.height)
                    .offset(x: mapFrame.minX, y: mapFrame.minY)
                    .allowsHitTesting(false)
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
                MapControls(map: map, panel: $panel)
                    .padding(controls)
                    .frame(width: mapFrame.width, height: mapFrame.height)
                    .offset(x: mapFrame.minX, y: mapFrame.minY)
                if split {
                    panelContent(map)
                        .padding(EdgeInsets(top: landscape ? insets.top : 0, leading: 0, bottom: insets.bottom,
                                            trailing: insets.trailing))
                        .frame(width: panelFrame.width, height: panelFrame.height)
                        .background(Color(.systemBackground))
                        .offset(x: panelFrame.minX, y: panelFrame.minY)
                }
            }
            .frame(width: full.width, height: full.height, alignment: .topLeading)
            .offset(x: -insets.leading, y: -insets.top)
            // A new selection stays in sight: the hinge split halves the map, and on the outer display the card's
            // sheet covers the lower part.
            .onChange(of: map.selectedID) {
                // While framing, the framing decides where the sky sits.
                guard map.framing == nil, let id = map.selectedID, let t = model.target(id) else { return }
                map.keepVisible(t, size: SIMD2(Double(mapFrame.width), Double(mapFrame.height)),
                                visibleHeight: horizontal == .regular ? 1 : 0.55)
            }
        }
        .background(Color.black)
        .sheet(isPresented: Binding(get: { showPanel && horizontal != .regular },
                                    set: { if !$0 { closePanel() } })) {
            panelContent(map)
                // Aesthetics audit C4: a darker, nearly opaque sheet, so text keeps its contrast over bright nebula
                // (the default glass turned red and orange and washed the gray text out).
                .scrollContentBackground(.hidden)
                .presentationBackground(Theme.mapSheet)
                .presentationDetents([.fraction(0.4), .large])
                .presentationBackgroundInteraction(.enabled(upThrough: .fraction(0.4)))
                // Layers scrolls in place at the short height, so the map stays in sight while a slider moves.
                .presentationContentInteraction(panel == .layers ? .scrolls : .automatic)
        }
        .task { await map.start() }
        .onAppear {
            // Screenshot scene: the Layers panel open over the map.
            if UserDefaults.standard.string(forKey: "skymapScene") == "layers-emission" { panel = .layers }
            let app = model
            map.tapHandler = { [weak app] p in app?.mapTapped(at: p) }
            map.longPressHandler = { [weak app] p in app?.mapLongPressed(at: p) }
        }
        .onChange(of: horizontal, initial: true) { map.compactLayout = horizontal != .regular }
        .task {
            // Map time and site: the start of astronomical darkness while it is ahead, otherwise now (or the scrubbed time).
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

    /// Layers or Search when open, otherwise the selected target's card. Each kind (and each target) gets its own
    /// navigation stack, so a page opened from one card does not stay pushed under the next.
    @ViewBuilder
    private func panelContent(_ map: SkyMapModel) -> some View {
        NavigationStack {
            Group {
                switch panel {
                case .layers:
                    MapPanel(map: map, done: { panel = nil })
                case .search:
                    MapSearchPanel(done: { panel = nil })
                case nil:
                    if map.framing != nil {
                        MapFramePanel(close: { map.framing = nil })
                    } else if let id = map.selectedID {
                        MapSelectionPanel(id: id, close: { map.selectedID = nil })
                    }
                }
            }
            // The title area covers text scrolled under it (audit C4). On the outer display it takes the sheet's
            // colour; the inner display's pane keeps the ordinary bar.
            .toolbarBackground(horizontal == .regular ? AnyShapeStyle(.bar) : AnyShapeStyle(Theme.mapSheet.opacity(1)),
                               for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
        }
        .id(panel.map { "\($0)" } ?? (map.framing != nil ? "framing" : nil) ?? map.selectedID ?? "none")
    }

    private func closePanel() {
        panel = nil
        model.skyMap.framing = nil
        model.skyMap.selectedID = nil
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

enum MapPanelKind: Hashable { case layers, search }

/// The map's own controls in Liquid Glass (aesthetics audit C3). Every control goes through this one modifier, so
/// a change of material is one edit.
extension View {
    func mapGlass(in shape: some Shape = Capsule(), interactive: Bool = false) -> some View {
        glassEffect(interactive ? .regular.interactive() : .regular, in: shape)
    }
}

/// Centre readout (one line; tap for the full readout and Copy), pack status, and one group of glass buttons: map
/// time, Search and Layers (aesthetics audit C3).
struct MapControls: View {
    let map: SkyMapModel
    @Binding var panel: MapPanelKind?
    @State private var copied = false
    @State private var expanded = false

    var body: some View {
        VStack(alignment: .leading) {
            HStack(alignment: .top) {
                readout
                Spacer(minLength: 0)
            }
            Spacer(minLength: 0)
            if map.showTimeBar {
                MapTimeBar(map: map)
                    .frame(maxWidth: .infinity)
                    .transition(.opacity)
            }
            HStack(alignment: .bottom) {
                VStack(alignment: .leading, spacing: 8) {
                    DetailOfferCard(map: map)
                    PackStatusBadge(map: map)
                }
                Spacer(minLength: 0)
                GlassEffectContainer(spacing: 8) {
                    VStack(alignment: .trailing, spacing: 8) {
                        Button {
                            map.showTimeBar.toggle()
                        } label: {
                            Label(clockText, systemImage: "clock")
                                .font(.subheadline.monospacedDigit())
                                .foregroundStyle(map.scrubbedTime == nil ? Color.primary : Theme.accent)
                                .padding(.horizontal, 12)
                                .frame(height: 44)
                                .mapGlass(interactive: true)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Map time \(clockText). Opens the time scrubber.")
                        VStack(spacing: 0) {
                            iconButton("Search", "magnifyingglass", on: panel == .search) {
                                panel = panel == .search ? nil : .search
                            }
                            Divider().frame(width: 28)
                            iconButton("Layers", "square.3.layers.3d", on: panel == .layers) {
                                panel = panel == .layers ? nil : .layers
                            }
                        }
                        .mapGlass(in: RoundedRectangle(cornerRadius: 22), interactive: true)
                    }
                }
            }
        }
        .motion(value: map.showTimeBar)
    }

    private func iconButton(_ title: String, _ symbol: String, on: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.body.weight(.medium))
                .foregroundStyle(on ? Theme.accent : Color.primary)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
    }

    /// One line (coordinates and field width); a tap opens the full readout with Copy, another tap closes it.
    @ViewBuilder private var readout: some View {
        let c = centre
        VStack(alignment: .leading, spacing: 4) {
            Button {
                expanded.toggle()
            } label: {
                if expanded {
                    VStack(alignment: .leading, spacing: 2) {
                        if map.camera.mode == .horizon {
                            Text("Azimuth \(Int(map.camera.longitude.rounded()) % 360)° \(Compass.point(azimuth: map.camera.longitude)) · Altitude \(Int(map.camera.latitude.rounded()))°")
                        }
                        Text("Right ascension \(CoordinateFormat.ra(c.ra))")
                        Text("Declination \(CoordinateFormat.dec(c.dec))")
                        Text("Field \(fieldText) · J2000 · \(timeText)").foregroundStyle(.secondary)
                    }
                } else {
                    Text("\(CoordinateFormat.ra(c.ra))  \(CoordinateFormat.dec(c.dec)) · \(fieldText)")
                        .lineLimit(1).minimumScaleFactor(0.8)
                }
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Map centre, right ascension \(CoordinateFormat.ra(c.ra)), declination \(CoordinateFormat.dec(c.dec)), field \(fieldText)")
            .accessibilityHint(expanded ? "Shows one line" : "Shows the full readout and Copy")
            if expanded {
                Button {
                    UIPasteboard.general.string = "\(CoordinateFormat.ra(c.ra)) \(CoordinateFormat.dec(c.dec))"
                    copied = true
                    Task {
                        try? await Task.sleep(for: .seconds(1.5))
                        copied = false
                    }
                } label: {
                    Label { Text(copied ? "Copied (J2000)" : "Copy coordinates") } icon: { CopySymbol(copied: copied) }
                        .foregroundStyle(Theme.accent)
                }
                .buttonStyle(.plain)
            }
        }
        .font(.caption.monospacedDigit())
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .mapGlass(in: RoundedRectangle(cornerRadius: expanded ? Theme.Corner.card : 18))
        .motion(value: expanded)
    }

    /// J2000 right ascension and declination of the centre (copied for the ASIAIR).
    private var centre: Equatorial { SkyFrames.equatorial(map.camera.centre(map.viewpoint)) }

    private var clockText: String {
        map.viewpoint.date.formatted(Date.FormatStyle(date: .omitted, time: .shortened, timeZone: map.timeZone))
    }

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
            case .retrying:
                badge("Sky detail download interrupted; trying again shortly", systemImage: "arrow.clockwise")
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
            if map.imageTrouble, map.settings.photo != .none || map.settings.showDust {
                badge("Photo and dust need a connection; showing what is saved.", systemImage: "wifi.slash")
            }
        }
    }

    private func badge(_ text: String, systemImage: String) -> some View {
        Label(text, systemImage: systemImage)
            .font(.caption)
            .lineLimit(3)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .mapGlass(in: RoundedRectangle(cornerRadius: Theme.Corner.card))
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
                Text("Download the survey area down to 26″ a pixel: \(mb(detail.allBytes - detail.bytes)), on Wi-Fi. The finest detail (13″, about \(mb(fine.allBytes / Int64(max(fine.all, 1)))) a region) then downloads where you zoom in. Later: Layers, Sky tiles.")
                    .font(.caption)
                    .fixedSize(horizontal: false, vertical: true)
                HStack {
                    Button {
                        map.settings.detailDownload = .accepted
                    } label: {
                        // Set on the label: the filled style's own white text is hard to read on the amber.
                        Text("Download").foregroundStyle(Theme.onAccent)
                    }
                    .buttonStyle(.borderedProminent)
                    Button("Not now") { map.settings.detailDownload = .declined }
                        .buttonStyle(.bordered)
                }
                .font(.callout)
            }
            .padding(12)
            .mapGlass(in: RoundedRectangle(cornerRadius: Theme.Corner.card))
            .frame(maxWidth: 340, alignment: .leading)
            // Aesthetics audit C3: the offer shows on one visit to the map. Left unanswered it counts as "Not now"
            // and the download stays in Layers, Sky tiles.
            .onDisappear {
                if map.settings.detailDownload == .notAsked { map.settings.detailDownload = .declined }
            }
        }
    }

    private func mb(_ bytes: Int64) -> String { ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file) }
}

/// Layers and status: emission lines (palette, line sliders, Brightness), view, photo and dust, targets, lines, tiles
/// and storage.
struct MapPanel: View {
    @Environment(AppModel.self) private var model
    @Bindable var map: SkyMapModel
    let done: () -> Void

    var body: some View {
        List {
            emissionSection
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
                Picker("Photo", selection: $map.settings.photo) {
                    ForEach(PhotoLayer.allCases, id: \.self) { Text($0.label).tag($0) }
                }
                if map.settings.photo != .none {
                    opacitySlider("Photo opacity", value: $map.settings.photoOpacity)
                }
                Toggle("Dust", isOn: $map.settings.showDust)
                if map.settings.showDust {
                    Picker("Dust survey", selection: $map.settings.dustSurvey) {
                        ForEach(DustLayer.allCases, id: \.self) { Text($0.label).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    opacitySlider("Dust opacity", value: $map.settings.dustOpacity)
                }
                Toggle("Dark nebula outlines (Lynds)", isOn: $map.settings.darkNebulaOutlines)
                    .disabled(map.settings.photo == .none && !map.settings.showDust)
                InfoRow(title: "About the photo and dust layers", text: "Under the emission lines; turn every line off to see the photo alone. Tiles load from CDS as you look around and stay in the cache (Storage). Pan-STARRS covers declination −30° and north; NSNS true colour is the narrowband survey's red, green and blue continuum (stars partly removed), over its own area. Dust shows in brown: Planck (353 to 857 gigahertz) is smooth at about 5′; AKARI (65 to 140 micrometres) is about 1′, sharper in dense clouds but grainy and striped in faint cirrus. AKARI's strips with no data, mostly near the ecliptic, are filled from Planck at AKARI's level around them, so they look a little softer. Dark nebula outlines show with the photo or dust, at least \(Int(MapOverlay.minimumOutlinePoints)) points across.")
            } header: {
                Text("Photo and dust")
            } footer: {
                Text("Shown under the emission lines.")
            }
            Section {
                Picker("Targets", selection: $map.settings.targetSet) {
                    Text("Off").tag(MapTargetSet.off)
                    Text("Tonight's best").tag(MapTargetSet.tonightsBest)
                    Text("All").tag(MapTargetSet.all)
                }
                .pickerStyle(.segmented)
                if map.settings.targetSet == .all {
                    ForEach(KindGroup.allCases) { group in
                        Toggle(isOn: kindBinding(group)) {
                            Label { Text(group.rawValue) } icon: { KindIcon(kind: group.iconKind) }
                        }
                    }
                }
            } header: {
                Text("Targets")
            } footer: {
                Text(targetsFooter)
            }
            Section("Layers") {
                Toggle("Stars (to magnitude 9)", isOn: $map.settings.showStars)
                Toggle("Star names", isOn: $map.settings.showStarNames)
                    .disabled(!map.settings.showStars)
                Toggle("Constellation lines", isOn: $map.settings.showConstellations)
                Toggle("Moon", isOn: $map.settings.showMoon)
            }
            Section {
                Toggle("Ground, horizon and compass points", isOn: $map.settings.showGround)
                Toggle("Meridian", isOn: $map.settings.showMeridian)
                Toggle("Altitude and azimuth grid", isOn: $map.settings.showAltAzGrid)
                Toggle("Equatorial grid (J2000)", isOn: $map.settings.showEquatorialGrid)
                InfoRow(title: "Horizon and map time", text: "The shaded band above the ground is your horizon from Settings, Site and sky (the orange line; flat 30° unless you drew one). The map opens at the start of astronomical darkness, or at the current time once it is dark; the clock button scrubs through tonight.")
            } header: {
                Text("Lines")
            }
            Section {
                LabeledContent("Status", value: statusText)
                LabeledContent("On this phone", value: ByteCountFormatter.string(fromByteCount: map.packBytesOnDisk,
                                                                                    countStyle: .file))
                if let m = map.manifest { LabeledContent("Survey", value: m.survey) }
                // The map's one-time "Sky detail" offer lives here afterwards (aesthetics audit C3).
                if map.packStatus == .ready, map.manifest != nil, !map.settings.detailDownload.downloads {
                    let detail = map.regionCounts(fine: false)
                    Button("Download sky detail (\(ByteCountFormatter.string(fromByteCount: detail.allBytes - detail.bytes, countStyle: .file)))",
                           systemImage: "arrow.down.circle") {
                        map.settings.detailDownload = .accepted
                        map.startDetail()
                    }
                }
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
        .navigationTitle("Layers")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Done", action: done)
            }
        }
    }

    /// Emission lines, first in Layers (2026-12-20 framework): palette grid, a row per line (switch, its own slider and
    /// caption), the overall Brightness, Reset brightness while a slider is off the middle, and the mixing in words.
    private var emissionSection: some View {
        Section {
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)], spacing: 8) {
                ForEach(EmissionPalette.allCases) { palette in
                    PaletteButton(palette: palette, selected: map.settings.palette == palette) {
                        map.settings.pick(palette)
                    }
                }
            }
            .padding(.vertical, 4)
            ForEach(EmissionLine.allCases, id: \.self) { line in
                lineRow(line)
            }
            VStack(alignment: .leading) {
                Text("Brightness (all lines)")
                Slider(value: $map.settings.brightness, in: 0...1) {
                    Text("Brightness (all lines)")
                } minimumValueLabel: {
                    Image(systemName: "sun.min")
                } maximumValueLabel: {
                    Image(systemName: "sun.max")
                }
            }
            if map.settings.levelsMoved {
                Button("Reset brightness") { map.settings.resetLevels() }
            }
        } header: {
            Text("Emission lines")
        } footer: {
            Text(EmissionMixing.description(map.settings.palette, on: map.settings.lines))
        }
    }

    /// One line: its switch, then its own slider with the gain and the faintest level it draws. HOO has no sulfur, so
    /// that row is dimmed; a line that is off keeps its slider value, dimmed.
    private func lineRow(_ line: EmissionLine) -> some View {
        let notInPalette = line == .sulfur && map.settings.palette == .hoo
        let on = map.settings.lines.contains(line)
        return VStack(alignment: .leading, spacing: 2) {
            Toggle(line.name, isOn: Binding(get: { map.settings.lines.contains(line) },
                                            set: { v in
                                                if v { map.settings.lines.insert(line) } else { map.settings.lines.remove(line) }
                                            }))
                .disabled(notInPalette)
            Slider(value: Binding(get: { map.settings.level(line) }, set: { map.settings.setLevel(line, $0) }), in: 0...1) {
                Text("\(line.name) brightness")
            } minimumValueLabel: {
                Image(systemName: "sun.min")
            } maximumValueLabel: {
                Image(systemName: "sun.max")
            }
            .disabled(notInPalette || !on)
            Text(notInPalette ? "Not in HOO"
                 : EmissionDisplay.caption(line, brightness: map.settings.brightness, level: map.settings.level(line)))
                .font(.caption)
                .foregroundStyle(.secondary)
                .monospacedDigit()
        }
        .opacity(notInPalette ? 0.5 : 1)
    }

    private func opacitySlider(_ title: String, value: Binding<Double>) -> some View {
        VStack(alignment: .leading) {
            Text("\(title) \(Int((value.wrappedValue * 100).rounded()))%")
            Slider(value: value, in: 0...1) { Text(title) }
        }
    }

    private var targetsFooter: String {
        let always = "The selected target (yellow) and your active plan's targets (green) and your shortlisted and in-progress targets (blue) always show; targets below the horizon hide while the ground is on."
        switch map.settings.targetSet {
        case .off: return always
        case .tonightsBest: return "The top \(MapOverlay.bestCount) on the Targets list for \(model.rig.id). " + always
        case .all: return "Every target at least \(Int(MapOverlay.minimumOutlinePoints)) points across at this zoom, of the kinds below; zoom in for smaller ones. Dashed circles have no catalog angle. " + always
        }
    }

    /// One switch per Targets-list kind group.
    private func kindBinding(_ group: KindGroup) -> Binding<Bool> {
        let kinds = Set(TargetKind.allCases.filter { KindGroup.of($0) == group })
        return Binding(get: { !map.settings.targetKinds.isDisjoint(with: kinds) },
                       set: { on in
                           if on { map.settings.targetKinds.formUnion(kinds) } else { map.settings.targetKinds.subtract(kinds) }
                       })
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
        .appBackground()
        .navigationTitle("Sky map credits")
    }

    private var credits: AttributedString {
        let text = Bundle.main.url(forResource: "SKY-CREDITS", withExtension: "md")
            .flatMap { try? String(contentsOf: $0, encoding: .utf8) } ?? "Credits file missing."
        let opts = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        return (try? AttributedString(markdown: text, options: opts)) ?? AttributedString(text)
    }
}

/// A palette in the Layers grid: three dots in the palette's colours for hydrogen-alpha, oxygen III and sulfur II, and
/// its name. The chosen one is filled.
struct PaletteButton: View {
    let palette: EmissionPalette
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            // Dots above the name: beside it, "Red, teal, yellow" was cut short on the outer display (CI run 223).
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 3) {
                    ForEach(Array(palette.dots.enumerated()), id: \.offset) { _, c in
                        Circle()
                            .fill(Color(red: c.x, green: c.y, blue: c.z))
                            .frame(width: 10, height: 10)
                    }
                }
                Text(palette.name)
                    .font(.callout)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
            .background(selected ? Color.accentColor.opacity(0.3) : Color(.tertiarySystemFill),
                        in: RoundedRectangle(cornerRadius: Theme.Corner.card))
            .overlay(RoundedRectangle(cornerRadius: Theme.Corner.card).strokeBorder(selected ? Color.accentColor : .clear, lineWidth: 1.5))
            .contentShape(RoundedRectangle(cornerRadius: Theme.Corner.card))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityLabel("Palette \(palette.name)")
    }
}
