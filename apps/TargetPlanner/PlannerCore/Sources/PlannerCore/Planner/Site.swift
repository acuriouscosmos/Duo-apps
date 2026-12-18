import Foundation

/// Minimum altitude by azimuth: 36 points at 10° steps (0 = north), linear in between (spec, Site).
public struct HorizonProfile: Codable, Sendable, Equatable {
    public private(set) var altitudes: [Double]

    public init(altitudes: [Double]) {
        precondition(altitudes.count == 36, "36 points at 10° steps")
        self.altitudes = altitudes.map { min(max($0, 0), 90) }
    }

    enum CodingKeys: String, CodingKey { case altitudes }

    /// A saved profile without exactly 36 points would crash the subscript later, so it fails the read instead.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let a = try c.decode([Double].self, forKey: .altitudes)
        guard a.count == 36 else {
            throw DecodingError.dataCorruptedError(forKey: .altitudes, in: c, debugDescription: "Horizon needs 36 points, found \(a.count)")
        }
        self.init(altitudes: a)
    }

    public static func flat(_ alt: Double) -> HorizonProfile { HorizonProfile(altitudes: Array(repeating: alt, count: 36)) }

    public subscript(index: Int) -> Double {
        get { altitudes[((index % 36) + 36) % 36] }
        set { altitudes[((index % 36) + 36) % 36] = min(max(newValue, 0), 90) }
    }

    public var minimum: Double { altitudes.min() ?? 0 }

    /// Limit at an azimuth (degrees).
    public func altitude(atAzimuth az: Double) -> Double {
        let x = AstroMath.norm360(az) / 10
        let i = Int(x)
        let f = x - Double(i)
        return self[i] * (1 - f) + self[i + 1] * f
    }
}

public enum DarknessLimit: String, Codable, Sendable, CaseIterable {
    case astronomical, nautical
}

public struct Site: Codable, Sendable, Equatable {
    public var name: String
    public var observer: Observer
    public var bortle: Int
    /// Measured SQM, which overrides the Bortle mapping when set.
    public var sqm: Double?
    public var horizon: HorizonProfile
    public var timeZoneID: String

    public init(name: String, observer: Observer, bortle: Int, sqm: Double? = nil, horizon: HorizonProfile,
                timeZoneID: String) {
        self.name = name
        self.observer = observer
        self.bortle = bortle
        self.sqm = sqm
        self.horizon = horizon
        self.timeZoneID = timeZoneID
    }

    /// Spec defaults: East Providence, Bortle 7, 30° flat horizon.
    public static let home = Site(name: "Home, East Providence RI", observer: Sites.eastProvidence, bortle: 7,
                                  horizon: .flat(30), timeZoneID: "America/New_York")

    public var zenithSky: Double { sqm ?? SkyBrightness.zenith(bortle: bortle) }
    public var timeZone: TimeZone { TimeZone(identifier: timeZoneID) ?? .current }
}
