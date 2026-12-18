import Foundation

/// The map's saved state (Application Support/skymap.json): last camera and switches. Kept out of
/// PlannerSettings so a pan never re-ranks the target list (settings changes re-score). Every field is optional
/// on read, so older and newer files load.
public struct SkyMapSettings: Sendable, Equatable, Codable {
    public var camera: SkyCamera = .start
    public var showStars = true
    public var showEmission = true
    /// Ground below the horizon, the horizon line, your horizon profile and the cardinal points.
    public var showGround = true
    public var showMeridian = true
    public var showAltAzGrid = false
    public var showEquatorialGrid = true
    /// Bumped when the defaults change in a way that should reach a saved map once (2: facing north with the
    /// equatorial grid, Jake 2026-12-18).
    public var version = SkyMapSettings.currentVersion
    public static let currentVersion = 2
    /// Settings, Diagnostics, Map alignment: tile borders and numbers, frame time, tile counts.
    public var alignmentDiagnostics = false

    public init() {}

    enum CodingKeys: String, CodingKey { case camera, showStars, showEmission, showGround, showMeridian, showAltAzGrid, showEquatorialGrid,
                                     alignmentDiagnostics, version }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = SkyMapSettings()
        camera = (try? c.decodeIfPresent(SkyCamera.self, forKey: .camera)) ?? d.camera
        showStars = (try? c.decodeIfPresent(Bool.self, forKey: .showStars)) ?? d.showStars
        showEmission = (try? c.decodeIfPresent(Bool.self, forKey: .showEmission)) ?? d.showEmission
        showGround = (try? c.decodeIfPresent(Bool.self, forKey: .showGround)) ?? d.showGround
        showMeridian = (try? c.decodeIfPresent(Bool.self, forKey: .showMeridian)) ?? d.showMeridian
        showAltAzGrid = (try? c.decodeIfPresent(Bool.self, forKey: .showAltAzGrid)) ?? d.showAltAzGrid
        showEquatorialGrid = (try? c.decodeIfPresent(Bool.self, forKey: .showEquatorialGrid)) ?? d.showEquatorialGrid
        alignmentDiagnostics = (try? c.decodeIfPresent(Bool.self, forKey: .alignmentDiagnostics))
            ?? d.alignmentDiagnostics
        // An older file gets the new opening view and grid once; its other switches stay.
        if ((try? c.decodeIfPresent(Int.self, forKey: .version)) ?? 1) < Self.currentVersion {
            camera = d.camera
            showEquatorialGrid = d.showEquatorialGrid
        }
        version = Self.currentVersion
        // A camera saved with a bad value, or from before the horizon mode (no mode), falls back to the start view.
        if !camera.longitude.isFinite || !camera.latitude.isFinite || !(camera.degreesPerPoint > 0) { camera = d.camera }
    }

    public static func load(from url: URL) -> SkyMapSettings {
        guard let data = try? Data(contentsOf: url),
              let s = try? JSONDecoder().decode(SkyMapSettings.self, from: data) else { return SkyMapSettings() }
        return s
    }

    public func save(to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        try e.encode(self).write(to: url, options: .atomic)
    }
}
