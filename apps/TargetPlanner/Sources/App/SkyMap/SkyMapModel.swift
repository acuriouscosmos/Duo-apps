import Foundation
import Observation
import PlannerCore
import UIKit

/// The map's state, owned by AppModel so it outlives any view: camera, layer switches, tile pack status and the
/// last frame's diagnostics. Saved to Application Support/skymap.json (not PlannerSettings: a pan must not re-rank).
@MainActor @Observable
final class SkyMapModel {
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
            requestDraw()
        }
    }
    var camera: SkyCamera {
        didSet {
            guard camera != oldValue else { return }
            scheduleSave()
            requestDraw()
        }
    }
    /// Site and map time for the horizon mode, the ground and the meridian (refreshed by the screen every minute).
    private(set) var viewpoint = SkyViewpoint(observer: Site.home.observer, date: .now) {
        didSet { if viewpoint != oldValue { requestDraw() } }
    }
    /// Your horizon (Settings, Site), shaded and drawn on the map.
    private(set) var horizon: HorizonProfile = Site.home.horizon {
        didSet { if horizon != oldValue { requestDraw() } }
    }
    /// True while the map time is now; false when it is the middle of tonight's dark window (daytime).
    private(set) var timeIsNow = true
    private(set) var timeZone = TimeZone.current
    private(set) var packStatus: PackStatus = .idle
    private(set) var manifest: PackManifest?
    /// The last frame, published only while the alignment diagnostic is on.
    var frameInfo = MapFrameInfo()
    /// Size of the map view in points, set by the view.
    var viewSize = SIMD2<Double>(1, 1)

    /// Set by the map view: draw again (the view is paused and draws on demand).
    @ObservationIgnored var drawHook: (() -> Void)?
    @ObservationIgnored private var saveTask: Task<Void, Never>?
    @ObservationIgnored private var started = false

    static let settingsURL = URL.applicationSupportDirectory.appending(path: "Settings/skymap.json")
    static var packDirectory: URL { PackStore.directory(in: .applicationSupportDirectory) }

    init() {
        let saved = SkyMapSettings.load(from: Self.settingsURL)
        settings = saved
        camera = saved.camera
    }

    var engine: SkyMapEngine? { SkyMapEngine.shared }

    func requestDraw() { drawHook?() }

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

    /// The framework's map time (now at night, otherwise the middle of tonight's dark window) for the site.
    func refreshViewpoint(observer: Observer, horizon: HorizonProfile, night: NightTimes?, timeZone: TimeZone,
                          now: Date = .now) {
        self.timeZone = timeZone
        let t = SkyViewpoint.mapTime(now: now, night: night)
        timeIsNow = t == now
        // Re-use the old viewpoint within a few seconds so a resize does not shift the sky.
        if viewpoint.observer != observer || abs(viewpoint.date.timeIntervalSince(t)) > 5 {
            viewpoint = SkyViewpoint(observer: observer, date: t)
        }
        self.horizon = horizon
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
        case "nan", "nan-diag":
            // North America Nebula, about 10° across the narrow side.
            camera = SkyCamera(ra: 314.75, dec: 44.3, degreesPerPoint: 10.0 / 466)
            settings.alignmentDiagnostics = scene == "nan-diag"
        case "orion":
            camera = SkyCamera(ra: 83.8, dec: 0, degreesPerPoint: 40.0 / 466)
            settings.alignmentDiagnostics = false
        default:
            break
        }
    }

    // MARK: Tile packs

    /// First open of the Map tab: the manifest and the base pack (orders 0–2, about 7 MB) without asking.
    func start() async {
        guard !started else { return }
        started = true
        guard let engine else {
            packStatus = .unavailable("This device has no Metal support.")
            return
        }
        engine.onTileArrived = { [weak self] in self?.requestDraw() }
        await loadPacks(engine)
    }

    func retry() async {
        guard let engine else { return }
        await loadPacks(engine)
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
            if PackStore.state(of: base, in: dir) != .verified {
                packStatus = .downloading(done: 0, total: base.bytes)
                let total = base.bytes
                try await PackStore.install(base, from: SkyTileRelease.url(base.name, tag: m.tag), into: dir,
                                            transport: URLSessionPackTransport()) { [weak self] done in
                    Task { @MainActor in self?.packStatus = .downloading(done: min(done, total), total: total) }
                }
            }
            // Every verified pack opens (region packs arrive in Phase C).
            let verified = m.files.filter { PackStore.state(of: $0, in: dir) == .verified }
                .map { dir.appending(path: $0.name) }
            await engine.openPacks(verified)
            packStatus = .ready
        } catch {
            packStatus = .failed(error.localizedDescription)
        }
        requestDraw()
    }

    /// Bytes of tile packs on disk.
    var packBytesOnDisk: Int64 {
        guard let m = manifest else { return 0 }
        return m.files.filter { PackStore.state(of: $0, in: Self.packDirectory) == .verified }.reduce(0) { $0 + $1.bytes }
    }
}
