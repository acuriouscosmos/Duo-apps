import Foundation

/// The map's saved state (Application Support/skymap.json): last camera and switches. Kept out of
/// PlannerSettings so a pan never re-ranks the target list (settings changes re-score). Every field is optional
/// on read, so older and newer files load.
public struct SkyMapSettings: Sendable, Equatable, Codable {
    public var camera: SkyCamera = .start
    public var showStars = true
    public var showEmission = true
    /// Settings, Diagnostics, Map alignment: tile borders and numbers, frame time, tile counts.
    public var alignmentDiagnostics = false

    public init() {}

    enum CodingKeys: String, CodingKey { case camera, showStars, showEmission, alignmentDiagnostics }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = SkyMapSettings()
        camera = (try? c.decodeIfPresent(SkyCamera.self, forKey: .camera)) ?? d.camera
        showStars = (try? c.decodeIfPresent(Bool.self, forKey: .showStars)) ?? d.showStars
        showEmission = (try? c.decodeIfPresent(Bool.self, forKey: .showEmission)) ?? d.showEmission
        alignmentDiagnostics = (try? c.decodeIfPresent(Bool.self, forKey: .alignmentDiagnostics))
            ?? d.alignmentDiagnostics
        // A camera saved with a bad value falls back to the start view rather than an unusable map.
        if !camera.ra.isFinite || !camera.dec.isFinite || !(camera.degreesPerPoint > 0) { camera = d.camera }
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
