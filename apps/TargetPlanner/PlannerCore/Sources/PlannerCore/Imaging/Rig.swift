import Foundation

/// A telescope + camera combination. Derived values (pixel scale, field of view) are computed.
public struct Rig: Codable, Sendable, Equatable, Hashable, Identifiable {
    public var id: String
    public var name: String
    public var focalLengthMM: Double
    public var apertureMM: Double
    /// Central obstruction as a fraction of the aperture diameter.
    public var obstruction: Double
    public var pixelMicrons: Double
    public var widthPx: Int
    public var heightPx: Int
    public var readNoise: Double          // e- per pixel
    public var darkCurrent: Double        // e- per second per pixel
    public var subSeconds: Double

    public init(id: String, name: String, focalLengthMM: Double, apertureMM: Double, obstruction: Double,
                pixelMicrons: Double = 3.76, widthPx: Int = 6248, heightPx: Int = 4176,
                readNoise: Double = 1.2, darkCurrent: Double = 0.001, subSeconds: Double = 600) {
        self.id = id
        self.name = name
        self.focalLengthMM = focalLengthMM
        self.apertureMM = apertureMM
        self.obstruction = obstruction
        self.pixelMicrons = pixelMicrons
        self.widthPx = widthPx
        self.heightPx = heightPx
        self.readNoise = readNoise
        self.darkCurrent = darkCurrent
        self.subSeconds = subSeconds
    }

    /// Spec, Settings model: both rigs use the ASI2600MC Duo.
    public static let fra400 = Rig(id: "FRA400", name: "FRA400 + 0.72×", focalLengthMM: 280, apertureMM: 72, obstruction: 0)
    public static let rc6 = Rig(id: "RC6", name: "RC6 + reducer", focalLengthMM: 936, apertureMM: 152, obstruction: 0.5)
    public static let defaults = [fra400, rc6]

    /// Position angle of the frame's long side, degrees from north through east. Fixed at 90 (long side
    /// east to west) on both rigs: no rotator yet (Jake, 2026-12-17). Audit package 7 makes it a setting.
    public var cameraAngle: Double { 90 }

    /// Arc-seconds per pixel.
    public var pixelScale: Double { 206.265 * pixelMicrons / focalLengthMM }
    /// Field of view in degrees.
    public var fovLongDeg: Double { Double(max(widthPx, heightPx)) * pixelScale / 3600 }
    public var fovShortDeg: Double { Double(min(widthPx, heightPx)) * pixelScale / 3600 }
    /// Clear aperture area in cm².
    public var areaCm2: Double {
        let r = apertureMM / 20
        return Double.pi * r * r * (1 - obstruction * obstruction)
    }
}
