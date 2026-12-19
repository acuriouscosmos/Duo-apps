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
    /// Camera rotation as the ASIAIR shows it (audit F14, package 7; Jake, 2026-12-19: his FRA400 solves at
    /// "Rotation 90.3°" with the frame's long side north to south). 0 = long side east to west, 90 = north to south.
    /// Assumed to turn the same way as position angle (north through east); only 0 and 90 are confirmed so far.
    public var rotationDeg: Double
    /// A rotator (or a camera turned by hand between targets): mosaic suggestions may then turn the grid to
    /// the target. Off: every frame and grid is at `cameraAngle`.
    public var canRotate: Bool

    public init(id: String, name: String, focalLengthMM: Double, apertureMM: Double, obstruction: Double,
                pixelMicrons: Double = 3.76, widthPx: Int = 6248, heightPx: Int = 4176,
                readNoise: Double = 1.2, darkCurrent: Double = 0.001, subSeconds: Double = 600,
                rotationDeg: Double = 90, canRotate: Bool = false) {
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
        self.rotationDeg = rotationDeg
        self.canRotate = canRotate
    }

    enum CodingKeys: String, CodingKey {
        case id, name, focalLengthMM, apertureMM, obstruction, pixelMicrons, widthPx, heightPx, readNoise, darkCurrent,
             subSeconds, rotationDeg, canRotate
    }

    /// The fields from before package 7 are required as they always were; the camera angle and rotator switch
    /// are optional so settings saved by older builds still load (audit rule: saved types gain only optional fields).
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        focalLengthMM = try c.decode(Double.self, forKey: .focalLengthMM)
        apertureMM = try c.decode(Double.self, forKey: .apertureMM)
        obstruction = try c.decode(Double.self, forKey: .obstruction)
        pixelMicrons = try c.decode(Double.self, forKey: .pixelMicrons)
        widthPx = try c.decode(Int.self, forKey: .widthPx)
        heightPx = try c.decode(Int.self, forKey: .heightPx)
        readNoise = try c.decode(Double.self, forKey: .readNoise)
        darkCurrent = try c.decode(Double.self, forKey: .darkCurrent)
        subSeconds = try c.decode(Double.self, forKey: .subSeconds)
        // Build 177.1 stored "cameraAngleDeg" (long side, 90 = east-west) before the ASIAIR comparison; it is ignored
        // so every rig starts at the ASIAIR's 90 (Jake's camera).
        rotationDeg = try c.decodeIfPresent(Double.self, forKey: .rotationDeg) ?? 90
        canRotate = try c.decodeIfPresent(Bool.self, forKey: .canRotate) ?? false
    }

    /// Spec, Settings model: both rigs use the ASI2600MC Duo.
    public static let fra400 = Rig(id: "FRA400", name: "FRA400 + 0.72×", focalLengthMM: 280, apertureMM: 72, obstruction: 0)
    public static let rc6 = Rig(id: "RC6", name: "RC6 + reducer", focalLengthMM: 936, apertureMM: 152, obstruction: 0.5)
    public static let defaults = [fra400, rc6]

    /// Position angle of the frame's long side, degrees from north through east, in 0..<180 (a frame turned
    /// by 180° is the same frame): the ASIAIR rotation plus 90. Default 0 (long side north to south), as Jake's
    /// fixed camera at ASIAIR 90°. Mosaic grids and framing use this.
    public var cameraAngle: Double { Rig.longSide(forRotation: rotationDeg) }

    /// The long side's position angle for an ASIAIR rotation, in 0..<180.
    public static func longSide(forRotation rotation: Double) -> Double {
        AstroMath.norm360(rotation + 90).truncatingRemainder(dividingBy: 180)
    }

    /// The ASIAIR rotation for a long-side position angle (the inverse of `cameraAngle`), in 0..<180.
    public static func rotation(forLongSide pa: Double) -> Double {
        AstroMath.norm360(pa - 90).truncatingRemainder(dividingBy: 180)
    }

    /// The rigs the app ships with; they can be edited but not deleted.
    public var isBuiltIn: Bool { Rig.defaults.contains { $0.id == id } }

    /// A copy under a new name, for a second configuration of the same scope (audit F14: the FRA400 at 400 mm
    /// without the reducer). The id is the name, made unique among `existing`, and never changes afterwards.
    public func copy(named newName: String, existing: [Rig]) -> Rig {
        let base = newName.trimmingCharacters(in: .whitespaces).isEmpty ? "\(name) copy" : newName.trimmingCharacters(in: .whitespaces)
        var candidate = base, n = 2
        while existing.contains(where: { $0.id == candidate }) {
            candidate = "\(base) \(n)"
            n += 1
        }
        var r = self
        r.id = candidate
        r.name = base
        return r
    }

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
