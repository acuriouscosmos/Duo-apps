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
        // Feature audit FS3: shortlisted and in-progress targets always show, like the plan's.
        let mine = settings.flags.filter { $0.value == .shortlist || $0.value == .inProgress }.keys.sorted()
            .compactMap { target($0) }
        let ranked: [Target] = s.targetSet == .off ? []
            : Array(rows.lazy.filter { $0.hidden == nil }.prefix(MapOverlay.bestCount).map(\.target))
        return MapOverlay.Input(
            set: s.targetSet, kinds: s.targetKinds, selected: map.selectedID.flatMap { target($0) }, planned: planned,
            ranked: ranked, toHorizon: s.showGround ? map.viewpoint.toHorizon : nil,
            starNames: s.showStars && s.showStarNames ? map.starNames : [],
            constellationLines: s.showConstellations ? map.constellationLines : [],
            darkNebulae: s.showsDarkNebulae, mine: mine)
    }

    /// The overlay for a map view of `size` points, as drawn (the canvas and the tap rule use the same frame).
    func mapOverlay(size: SIMD2<Double>) -> OverlayFrame {
        let map = skyMap
        let view = map.camera.clamped(size: size).view(size: size, viewpoint: map.viewpoint)
        let index = catalog.map { map.targetIndex(for: $0) }
        return MapOverlay.build(mapOverlayInput(), index: index, view: view)
    }

    /// A single tap on the map: the tap rule picks a target, or clears the selection on empty sky. While framing, a
    /// tap inside a frame on a target that fits in a frame makes it the framing's target and leaves the frame where it
    /// is (Jake on 197.1: M81 inside an NSNS frame couldn't be picked); otherwise a tap inside a frame picks that
    /// panel (its centre shows on the card). Outside the frames the tap rule runs, and a target moves the framing
    /// onto it (Jake on 184.1: he tapped targets while framing).
    func mapTapped(at point: SIMD2<Double>) {
        let map = skyMap
        if let framing = map.framing {
            // Worked out first: inside `map.framing?.… = rhs` the right side runs while `framing` is being modified,
            // and reading it there is an exclusive-access crash (build 184.1: any tap on the map while framing).
            let picked = framingOverlay(size: map.viewSize).panel(at: point)
            let hit = MapHitTest.pick(at: point, in: mapOverlay(size: map.viewSize), after: map.tapMemory)
            map.tapMemory = hit.memory
            let hitTarget = hit.id.flatMap { target($0) }
            if picked == nil {
                if let id = hit.id {
                    startFraming(id)
                    return
                }
            } else if let hitTarget, framing.retargets(to: hitTarget, rig: rig) {
                var f = framing
                f.retarget(to: hitTarget)
                map.selectedID = hitTarget.id
                map.framing = f
                return
            }
            map.framing?.selectedPanel = picked
            return
        }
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

    // MARK: Framing (sky map Phase F)

    /// The framing's frames for the active rig, about the current centre.
    func framingFrames() -> [FrameFootprint] {
        guard let f = skyMap.framing else { return [] }
        return Footprint.frames(f.spec.shot(by: rig), rig: rig, centre: skyMap.framingCentre())
    }

    /// The framing in screen points for a map view of `size` (drawn by the canvas, tested by the tap).
    func framingOverlay(size: SIMD2<Double>) -> FramingOverlay {
        let map = skyMap
        let view = map.camera.clamped(size: size).view(size: size, viewpoint: map.viewpoint)
        return FramingOverlay.build(framingFrames(), view: view, anchor: map.frameAnchor)
    }

    /// Frame (target card, target page, mosaic editor): the active rig's frame on the target, or the given grid,
    /// or the active plan's grid for it; a grid with a moved centre starts there.
    func startFraming(_ id: String, spec given: MosaicSpec? = nil, openMap: Bool = false) {
        guard let t = target(id) else { return }
        let map = skyMap
        map.refreshViewpoint(observer: site, horizon: settings.site.horizon, night: night, timeZone: timeZone)
        let entry = userLog.activePlan?.entries.first { $0.targetID == id }
        // A planned single frame with a moved centre (audit F15) starts there too.
        let planned = entry?.mosaic ?? entry?.centre.map { MosaicSpec(rows: 1, columns: 1, angle: rig.cameraAngle, centre: $0) }
        let spec = (given ?? planned ?? MosaicSpec(rows: 1, columns: 1, angle: rig.cameraAngle)).shot(by: rig)
        let position = Equatorial(ra: t.raDeg, dec: t.decDeg)
        map.selectedID = id
        map.framing = MapFraming(targetID: id, targetPosition: position, spec: spec)
        map.placeFraming(at: spec.centre ?? position, rig: rig, fit: true)
        if openMap { map.requestOpenMap() }
    }

    /// A long press: frame here. The target under the press (the tap rule) becomes the framing's target, so its name
    /// and Add to plan come with it (Jake on 188.1: a press inside G152.4-2.1 said "No target"); the frame stays where
    /// pressed. While framing, the framing moves there and keeps its grid, taking a target pressed on.
    func mapLongPressed(at point: SIMD2<Double>) {
        let map = skyMap
        let size = map.viewSize
        let p = SkyFrames.equatorial(map.camera.clamped(size: size).view(size: size, viewpoint: map.viewpoint).sky(at: point))
        let hitID = MapHitTest.pick(at: point, in: mapOverlay(size: size), after: nil).id
        let hit = hitID.flatMap { target($0) }
        if var f = map.framing {
            f.selectedPanel = nil
            if let hit {
                f.targetID = hit.id
                f.targetPosition = Equatorial(ra: hit.raDeg, dec: hit.decDeg)
                map.selectedID = hit.id
            }
            map.framing = f
            map.placeFraming(at: p, rig: rig, fit: false)
        } else {
            let planned = hit.flatMap { t in userLog.activePlan?.entries.first { $0.targetID == t.id }?.mosaic }
            var spec = (planned ?? MosaicSpec(rows: 1, columns: 1, angle: rig.cameraAngle)).shot(by: rig)
            spec.centre = nil
            // No target under the press: no highlighted selection either, so nothing suggests one.
            map.selectedID = hit?.id
            map.framing = MapFraming(targetID: hit?.id, targetPosition: hit.map { Equatorial(ra: $0.raDeg, dec: $0.decDeg) },
                                     spec: spec)
            map.placeFraming(at: p, rig: rig, fit: true)
        }
    }

    /// Recentre: the target back under the framing, zoomed to fit.
    func recentreFraming() {
        guard let p = skyMap.framing?.targetPosition else { return }
        skyMap.placeFraming(at: p, rig: rig, fit: true)
    }

    /// Add to plan from the map: the same entry as the mosaic editor makes; a moved centre stays with it (a mosaic's
    /// on the grid, a single frame's on the entry, audit F15).
    func addFramingToPlan() -> String {
        guard let f = skyMap.framing, let id = f.targetID, let t = target(id) else { return "Pick a target to plan." }
        let centre = skyMap.framingCentre()
        let spec = f.isMosaic ? f.planSpec(centre: centre).shot(by: rig) : nil
        return addToPlan(t, filter: defaultFilter(for: t), mosaic: spec, centre: f.isMosaic ? nil : f.savedCentre(centre))
    }

    /// Frame on map at the group's recommended (audit F15) or trade-off centre, as a single frame.
    func startGroupFraming(_ group: FieldGroup, at which: FieldGroup.Centre = .recommended, openMap: Bool = false) {
        guard let c = group.centre(which) else { return }
        startFraming(group.target.id, spec: MosaicSpec(rows: 1, columns: 1, angle: group.angle, centre: c), openMap: openMap)
    }

    /// Moves the current framing to its target's group or trade-off centre (the frame card's buttons).
    func moveFramingToGroupCentre(_ group: FieldGroup, at which: FieldGroup.Centre = .recommended) {
        guard let c = group.centre(which) else { return }
        skyMap.placeFraming(at: c, rig: rig, fit: false)
    }
}
