import Foundation

/// One night's 5-minute grid over the dark window (spec, Astronomy engine: per-night precompute):
/// sidereal time, Moon and forecast weights per step. Target tracks are computed from it by `Scorer`.
public struct NightContext: Sendable {
    public static let stepMinutes = 5.0

    public let site: Site
    public let times: NightTimes
    public let limit: DarknessLimit
    /// Start and end of the dark window at `limit`; nil when the sun never gets that low.
    public let darkStart: Date?
    public let darkEnd: Date?
    public let steps: [Date]
    let lst: [Double]                 // degrees
    let moonRA: [Double]
    let moonDec: [Double]
    let moonAlt: [Double]             // topocentric, refracted
    public let moonIllumination: Double
    let moonPhaseAngle: Double
    /// Forecast per step; cloud weight is 1 where the forecast doesn't reach.
    let cloudWeight: [Double]
    /// Forecast cloud cover % per step (nil past the forecast).
    let cloudCover: [Double?]
    let transparency: [Double?]
    let seeing: [Double?]
    /// Fraction of dark steps the forecast covers (0 = astronomy only).
    public let forecastCoverage: Double

    /// `day` is any time on the local date whose evening starts the night. With `precipitation` (the National
    /// Weather Service hours), a step whose chance of rain or snow is 30% or more counts as clouded out.
    public init(site: Site, day: Date, limit: DarknessLimit = .astronomical, forecast: Forecast? = nil,
                precipitation: PrecipForecast? = nil) {
        self.site = site
        self.limit = limit
        let observer = site.observer
        let times = Twilight.night(of: day, observer: observer, timeZone: site.timeZone)
        self.times = times
        let start = limit == .astronomical ? times.astronomicalDusk : times.nauticalDusk
        let end = limit == .astronomical ? times.astronomicalDawn : times.nauticalDawn
        darkStart = start
        darkEnd = end

        var steps: [Date] = []
        if let start, let end, end > start {
            var t = start
            while t < end {
                steps.append(t)
                t = t.addingTimeInterval(Self.stepMinutes * 60)
            }
        }
        self.steps = steps

        var lst: [Double] = [], mRA: [Double] = [], mDec: [Double] = [], mAlt: [Double] = []
        var cloud: [Double] = [], transp: [Double?] = [], seeing: [Double?] = [], cover: [Double?] = []
        var covered = 0
        for date in steps {
            let time = AstroTime(date)
            let l = AstroMath.norm360(time.gmst + observer.longitude)
            lst.append(l)
            let moon = Moon.position(time)
            mRA.append(moon.equatorial.ra)
            mDec.append(moon.equatorial.dec)
            let geo = HorizonMath.horizontal(moon.equatorial, lst: l, latitude: observer.latitude).alt
            let topo = HorizonMath.moonTopocentricAltitude(geocentric: geo, distanceKm: moon.distanceKm)
            mAlt.append(topo + HorizonMath.refraction(trueAltitude: topo))

            if let f = forecast, let cc = f.value(.cloudCover, at: date) {
                covered += 1
                cover.append(cc)
                let t = f.value(.transparency, at: date)
                cloud.append((t ?? 0) >= Scorer.cloudTransparency ? 0 : Scorer.cloudWeight(cc))
                transp.append(t)
                seeing.append(forecast?.seeing(hour: f.hourIndex(for: date) ?? -1))
            } else {
                cloud.append(1)
                cover.append(nil)
                transp.append(nil)
                seeing.append(nil)
            }
        }
        if let precipitation {
            for (i, date) in steps.enumerated() where (precipitation.hour(at: date)?.chance ?? 0) >= Rain.possibleChance {
                cloud[i] = 0
            }
        }
        self.lst = lst
        moonRA = mRA
        moonDec = mDec
        moonAlt = mAlt
        cloudWeight = cloud
        cloudCover = cover
        transparency = transp
        self.seeing = seeing
        forecastCoverage = steps.isEmpty ? 0 : Double(covered) / Double(steps.count)

        let mid = steps.isEmpty ? day : steps[steps.count / 2]
        let illum = Moon.illumination(AstroTime(mid))
        moonIllumination = illum.fraction
        moonPhaseAngle = illum.phaseAngle
    }

    public var darkHours: Double { Double(steps.count) * Self.stepMinutes / 60 }
    public var hasForecast: Bool { forecastCoverage > 0 }
}
