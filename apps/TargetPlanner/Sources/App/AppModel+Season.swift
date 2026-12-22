import Foundation
import PlannerCore

/// Season view (audit F2, package 6): the year of nights the target pages share, and the list's "season ending" tag.
extension AppModel {
    /// Nights within which a target's season end tags it in the list.
    static let seasonTagNights = 30

    var seasonKey: String {
        let s = settings.site
        return "\(s.observer.latitude) \(s.observer.longitude) \(s.horizon.altitudes) \(s.timeZoneID) "
            + "\(settings.darknessLimit.rawValue) \(Int(nightDay(0).timeIntervalSince1970))"
    }

    /// A year of nights from tonight for the current site and darkness limit, built once (about 0.15 s) and shared.
    func seasonSky() async -> SeasonSky {
        let key = seasonKey
        if let c = seasonSkyCache, c.key == key { return c.sky }
        if let t = seasonSkyTask, t.key == key { return await t.task.value }
        let site = settings.site, limit = settings.darknessLimit, first = nightDay(0)
        let task = Task.detached(priority: .userInitiated) {
            SeasonSky(site: site, limit: limit, firstNight: first, nights: 365)
        }
        seasonSkyTask = (key, task)
        let sky = await task.value
        if seasonSkyTask?.key == key {
            seasonSkyCache = (key, sky)
            seasonSkyTask = nil
        }
        return sky
    }

    func season(for target: Target) async -> Season {
        let sky = await seasonSky()
        return await Task.detached(priority: .userInitiated) { Season(target: target, sky: sky) }.value
    }

    /// A target's coming nights before any Moon rule (`SkyHours` applies one).
    func skyTrack(for target: Target, nights: Int) async -> SkyTrack {
        let sky = await seasonSky()
        return await Task.detached(priority: .userInitiated) { SkyTrack(target: target, sky: sky, nights: nights) }.value
    }

    /// After each re-score: which visible targets leave their season within 30 nights of the night on screen.
    func refreshSeasonTags() {
        let site = settings.site, limit = settings.darknessLimit, first = nightDay(nightOffset)
        let targets = rows.lazy.filter { $0.hidden == nil }.map(\.target)
        let list = Array(targets), nights = Self.seasonTagNights
        seasonTagTask?.cancel()
        seasonTagTask = Task {
            let ends = await Self.offMain(priority: .utility) { () -> [String: Date] in
                let sky = SeasonSky(site: site, limit: limit, firstNight: first, nights: nights + 1, moon: false)
                var out: [String: Date] = [:]
                for t in list {
                    // A newer re-score replaces this run: stop early (code audit C13); the result is dropped below.
                    if Task.isCancelled { break }
                    if let end = sky.seasonEnd(ra: t.raDeg, dec: t.decDeg, within: nights) { out[t.id] = end }
                }
                return out
            }
            guard !Task.isCancelled, let ends else { return }
            setSeasonEnds(ends)
        }
    }
}
