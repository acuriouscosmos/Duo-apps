import Foundation
import PlannerCore

/// Targets on the map (sky map Phase D): the overlay's inputs come from the ranked list, the active plan and the
/// catalog, so they are put together here; the rules themselves live in PlannerCore (MapOverlay, MapHitTest).
extension AppModel {
    /// What the overlay draws for the map's current switches and selection.
    func mapOverlayInput() -> MapOverlay.Input {
        let map = skyMap
        let s = map.settings
        let planned = (userLog.activePlan?.entries ?? []).compactMap { target($0.targetID) }
        let ranked: [Target] = s.targetSet == .off ? []
            : Array(rows.lazy.filter { $0.hidden == nil }.prefix(MapOverlay.bestCount).map(\.target))
        return MapOverlay.Input(
            set: s.targetSet, kinds: s.targetKinds, selected: map.selectedID.flatMap { target($0) }, planned: planned,
            ranked: ranked, toHorizon: s.showGround ? map.viewpoint.toHorizon : nil,
            starNames: s.showStars && s.showStarNames ? map.starNames : [],
            constellationLines: s.showConstellations ? map.constellationLines : [],
            darkNebulae: s.showsDarkNebulae)
    }

    /// The overlay for a map view of `size` points, as drawn (the canvas and the tap rule use the same frame).
    func mapOverlay(size: SIMD2<Double>) -> OverlayFrame {
        let map = skyMap
        let view = map.camera.clamped(size: size).view(size: size, viewpoint: map.viewpoint)
        let index = catalog.map { map.targetIndex(for: $0) }
        return MapOverlay.build(mapOverlayInput(), index: index, view: view)
    }

    /// A single tap on the map: the tap rule picks a target, or clears the selection on empty sky.
    func mapTapped(at point: SIMD2<Double>) {
        let map = skyMap
        let frame = mapOverlay(size: map.viewSize)
        let result = MapHitTest.pick(at: point, in: frame, after: map.tapMemory)
        map.selectedID = result.id
        map.tapMemory = result.memory
    }

    /// Show on map from a target page or the map's search.
    func showOnMap(_ id: String) {
        guard let t = target(id) else { return }
        skyMap.refreshViewpoint(observer: site, horizon: settings.site.horizon, night: night, timeZone: timeZone)
        skyMap.show(t)
    }
}
