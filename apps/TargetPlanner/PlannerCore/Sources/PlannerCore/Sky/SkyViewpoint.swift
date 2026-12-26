import Foundation

/// How the map is held. Horizon: the zenith is up and azimuth grows to the right (facing south, west is on the
/// right). Equatorial: north is up and east is left (the ASIAIR atlas). Neither rotates.
public enum SkyMapMode: String, Sendable, Codable, CaseIterable {
    case horizon, equatorial
}

/// Where and when the sky is seen: the site and the map time, with J2000 → horizon frame (x north, y west,
/// z zenith; precession included, refraction left out so lines are geometric).
public struct SkyViewpoint: Sendable, Equatable {
    public let observer: Observer
    public let date: Date
    public let toHorizon: SkyMatrix

    public init(observer: Observer, date: Date) {
        self.observer = observer
        self.date = date
        let time = AstroTime(date)
        let lst = AstroMath.norm360(time.gmst + observer.longitude)
        toHorizon = SkyFrames.horizon(latitude: observer.latitude, lst: lst) * SkyFrames.precession(to: time)
    }

    /// J2000 → the frame a camera in `mode` measures its centre in.
    public func frame(_ mode: SkyMapMode) -> SkyMatrix {
        mode == .horizon ? toHorizon : .identity
    }

    public func horizontal(_ j2000: SkyVector) -> Horizontal {
        SkyFrames.horizontal(toHorizon * j2000)
    }

    /// J2000 direction of an azimuth (north through east) and altitude, degrees.
    public func vector(azimuth: Double, altitude: Double) -> SkyVector {
        toHorizon.transposed * SkyFrames.vector(ra: -azimuth, dec: altitude)
    }

    /// The map's default time (Jake, 2026-12-18): the start of astronomical darkness while that is still ahead,
    /// otherwise now. A night without astronomical darkness uses nautical dusk, then sunset; now when it has none.
    /// "Tonight" moves on when the dark window ends (AppModel.nightDay), so from then on this is the coming night's dusk.
    public static func mapTime(now: Date, night: NightTimes?) -> Date {
        guard let n = night, let dusk = n.astronomicalDusk ?? n.nauticalDusk ?? n.sunset else { return now }
        return now < dusk ? dusk : now
    }
}

/// Grid spacing for the map's alt-az and equatorial grids: the finest step whose lines stand at least
/// `minimumPoints` apart at the centre's scale.
public enum SkyGrid {
    /// Altitude, azimuth and declination steps, degrees.
    public static let angleSteps: [Double] = [0.25, 0.5, 1, 2, 5, 10, 15, 30]
    /// Right ascension steps, degrees (1, 2, 5, 10, 20 and 30 minutes, 1 and 2 hours).
    public static let hourSteps: [Double] = [0.25, 0.5, 1.25, 2.5, 5, 7.5, 15, 30]

    public static func step(degreesPerPoint: Double, minimumPoints: Double = 70, from steps: [Double]) -> Double {
        steps.first { $0 / degreesPerPoint >= minimumPoints } ?? steps.last ?? 30
    }
}

/// Compass words for the map (spelled out: no letter-only labels).
public enum Compass {
    public static let cardinals: [(azimuth: Double, name: String)] = [
        (0, "North"), (90, "East"), (180, "South"), (270, "West"),
    ]

    /// The nearest of the eight points, e.g. "Southwest".
    public static func point(azimuth: Double) -> String {
        let names = ["North", "Northeast", "East", "Southeast", "South", "Southwest", "West", "Northwest"]
        return names[Int((AstroMath.norm360(azimuth) + 22.5) / 45) % 8]
    }
}
