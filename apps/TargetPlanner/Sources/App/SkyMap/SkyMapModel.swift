import Foundation
import Network
import Observation
import PlannerCore
import UIKit

/// The map's state, owned by AppModel so it outlives any view: camera, layer switches, tile pack status and the
/// last frame's diagnostics. Saved to Application Support/skymap.json (not PlannerSettings: a pan must not re-rank).
@MainActor @Observable
final class SkyMapModel {
    /// The detail download across region files (Phase C).
    enum DetailStatus: Equatable {
        case idle
        case downloading(DetailProgress)
        /// A file failed; the download waits a moment and tries again by itself (DetailRetry).
        case retrying
        case waitingForWiFi
        case failed(String)
    }

    enum PackStatus: Equatable {
        case idle
        case downloading(done: Int64, total: Int64)
        case ready
        case failed(String)
        case unavailable(String)
    }

    /// Layer switches and the diagnostic. Its `camera` field is only written when saving: the live camera is a
    /// separate property so a pan redraws the readout and the map, not every view that reads a switch.
    var settings: SkyMapSettings {
        didSet {
            guard settings != oldValue else { return }
            scheduleSave()
            applyToEngine()
            if settings.detailDownload != oldValue.detailDownload || settings.cellularPacks != oldValue.cellularPacks {
                startDetail()
            }
            if settings.showDust, settings.dustSurvey == .planck,
               !oldValue.showDust || oldValue.dustSurvey != .planck { prefetchDust() }
            requestDraw()
        }
    }
    var camera: SkyCamera {
        didSet {
            guard camera != oldValue else { return }
            scheduleSave()
            scheduleFineCheck()
            requestDraw()
        }
    }
    /// Site and map time for the horizon mode, the ground and the meridian (refreshed by the screen every 30 seconds).
    private(set) var viewpoint = SkyViewpoint(observer: Site.home.observer, date: .now) {
        didSet {
            guard viewpoint != oldValue else { return }
            moon = MapMoon(viewpoint: viewpoint)
            requestDraw()
        }
    }
    /// The Moon at the map's time (Phase G); nil until the first refresh.
    private(set) var moon: MapMoon?
    /// Tonight's span for the time scrubber, and the default time (Phase G).
    private(set) var timeline: MapTimeline?
    /// A time picked on the scrubber; nil follows the default (dusk while ahead, otherwise now). Not saved: the map
    /// opens at the default each launch, and a time outside tonight's span (the night moved on) is dropped.
    private(set) var scrubbedTime: Date?
    /// The scrubber bar is open.
    var showTimeBar = false
    /// Your horizon (Settings, Site), shaded and drawn on the map.
    private(set) var horizon: HorizonProfile = Site.home.horizon {
        didSet { if horizon != oldValue { requestDraw() } }
    }
    /// True while the map time is now (not scrubbed, and astronomical darkness has started).
    private(set) var timeIsNow = true
    private(set) var timeZone = TimeZone.current
    private(set) var packStatus: PackStatus = .idle
    private(set) var detail: DetailStatus = .idle
    /// True while order-6 survey tiles fail on the network (the map says detail is unavailable and keeps working).
    private(set) var surveyTrouble = false
    /// True while photo or dust tiles fail on the network.
    private(set) var imageTrouble = false
    private(set) var manifest: PackManifest?
    /// Names of the pack files verified on disk.
    private(set) var verified: Set<String> = []
    /// Files of an earlier release (v1) drawn until the current release's file of the same name has verified
    /// (PackMigration): name → path in the old release's folder.
    private(set) var standIns: [String: URL] = [:]
    /// The last frame, published only while the alignment diagnostic is on.
    var frameInfo = MapFrameInfo()
    /// The target picked on the map (tap, search or Show on map); its card shows while set.
    var selectedID: String? {
        didSet { if selectedID != oldValue { tapMemory = nil } }
    }
    /// Bumped by Show on map: the root view switches to the Map tab.
    private(set) var openMapRequest = 0
    /// Size of the map view in points and device pixels per point, set by the view.
    var viewSize = SIMD2<Double>(1, 1) {
        didSet { if viewSize != oldValue { keepFraming(oldSize: oldValue, oldShare: frameAnchorShare) } }
    }
    /// Frame mode (sky map Phase F): the active rig's frame, or a mosaic, fixed at `frameAnchor` while the sky moves
    /// beneath it; nil when off. Not saved: it ends with the app.
    var framing: MapFraming?
    /// Set by the screen: compact width (outer display, book posture), where the card's sheet covers the lower part.
    var compactLayout = true {
        didSet { if compactLayout != oldValue { keepFraming(oldSize: viewSize, oldShare: share(compact: oldValue)) } }
    }
    @ObservationIgnored var viewScale = 3.0

    /// Set by the screen: a single tap on the map at a point (map view coordinates).
    @ObservationIgnored var tapHandler: ((SIMD2<Double>) -> Void)?
    /// Set by the screen: a long press (frame here).
    @ObservationIgnored var longPressHandler: ((SIMD2<Double>) -> Void)?
    /// Fixed-camera previews (target page, mosaic editor) that draw again when tiles arrive.
    @ObservationIgnored private var previewHooks: [UUID: () -> Void] = [:]
    /// The last tap's candidates, so a second tap in the same place moves to the next one.
    @ObservationIgnored var tapMemory: MapHitTest.Memory?
    /// The catalog laid out for the map, built once per catalog.
    @ObservationIgnored private var targetIndexCache: MapTargetIndex?
    /// Small targets the speck clip leaves alone (built with the target index, from the same catalog).
    @ObservationIgnored private var clipGuard: ClipGuard?
    /// Bundled star names and constellation figures, read on first use.
    @ObservationIgnored private var starNamesCache: [NamedStar]?
    @ObservationIgnored private var constellationCache: [[SkyVector]]?

    var starNames: [NamedStar] {
        if let s = starNamesCache { return s }
        let s = Self.bundled("sky-star-names") { try NamedStar.decode($0) } ?? []
        starNamesCache = s
        return s
    }

    var constellationLines: [[SkyVector]] {
        if let c = constellationCache { return c }
        let c = Self.bundled("sky-constellation-lines") { try ConstellationLines.decode($0) } ?? []
        constellationCache = c
        return c
    }

    /// Set by the map view: draw again (the view is paused and draws on demand).
    @ObservationIgnored var drawHook: (() -> Void)?
    @ObservationIgnored private var saveTask: Task<Void, Never>?
    /// The last site and night the screen passed in, for scrubbing between refreshes.
    @ObservationIgnored private var lastObserver: Observer?
    @ObservationIgnored private var lastNight: NightTimes?
    /// A Phase G screenshot scene waits for the first timeline.
    @ObservationIgnored private var pendingTimeScene: String?
    @ObservationIgnored private var started = false
    @ObservationIgnored private var detailTask: Task<Void, Never>?
    /// Which detail download is the current one. A download that ends after it was replaced or deleted must not
    /// clear the newer one's task.
    @ObservationIgnored private var detailRun = 0
    @ObservationIgnored private var fineCheck: Task<Void, Never>?
    /// Order-5 files asked for by zooming in, fetched ahead of the rest.
    @ObservationIgnored private var fineWanted: [PackManifest.File] = []
    /// Screenshot scenes fetch only the packs of the region under the camera.
    @ObservationIgnored private var sceneDetail = false
    /// The dust layer's whole sky was asked for this session.
    @ObservationIgnored private var dustPrefetched = false
    @ObservationIgnored private let pathMonitor = NWPathMonitor()
    /// Network: any connection, and one that is not cellular or a hotspot.
    @ObservationIgnored private var online = true
    @ObservationIgnored private var unmetered = true

    static let settingsURL = URL.applicationSupportDirectory.appending(path: "Settings/skymap.json")
    static var packDirectory: URL { PackStore.directory(in: .applicationSupportDirectory) }
    static var legacyDirectories: [URL] {
        SkyTileRelease.legacyTags.map { PackStore.directory(in: .applicationSupportDirectory, tag: $0) }
    }

    /// Verified files of earlier releases on disk (a file only gets its final name after its checksum passed).
    private static func legacyFiles() -> [String: URL] {
        var out: [String: URL] = [:]
        for dir in legacyDirectories {
            let names = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
            for n in names where n.hasSuffix(".sqlite") && out[n] == nil { out[n] = dir.appending(path: n) }
        }
        return out
    }

    /// Deletes earlier releases' files once replaced, and their folders once nothing is left to stand in.
    private static func removeLegacy(_ names: Set<String>, from files: [String: URL]) {
        let fm = FileManager.default
        for n in names { if let u = files[n] { try? fm.removeItem(at: u) } }
        for dir in legacyDirectories {
            let left = ((try? fm.contentsOfDirectory(atPath: dir.path)) ?? []).filter { $0.hasSuffix(".sqlite") }
            if left.isEmpty { try? fm.removeItem(at: dir) }
        }
    }

    init() {
        let saved = SkyMapSettings.load(from: Self.settingsURL)
        settings = saved
        camera = saved.camera
        pathMonitor.pathUpdateHandler = { [weak self] path in
            let online = path.status == .satisfied, unmetered = online && !path.isExpensive
            Task { @MainActor in self?.networkChanged(online: online, unmetered: unmetered) }
        }
        pathMonitor.start(queue: DispatchQueue(label: "SkyMap.path"))
    }

    var engine: SkyMapEngine? { SkyMapEngine.shared }

    func requestDraw() {
        drawHook?()
        for hook in previewHooks.values { hook() }
    }

    func addPreviewHook(_ id: UUID, _ hook: @escaping () -> Void) { previewHooks[id] = hook }
    func removePreviewHook(_ id: UUID) { previewHooks[id] = nil }

    // MARK: Framing (Phase F)

    /// Where the framing sits, as a share of the map's height: a third of the way down on compact width, where the
    /// card's sheet covers the lower 40%; the middle otherwise.
    private func share(compact: Bool) -> Double { compact ? 0.3 : 0.5 }
    var frameAnchorShare: Double { share(compact: compactLayout) }

    /// The framing's point in the map view; the centre before the first layout (the layout then moves it).
    var frameAnchor: SIMD2<Double> { laidOut ? anchor(size: viewSize, share: frameAnchorShare) : usableSize / 2 }

    private var laidOut: Bool { viewSize.x > 1 && viewSize.y > 1 }

    private func anchor(size: SIMD2<Double>, share: Double) -> SIMD2<Double> { SIMD2(size.x / 2, size.y * share) }

    /// The view size, or the outer display's before the map has been laid out.
    private var usableSize: SIMD2<Double> { viewSize.x > 1 && viewSize.y > 1 ? viewSize : SIMD2(466, 678) }

    /// The framing centre now: the sky under the anchor (J2000).
    func framingCentre() -> Equatorial {
        let size = usableSize
        return MapFraming.centre(view: camera.clamped(size: size).view(size: size, viewpoint: viewpoint), anchor: frameAnchor)
    }

    /// Puts `position` under the anchor; `fit` also zooms so the grid fills about 60% of the part left in sight.
    func placeFraming(at position: Equatorial, rig: Rig, fit: Bool) {
        let size = usableSize
        var c = camera
        if fit, let f = framing {
            let visible = SIMD2(size.x, size.y * (compactLayout ? 0.6 : 1))
            c.degreesPerPoint = Footprint.fit(f.spec.shot(by: rig), rig: rig, size: visible)
        }
        camera = c.clamped(size: size).placing(position, at: frameAnchor, size: size, viewpoint: viewpoint)
    }

    /// The framed sky stays under the anchor when the view resizes or the layout changes (fold, sheet).
    private func keepFraming(oldSize: SIMD2<Double>, oldShare: Double) {
        guard framing != nil, viewSize.x > 1, viewSize.y > 1 else { return }
        let size = viewSize
        // Before the first layout the camera centre is the framed point (startFraming placed it on a guessed size).
        let old: SkyVector
        if oldSize.x > 1, oldSize.y > 1 {
            old = camera.clamped(size: oldSize).view(size: oldSize, viewpoint: viewpoint).sky(at: anchor(size: oldSize, share: oldShare))
        } else {
            old = camera.centre(viewpoint)
        }
        let p = SkyFrames.equatorial(old)
        let placed = camera.clamped(size: size).placing(p, at: frameAnchor, size: size, viewpoint: viewpoint)
        if placed != camera { camera = placed }
    }

    private func scheduleSave() {
        saveTask?.cancel()
        saveTask = Task {
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled else { return }
            var s = settings
            s.camera = camera
            try? s.save(to: Self.settingsURL)
        }
    }

    /// The map's time (Jake, 2026-12-18): the start of astronomical darkness while it is ahead, otherwise now; a
    /// scrubbed time holds while it lies in tonight's span.
    func refreshViewpoint(observer: Observer, horizon: HorizonProfile, night: NightTimes?, timeZone: TimeZone,
                          now: Date = .now) {
        self.timeZone = timeZone
        lastObserver = observer
        lastNight = night
        applyTime(MapTimeline(now: now, night: night), observer: observer)
        self.horizon = horizon
        if let scene = pendingTimeScene {
            pendingTimeScene = nil
            applyTimeScene(scene)
        }
    }

    /// Scrubber: show the sky at `date` (snapped and kept in tonight's span by the caller), or nil for the default.
    func scrub(to date: Date?) {
        scrubbedTime = date
        guard let observer = lastObserver else { return }
        applyTime(MapTimeline(now: .now, night: lastNight), observer: observer)
    }

    private func applyTime(_ line: MapTimeline, observer: Observer) {
        if let s = scrubbedTime, !line.range.contains(s) { scrubbedTime = nil }
        timeline = line
        let t = line.resolve(scrubbedTime)
        timeIsNow = scrubbedTime == nil && t == line.now
        // Re-use the old viewpoint within a few seconds so a resize does not shift the sky.
        if viewpoint.observer != observer || abs(viewpoint.date.timeIntervalSince(t)) > 5 {
            // In horizon mode the sky turns under a fixed camera as time passes; a framing stays on its sky.
            let kept = framing != nil && camera.mode == .horizon ? framingCentre() : nil
            viewpoint = SkyViewpoint(observer: observer, date: t)
            if let kept {
                let size = usableSize
                camera = camera.clamped(size: size).placing(kept, at: frameAnchor, size: size, viewpoint: viewpoint)
            }
        }
        if moon == nil { moon = MapMoon(viewpoint: viewpoint) }
    }

    /// Phase G scenes: tonight's time when the Moon stands highest, facing it with the scrubber open ("moon"), or
    /// zoomed to its disc ("moon-close").
    private func applyTimeScene(_ scene: String) {
        guard let line = timeline, let observer = lastObserver else { return }
        var best = line.defaultTime, bestAlt = -90.0
        var t = line.range.lowerBound
        while t <= line.range.upperBound {
            let alt = MapMoon(viewpoint: SkyViewpoint(observer: observer, date: t)).horizontal.alt
            if alt > bestAlt { (best, bestAlt) = (t, alt) }
            t = t.addingTimeInterval(600)
        }
        scrub(to: line.time(at: line.fraction(of: best)))
        guard let m = moon else { return }
        if scene == "moon-close" {
            camera = SkyCamera(azimuth: m.horizontal.az, altitude: m.horizontal.alt, degreesPerPoint: 2.0 / 466)
            showTimeBar = false
        } else {
            camera = SkyCamera(azimuth: m.horizontal.az, altitude: max(25, m.horizontal.alt - 10), degreesPerPoint: 0.15)
            showTimeBar = true
        }
    }

    private static func bundled<T>(_ name: String, _ decode: (Data) throws -> T) -> T? {
        guard let url = Bundle.main.url(forResource: name, withExtension: "json"),
              let data = try? Data(contentsOf: url) else { return nil }
        return try? decode(data)
    }

    func targetIndex(for catalog: Catalog) -> MapTargetIndex {
        if let c = targetIndexCache, c.sourceCount == catalog.targets.count { return c }
        let index = MapTargetIndex(catalog.targets)
        targetIndexCache = index
        clipGuard = ClipGuard(targets: catalog.targets)
        engine?.clipGuard = clipGuard
        return index
    }

    /// Switches to the Map tab (the root view watches this).
    func requestOpenMap() { openMapRequest += 1 }

    /// Show on map: centre the target (a third of the narrow side), select it and open the Map tab.
    func show(_ target: Target) {
        let size = viewSize.x > 1 ? viewSize : SIMD2(466, 678)
        camera = camera.showing(target, size: size, viewpoint: viewpoint)
        selectedID = target.id
        openMapRequest += 1
    }

    /// Re-centres on a target (keeping the zoom) when it falls outside the part of a `size` map left in sight: the
    /// top `visibleHeight` share of it (the card's sheet covers the rest on the outer display).
    func keepVisible(_ target: Target, size: SIMD2<Double>, visibleHeight: Double = 1) {
        guard size.x > 1, size.y > 1 else { return }
        let view = camera.clamped(size: size).view(size: size, viewpoint: viewpoint)
        let v = SkyFrames.vector(ra: target.raDeg, dec: target.decDeg)
        if view.matrix.r2.dot(v) > 0, let p = view.screen(of: v),
           p.x > 20, p.y > 20, p.x < size.x - 20, p.y < size.y * visibleHeight - 20 { return }
        var c = camera.showing(target, size: size, viewpoint: viewpoint)
        c.degreesPerPoint = camera.degreesPerPoint
        camera = c.clamped(size: size)
    }

    /// Switches between horizon (zenith up) and equatorial (north up), keeping the centre.
    func setMode(_ mode: SkyMapMode) {
        camera = camera.converted(to: mode, viewpoint: viewpoint)
    }

    /// Applies a screenshot scene from the `-skymapScene` launch argument (CI and the alignment check).
    func apply(scene: String) {
        switch scene {
        case "whole":
            camera = SkyCamera(ra: 300, dec: 35, degreesPerPoint: 0.19)
            settings.alignmentDiagnostics = false
        case "south", "south-grids":
            // Horizon mode facing south, the whole outer display; grids on for the second shot.
            camera = SkyCamera(azimuth: 180, altitude: 30, degreesPerPoint: 0.2)
            settings.alignmentDiagnostics = false
            settings.showAltAzGrid = scene == "south-grids"
            settings.showEquatorialGrid = scene == "south-grids"
        case "east":
            camera = SkyCamera(azimuth: 90, altitude: 20, degreesPerPoint: 0.12)
            settings.alignmentDiagnostics = false
        case "veil", "veil-oxygen", "veil-diag":
            // Eastern Veil at about 2° across: order 6 from the survey over the region's packs.
            camera = SkyCamera(ra: 313.9, dec: 31.4, degreesPerPoint: 2.0 / 466)
            settings.alignmentDiagnostics = scene == "veil-diag"
            settings.lines = scene == "veil-oxygen" ? [.oxygen] : [.hydrogen, .oxygen]
        case "nan-sho":
            // North America Nebula from the region packs (order 5), all three lines.
            camera = SkyCamera(ra: 314.75, dec: 44.3, degreesPerPoint: 6.0 / 466)
            settings.alignmentDiagnostics = false
            settings.lines = Set(EmissionLine.allCases)
        case "nan", "nan-diag":
            // North America Nebula, about 10° across the narrow side.
            camera = SkyCamera(ra: 314.75, dec: 44.3, degreesPerPoint: 10.0 / 466)
            settings.alignmentDiagnostics = scene == "nan-diag"
        case "nan-targets", "orion-targets", "veil-select", "nan-select":
            // Phase D: every target big enough to show, ground off so the time of the CI run does not hide them.
            switch scene {
            case "nan-targets": camera = SkyCamera(ra: 313.5, dec: 43.5, degreesPerPoint: 12.0 / 466)
            case "orion-targets": camera = SkyCamera(ra: 84.5, dec: -3, degreesPerPoint: 14.0 / 466)
            case "nan-select": camera = SkyCamera(ra: 313.8, dec: 44.4, degreesPerPoint: 6.0 / 466)
            default: camera = SkyCamera(ra: 312.8, dec: 31.0, degreesPerPoint: 5.0 / 466)
            }
            settings.alignmentDiagnostics = false
            settings.showGround = false
            // nan-select draws the selection alone, to check that its outline sits on the nebula.
            settings.targetSet = scene == "nan-select" ? .off : .all
            selectedID = scene == "veil-select" ? "NGC6992" : scene == "nan-select" ? "NGC7000" : nil
        case "frame-nan", "frame-nan-horizon", "mosaic-ngc7822":
            // Phase F: the FRA400 frame on the North America Nebula (compare with the ASIAIR at the same centre), north
            // up and then as seen from the site; three frames east to west at NGC 7822 (+67°), which fan.
            let nan = scene != "mosaic-ngc7822"
            let p = nan ? Equatorial(ra: 314.821417, dec: 44.528778) : Equatorial(ra: 0.897292, dec: 67.161639)
            camera = SkyCamera(ra: p.ra, dec: p.dec, degreesPerPoint: (nan ? 9.0 : 18.0) / 466)
            if scene == "frame-nan-horizon" { camera = camera.converted(to: .horizon, viewpoint: viewpoint) }
            settings.alignmentDiagnostics = false
            settings.showGround = false
            settings.targetSet = .off
            selectedID = nan ? "NGC7000" : "NGC7822"
            let angle = Rig.fra400.cameraAngle
            framing = MapFraming(targetID: selectedID, targetPosition: p,
                                 spec: nan ? MosaicSpec(rows: 1, columns: 1, angle: angle) : MosaicSpec(rows: 3, columns: 1, angle: angle),
                                 selectedPanel: nan ? nil : 0)
        case "frame-m81":
            // Audit package 9: the FRA400 frame on M81 with every target drawn, so the neighbours "Also in this field"
            // lists (M82, NGC 3077, NGC 2976 in the frame; NGC 2985 and NGC 3027 to the north) can be checked.
            let p = Equatorial(ra: 148.888, dec: 69.065)
            camera = SkyCamera(ra: p.ra, dec: p.dec + 0.8, degreesPerPoint: 9.0 / 466)
            settings.alignmentDiagnostics = false
            settings.showGround = false
            settings.targetSet = .all
            selectedID = "M81"
            framing = MapFraming(targetID: "M81", targetPosition: p, spec: MosaicSpec(rows: 1, columns: 1, angle: Rig.fra400.cameraAngle))
        case "dotclip-veil", "dotclip-veil-off", "dotclip-sh2-240", "dotclip-blank", "dotclip-corner":
            // Star specks removed from the zoomed-in survey tiles (on, or off where the name says): the eastern Veil
            // at 1°, Sh2-240 in hydrogen-alpha and sulfur, a blank high-latitude field (should stay black at the
            // default Brightness) and the corner where four order-6 tiles meet in the Veil cell, at full zoom, to
            // show the clip leaves no seam at tile edges.
            switch scene {
            case "dotclip-veil", "dotclip-veil-off":
                camera = SkyCamera(ra: 313.9, dec: 31.4, degreesPerPoint: 1.0 / 466)
                settings.lines = [.hydrogen, .oxygen]
            case "dotclip-sh2-240":
                camera = SkyCamera(ra: 84.75, dec: 27.9, degreesPerPoint: 1.0 / 466)
                settings.lines = [.hydrogen, .sulfur]
            case "dotclip-blank":
                camera = SkyCamera(ra: 181.67, dec: 49.70, degreesPerPoint: 1.0 / 466)
                settings.lines = [.hydrogen, .sulfur]
            default:
                camera = SkyCamera(ra: 313.59375, dec: 32.79717, degreesPerPoint: SkyCamera.minimumField / 466)
                settings.lines = Set(EmissionLine.allCases)
            }
            settings.surveyDetail = true
            settings.removeStarSpecks = scene != "dotclip-veil-off"
            settings.toneDownSpecks = true
            settings.alignmentDiagnostics = false
            settings.showGround = false
            settings.targetSet = .off
            settings.brightness = EmissionDisplay.defaultBrightness
        case "tone-sh2-124", "tone-sh2-124-off":
            // Faint sulfur and oxygen toned down (on, or off where the name says): Jake's view of Sh2-124 and
            // LBN 426 on build 211.1, all three lines (SHO), no photo, so only the emission shows.
            camera = SkyCamera(ra: 324.84, dec: 50.35, degreesPerPoint: 2.8 / 466)
            settings.lines = Set(EmissionLine.allCases)
            settings.surveyDetail = true
            settings.removeStarSpecks = true
            settings.toneDownSpecks = scene == "tone-sh2-124"
            settings.alignmentDiagnostics = false
            settings.showGround = false
            settings.targetSet = .off
            settings.brightness = EmissionDisplay.defaultBrightness
        case "palette-veil-hoo", "palette-veil-sho", "palette-veil-foraxx", "palette-veil-rty", "palette-veil-foraxx-fine",
             "levels-nan-sho", "layers-emission":
            // Palettes and line sliders (2026-12-20 framework): the Veil at 4° in each palette with every slider at the
            // middle (compare with the framework's palette sheet), Foraxx at 1° on the survey's own order-6 tiles,
            // North America in SHO with hydrogen-alpha at ×0.5 (gold and blue, not green), and the Layers panel open
            // in "Red, teal, yellow" with sulfur at ×0.5 (grid, rows, captions and Reset brightness).
            settings.resetLevels()
            switch scene {
            case "palette-veil-foraxx-fine":
                camera = SkyCamera(ra: 313.9, dec: 31.4, degreesPerPoint: 1.0 / 466)
                settings.pick(.foraxx)
            case "levels-nan-sho":
                camera = SkyCamera(ra: 314.6, dec: 44.3, degreesPerPoint: 5.0 / 466)
                settings.pick(.sho)
                settings.setLevel(.hydrogen, 0.25)
            case "layers-emission":
                camera = SkyCamera(ra: 314.6, dec: 44.3, degreesPerPoint: 5.0 / 466)
                settings.pick(.redTealYellow)
                settings.setLevel(.sulfur, 0.25)
            default:
                camera = SkyCamera(ra: 312.75, dec: 31.0, degreesPerPoint: 4.0 / 466)
                let name = scene.replacingOccurrences(of: "palette-veil-", with: "")
                settings.pick(name == "rty" ? .redTealYellow : EmissionPalette(rawValue: name) ?? .hoo)
            }
            settings.surveyDetail = true
            settings.alignmentDiagnostics = false
            settings.showGround = false
            settings.targetSet = .off
        case "orion":
            camera = SkyCamera(ra: 83.8, dec: 0, degreesPerPoint: 40.0 / 466)
            settings.alignmentDiagnostics = false
        case "moon", "moon-close":
            // Phase G: placed once tonight's span is known (refreshViewpoint).
            pendingTimeScene = scene
            settings.alignmentDiagnostics = false
            settings.showMoon = true
            settings.showGround = true
        case "nsns-colour":
            // NSNS true colour over Cygnus (North America and Pelican, gamma Cygni), emission off.
            camera = SkyCamera(ra: 309, dec: 42, degreesPerPoint: 14.0 / 466)
            settings.alignmentDiagnostics = false
            settings.photo = .nsnsColour
            settings.photoOpacity = 1
            settings.showDust = false
            settings.showGround = false
            settings.targetSet = .off
        case "m31-dss", "m31-panstarrs":
            // Phase E: M31 at about the RC6 field (1.4° × 1.0°) in each photo, emission off, stars on the photo.
            camera = SkyCamera(ra: 10.68, dec: 41.27, degreesPerPoint: 2.2 / 466)
            settings.alignmentDiagnostics = false
            settings.photo = scene == "m31-dss" ? .dss2 : .panSTARRS
            settings.photoOpacity = 1
            settings.showDust = false
            settings.showGround = false
            settings.targetSet = .off
        case "cas-dust", "cas-akari", "polaris-narrow", "taurus-akari", "elnath-akari", "elnath-akari-4":
            // Dust detail (Jake on build 160.1): Cassiopeia at 13° as he saw it, in Planck at order 3 and in AKARI;
            // the pole at 2.3° in Planck; Taurus at 6° in AKARI. Elnath in AKARI (Jake, 2026-12-21: dark bands, now
            // filled from Planck): his 13° view, and 4° across the widest strips.
            switch scene {
            case "cas-dust", "cas-akari": camera = SkyCamera(ra: 14.4, dec: 60.9, degreesPerPoint: 13.0 / 466)
            case "polaris-narrow": camera = SkyCamera(ra: 50, dec: 88.9, degreesPerPoint: 2.3 / 466)
            case "elnath-akari": camera = SkyCamera(ra: 81.66, dec: 26.07, degreesPerPoint: 13.0 / 466)
            case "elnath-akari-4": camera = SkyCamera(ra: 81.0, dec: 29.7, degreesPerPoint: 4.0 / 466)
            default: camera = SkyCamera(ra: 66, dec: 26.5, degreesPerPoint: 6.0 / 466)
            }
            settings.alignmentDiagnostics = false
            settings.showGround = false
            settings.targetSet = .off
            settings.photo = .none
            settings.showDust = true
            settings.dustSurvey = ["cas-akari", "taurus-akari", "elnath-akari", "elnath-akari-4"].contains(scene) ? .akari : .planck
            settings.dustOpacity = ImageDisplay.defaultDustOpacity
            settings.darkNebulaOutlines = false
        case "polaris-dust", "taurus-photo", "taurus-dust", "orion-photo":
            // Dust alone around the pole (the Polaris Flare); Taurus in DSS2 with Lynds outlines, then with dust over
            // it; Orion in DSS2 under HOO emission (the nebulae should sit on each other).
            switch scene {
            case "polaris-dust": camera = SkyCamera(ra: 30, dec: 84, degreesPerPoint: 36.0 / 466)
            case "taurus-photo", "taurus-dust": camera = SkyCamera(ra: 66, dec: 26, degreesPerPoint: 20.0 / 466)
            default: camera = SkyCamera(ra: 84.5, dec: -3, degreesPerPoint: 14.0 / 466)
            }
            settings.alignmentDiagnostics = false
            settings.showGround = false
            settings.targetSet = .off
            settings.photo = scene == "polaris-dust" ? .none : .dss2
            settings.photoOpacity = ImageDisplay.defaultPhotoOpacity
            settings.showDust = scene == "polaris-dust" || scene == "taurus-dust"
            settings.dustSurvey = .planck
            settings.darkNebulaOutlines = true
        default:
            break
        }
        let clipScenes: Set = ["dotclip-veil", "dotclip-veil-off", "dotclip-sh2-240", "dotclip-blank", "dotclip-corner",
                               "tone-sh2-124", "tone-sh2-124-off"]
        let paletteScenes: Set = ["palette-veil-hoo", "palette-veil-sho", "palette-veil-foraxx", "palette-veil-rty",
                                  "palette-veil-foraxx-fine", "levels-nan-sho", "layers-emission"]
        let detailScenes = Set(["veil", "veil-oxygen", "veil-diag", "nan-sho", "nan-diag"]).union(clipScenes).union(paletteScenes)
        if !["veil", "veil-oxygen", "veil-diag", "nan-sho"].contains(scene), !clipScenes.contains(scene),
           !paletteScenes.contains(scene) {
            settings.lines = [.hydrogen, .oxygen]
        }
        // Scenes from before palettes keep the look their switches gave (sulfur on: SHO), sliders at the middle.
        if !paletteScenes.contains(scene) {
            settings.palette = EmissionPalette.derived(sulfurOn: settings.showSulfur)
            settings.resetLevels()
        }
        // Photo scenes show the photo alone; the others never carry a photo or dust over from a saved map.
        let photoScenes: Set = ["m31-dss", "m31-panstarrs", "polaris-dust", "taurus-photo", "taurus-dust", "orion-photo",
                                "cas-dust", "cas-akari", "polaris-narrow", "taurus-akari", "nsns-colour", "elnath-akari",
                                "elnath-akari-4"]
        if photoScenes.contains(scene), scene != "orion-photo" { settings.lines = [] }
        if !photoScenes.contains(scene) {
            settings.photo = .none
            settings.showDust = false
        }
        // These scenes fetch the packs of the region under the camera (not the whole detail download).
        sceneDetail = detailScenes.contains(scene)
    }

    // MARK: Tile packs

    /// First open of the Map tab: the manifest and the base pack (orders 0–2, about 7 MB) without asking, then the
    /// detail download if it was accepted (it resumes after a force-quit).
    func start() async {
        guard !started else { return }
        started = true
        guard let engine else {
            packStatus = .unavailable("This device has no Metal support.")
            return
        }
        engine.onTileArrived = { [weak self] in self?.requestDraw() }
        engine.onSurveyTrouble = { [weak self] trouble in
            if self?.surveyTrouble != trouble { self?.surveyTrouble = trouble }
        }
        engine.onImageTrouble = { [weak self] trouble in
            if self?.imageTrouble != trouble { self?.imageTrouble = trouble }
        }
        if settings.showDust, settings.dustSurvey == .planck { prefetchDust() }
        applyToEngine()
        Task.detached(priority: .utility) { [cap = Int64(settings.cacheCapMB) << 20] in SurveyTileFetcher.trim(cap: cap) }
        await loadPacks(engine)
    }

    /// Dust comes whole on first use (about 240 small tiles, into the on-demand cache).
    private func prefetchDust() {
        guard !dustPrefetched, started, let engine else { return }
        dustPrefetched = true
        engine.prefetchDust()
    }

    func retry() async {
        guard let engine else { return }
        await loadPacks(engine)
    }

    private func applyToEngine() {
        guard let engine else { return }
        engine.surveyEnabled = settings.surveyDetail
        engine.clipSpecks = settings.removeStarSpecks
        engine.toneSpecks = settings.toneDownSpecks
        if engine.clipGuard == nil, let clipGuard { engine.clipGuard = clipGuard }
        engine.cacheCap = Int64(settings.cacheCapMB) << 20
    }

    private func loadPacks(_ engine: SkyMapEngine) async {
        let dir = Self.packDirectory
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            var root = dir.deletingLastPathComponent()
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try? root.setResourceValues(values)

            let m = try await ManifestLoader.load(into: dir)
            manifest = m
            engine.orientation = m.orientation
            engine.curve = m.curve
            guard let base = m.baseFile else { throw PackError.missing("base pack") }
            if PackStore.state(of: base, in: dir) != .verified, Self.legacyFiles()[base.name] != nil {
                // An update from v1: the old base pack draws while the new one comes in behind it.
                await openVerified()
                packStatus = .ready
                startDetail()
                requestDraw()
                do {
                    try await PackStore.install(base, from: SkyTileRelease.url(base.name, tag: m.tag), into: dir,
                                                transport: URLSessionPackTransport())
                    await openVerified()
                } catch {
                    // The old base keeps drawing; the next launch tries again.
                }
                requestDraw()
                return
            }
            if PackStore.state(of: base, in: dir) != .verified {
                packStatus = .downloading(done: 0, total: base.bytes)
                let total = base.bytes
                try await PackStore.install(base, from: SkyTileRelease.url(base.name, tag: m.tag), into: dir,
                                            transport: URLSessionPackTransport()) { [weak self] done in
                    Task { @MainActor in self?.packStatus = .downloading(done: min(done, total), total: total) }
                }
            }
            await openVerified()
            packStatus = .ready
            startDetail()
        } catch {
            packStatus = .failed(error.localizedDescription)
        }
        requestDraw()
    }

    /// Opens every verified pack file, plus earlier releases' files standing in for ones not yet replaced, and
    /// tells the engine what they cover. Replaced old files are deleted after their readers close.
    private func openVerified() async {
        guard let m = manifest, let engine else { return }
        let dir = Self.packDirectory
        verified = Set(m.files.filter { PackStore.state(of: $0, in: dir) == .verified }.map(\.name))
        let legacy = Self.legacyFiles()
        let stand = PackMigration.standIns(m, verified: verified, legacy: Set(legacy.keys))
        standIns = legacy.filter { stand.contains($0.key) }
        let refs = m.files.compactMap { f -> PackRef? in
            let region = f.regionOrder1Pixel.map(Int64.init)
            if verified.contains(f.name) { return PackRef(url: dir.appending(path: f.name), region: region) }
            if let old = standIns[f.name] { return PackRef(url: old, region: region) }
            return nil
        }
        await engine.setPacks(refs, coverage: PackCoverage(manifest: m, verified: verified.union(stand)))
        let gone = PackMigration.toDelete(m, verified: verified, legacy: Set(legacy.keys))
        if !gone.isEmpty { Self.removeLegacy(gone, from: legacy) }
    }

    // MARK: Detail download

    /// Files to fetch now: order-5 files you zoomed into first, then the accepted detail (nearest first).
    private func detailQueue() -> [PackManifest.File] {
        guard let m = manifest else { return [] }
        let centre = camera.centre(viewpoint)
        var files: [PackManifest.File]
        if sceneDetail {
            let r = DetailPlan.region(of: centre)
            files = DetailPlan.files(m, region: r, fine: false) + DetailPlan.files(m, region: r, fine: true)
        } else if settings.detailDownload.downloads {
            // After an update, the files that were on the phone come back first (their old copies draw meanwhile).
            let replace = PackMigration.replacements(m, standIns: Set(standIns.keys)).filter { $0.regionOrder1Pixel != nil }
            files = fineWanted + replace + DetailPlan.queue(m, verified: verified, near: centre,
                                                            fine: settings.detailDownload == .everything)
        } else {
            files = []
        }
        var seen = Set<String>()
        return files.filter { !verified.contains($0.name) && seen.insert($0.name).inserted }
    }

    /// Starts (or restarts) the detail download when there is something to fetch and a connection allowed for it.
    func startDetail() {
        guard packStatus == .ready, detailTask == nil, manifest != nil else { return }
        let queue = detailQueue()
        guard !queue.isEmpty else {
            if case .downloading = detail { detail = .idle }
            return
        }
        guard online, unmetered || settings.cellularPacks || sceneDetail else {
            detail = .waitingForWiFi
            return
        }
        detailRun += 1
        let run = detailRun
        detailTask = Task { [weak self] in
            await self?.runDetail()
            guard let self, self.detailRun == run else { return }
            self.detailTask = nil
        }
    }

    /// The app came back to the front: a download that stopped while it was away starts again (part files resume).
    func appBecameActive() {
        switch detail {
        case .failed, .waitingForWiFi: startDetail()
        default: break
        }
    }

    private func runDetail() async {
        guard let m = manifest else { return }
        let dir = Self.packDirectory
        let transport = URLSessionPackTransport(allowsCellular: settings.cellularPacks || sceneDetail)
        var queue = detailQueue()
        var count = queue.count
        var finished = 0
        var doneBytes: Int64 = 0
        var total = DetailPlan.bytes(queue)
        /// Failures in a row; a file that arrives starts the count again.
        var failures = 0
        detail = .downloading(DetailProgress(file: 1, files: count, done: 0, total: total))
        while !queue.isEmpty, !Task.isCancelled {
            let file = queue.removeFirst()
            let base = doneBytes
            let (index, files, sum) = (finished + 1, count, total)
            do {
                try await PackStore.install(file, from: SkyTileRelease.url(file.name, tag: m.tag), into: dir,
                                            transport: transport) { [weak self] n in
                    Task { @MainActor in
                        guard let self, case .downloading = self.detail else { return }
                        self.detail = .downloading(DetailProgress(file: index, files: files, done: base + n, total: sum))
                    }
                }
            } catch {
                if Task.isCancelled { break }
                guard online, unmetered || settings.cellularPacks || sceneDetail else {
                    detail = .waitingForWiFi
                    return
                }
                failures += 1
                guard !DetailRetry.isFinal(error), let wait = DetailRetry.delay(afterFailures: failures) else {
                    detail = .failed(error.localizedDescription)
                    return
                }
                // Try the same file again after a growing wait; its part file resumes where it stopped.
                detail = .retrying
                try? await Task.sleep(for: .seconds(wait))
                if Task.isCancelled { break }
                queue.insert(file, at: 0)
                detail = .downloading(DetailProgress(file: index, files: files, done: base, total: sum))
                continue
            }
            // Deleted or replaced while the file was being checked: leave it closed for the delete to remove.
            if Task.isCancelled { break }
            failures = 0
            finished += 1
            doneBytes += file.bytes
            fineWanted.removeAll { $0.name == file.name }
            await openVerified()
            // Files asked for by zooming in while this ran join at the front.
            let fresh = detailQueue().filter { f in !queue.contains { $0.name == f.name } && f.name != file.name }
            if !fresh.isEmpty {
                queue = fresh + queue
                count += fresh.count
                total += DetailPlan.bytes(fresh)
            }
            detail = .downloading(DetailProgress(file: min(finished + 1, count), files: count, done: doneBytes, total: total))
        }
        if !Task.isCancelled { detail = .idle }
    }

    private func networkChanged(online: Bool, unmetered: Bool) {
        self.online = online
        self.unmetered = unmetered
        switch detail {
        case .waitingForWiFi, .failed: startDetail()
        default: break
        }
    }

    /// After the camera settles: when the view draws at order 5 or deeper, fetch that region's order-5 pack.
    private func scheduleFineCheck() {
        fineCheck?.cancel()
        fineCheck = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(800))
            guard !Task.isCancelled, let self else { return }
            self.checkFine()
        }
    }

    private func checkFine() {
        guard settings.detailDownload.downloads, let m = manifest, viewSize.x > 1 else { return }
        let state = camera.view(size: viewSize, viewpoint: viewpoint)
        let order = TileSelector.order(for: state, devicePixelsPerPoint: viewScale, maxOrder: m.deepestOrder)
        let wanted = DetailPlan.fineQueue(m, verified: verified, view: state, order: order)
            .filter { f in !fineWanted.contains { $0.name == f.name } }
        guard !wanted.isEmpty else { return }
        fineWanted = wanted + fineWanted
        startDetail()
    }

    // MARK: Storage

    /// Bytes of tile packs on disk (the current release's, and earlier files still standing in).
    var packBytesOnDisk: Int64 {
        guard let m = manifest else { return 0 }
        let old = standIns.values.reduce(Int64(0)) {
            $0 + (((try? FileManager.default.attributesOfItem(atPath: $1.path))?[.size] as? Int64) ?? 0)
        }
        return m.files.filter { verified.contains($0.name) }.reduce(0) { $0 + $1.bytes } + old
    }

    /// Detail (orders 3–4) and finest (order 5) region files: on the phone, in all, and their bytes.
    func regionCounts(fine: Bool) -> (have: Int, all: Int, bytes: Int64, allBytes: Int64) {
        guard let m = manifest else { return (0, 0, 0, 0) }
        let files = fine ? DetailPlan.fineFiles(m) : DetailPlan.detailFiles(m)
        let have = files.filter { verified.contains($0.name) }
        return (have.count, files.count, DetailPlan.bytes(have), DetailPlan.bytes(files))
    }

    /// Deletes every region pack (and any part file); the whole-sky base pack stays. Stops the download first.
    func deleteDetail() async {
        let running = detailTask
        running?.cancel()
        detailTask = nil
        detailRun += 1
        fineWanted = []
        settings.detailDownload = .declined
        detail = .idle
        // Let the stopped download finish winding down first, so a file it was checking cannot reappear after
        // the files are removed below.
        await running?.value
        guard let m = manifest else { return }
        let dir = Self.packDirectory
        let regionFiles = m.files.filter { $0.regionOrder1Pixel != nil }
        // Close the readers before the files go (earlier releases' region files go too).
        verified.subtract(regionFiles.map(\.name))
        let oldRegions = Set(regionFiles.map(\.name)).intersection(standIns.keys)
        let oldFiles = standIns
        standIns = standIns.filter { !oldRegions.contains($0.key) }
        let refs = m.files.compactMap { f -> PackRef? in
            let region = f.regionOrder1Pixel.map(Int64.init)
            if verified.contains(f.name) { return PackRef(url: dir.appending(path: f.name), region: region) }
            return standIns[f.name].map { PackRef(url: $0, region: region) }
        }
        await engine?.setPacks(refs, coverage: PackCoverage(manifest: m, verified: verified.union(standIns.keys)))
        for f in regionFiles {
            try? FileManager.default.removeItem(at: dir.appending(path: f.name))
            try? FileManager.default.removeItem(at: PackStore.partURL(f, in: dir))
        }
        Self.removeLegacy(oldRegions, from: oldFiles)
        requestDraw()
    }

    func clearSurveyCache() {
        SurveyTileFetcher.clear()
    }
}
