import MetalKit
import PlannerCore
import SwiftUI

/// A fixed-camera map for the framing previews (sky map Phase F, framework "SkyMapSnapshotView"): the same engine and
/// the layers last used on the map (no ground or grids), north up and east left, no gestures. It draws again as tiles
/// arrive, through the map model's preview hooks.
struct SkySnapshotView: UIViewRepresentable {
    let map: SkyMapModel
    let camera: SkyCamera

    func makeCoordinator() -> Coordinator { Coordinator(map: map) }

    func makeUIView(context: Context) -> MTKView {
        let view = MTKView(frame: .zero, device: map.engine?.device)
        view.colorPixelFormat = .bgra8Unorm
        view.clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
        view.framebufferOnly = true
        view.isPaused = true
        view.enableSetNeedsDisplay = true
        view.autoResizeDrawable = true
        view.backgroundColor = .black
        view.isUserInteractionEnabled = false
        (view.layer as? CAMetalLayer)?.presentsWithTransaction = true
        view.delegate = context.coordinator
        context.coordinator.camera = camera
        context.coordinator.attach(view)
        return view
    }

    func updateUIView(_ view: MTKView, context: Context) {
        // Reading these registers the preview for layer changes made on the map.
        _ = map.settings
        _ = map.packStatus
        context.coordinator.camera = camera
        view.setNeedsDisplay()
    }

    static func dismantleUIView(_ view: MTKView, coordinator: Coordinator) {
        coordinator.detach()
    }

    @MainActor
    final class Coordinator: NSObject, MTKViewDelegate {
        let map: SkyMapModel
        var camera = SkyCamera(ra: 0, dec: 0, degreesPerPoint: 0.01)
        private let id = UUID()

        init(map: SkyMapModel) { self.map = map }

        func attach(_ view: MTKView) {
            map.addPreviewHook(id) { [weak view] in view?.setNeedsDisplay() }
        }

        func detach() { map.removePreviewHook(id) }

        func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {
            view.setNeedsDisplay()
        }

        func draw(in view: MTKView) {
            guard let engine = map.engine else { return }
            let s = map.settings
            let layers = SkyMapEngine.Layers(lines: s.lines, photo: s.photo.survey, photoOpacity: s.photoOpacity,
                                             dust: s.showDust ? s.dustSurvey : nil, dustOpacity: s.dustOpacity,
                                             brightness: s.brightness, palette: s.palette,
                                             levels: s.levels, stars: s.showStars, ground: false,
                                             meridian: false, altAzGrid: false, equatorialGrid: false)
            engine.draw(in: view, camera: camera, viewpoint: map.viewpoint, horizon: map.horizon, layers: layers)
        }
    }
}

/// Real sky behind a framing preview: the true frames (numbered for a mosaic) and the target's outline over the map's
/// layers, north up and east left like the ASIAIR's atlas. Shown once the whole-sky pack is on the phone; the
/// previews keep their schematic until then.
struct FramingSkyView: View {
    @Environment(AppModel.self) private var model
    let target: Target
    let rig: Rig
    /// The grid; 1 × 1 for a single frame. Its angle is the long side's position angle.
    let spec: MosaicSpec
    let height: CGFloat
    /// Other targets drawn faintly (the group in "Recommended framing", audit F15).
    var others: [Target] = []
    /// Targets the framing gives up, drawn in orange (the trade-off framing's dropped neighbours).
    var dropped: [Target] = []

    var body: some View {
        let centre = spec.centre(for: target)
        // The map's selection yellow: kind colours (red for emission) vanish against the nebulae.
        let tint = MapOverlayCanvas.selectedColour
        GeometryReader { proxy in
            let size = SIMD2(Double(max(proxy.size.width, 1)), Double(max(proxy.size.height, 1)))
            let camera = Self.camera(target: target, rig: rig, spec: spec, centre: centre, size: size)
            ZStack {
                SkySnapshotView(map: model.skyMap, camera: camera)
                Canvas { ctx, s in
                    let sz = SIMD2(Double(s.width), Double(s.height))
                    let view = camera.clamped(size: sz).view(size: sz)
                    Self.drawOthers(others, view: view, in: &ctx)
                    Self.drawOthers(dropped, colour: .orange, view: view, in: &ctx)
                    Self.drawOverlay(target: target, tint: tint, rig: rig, spec: spec, centre: centre, view: view, in: &ctx)
                }
                .allowsHitTesting(false)
            }
        }
        .frame(height: height)
        .clipShape(RoundedRectangle(cornerRadius: Theme.Corner.card))
    }

    /// North-up camera on the grid's centre showing the grid and the target with a margin.
    static func camera(target: Target, rig: Rig, spec: MosaicSpec, centre: Equatorial, size: SIMD2<Double>) -> SkyCamera {
        let cov = spec.coverage(rig: rig)
        let diagonal = (cov.long * cov.long + cov.short * cov.short).squareRoot()
        let t = Equatorial(ra: target.raDeg, dec: target.decDeg)
        let offset = TangentPlane.project(t, center: centre).map { 2 * ($0.xi * $0.xi + $0.eta * $0.eta).squareRoot() } ?? 0
        let span = max(diagonal, target.majArcmin / 60 + offset) * 1.1
        return SkyCamera(ra: centre.ra, dec: centre.dec, degreesPerPoint: span / max(1, min(size.x, size.y)))
    }

    nonisolated private static func cg(_ p: SIMD2<Double>) -> CGPoint { CGPoint(x: p.x, y: p.y) }

    /// Outlines of other targets, thin and white (or `colour`), under the target's own.
    nonisolated static func drawOthers(_ others: [Target], colour: Color = .white, view: ViewState,
                                       in ctx: inout GraphicsContext) {
        for t in others {
            let v = SkyFrames.vector(ra: t.raDeg, dec: t.decDeg)
            guard let o = MapOverlay.outline(t, vector: v, view: view), let first = o.points.first else { continue }
            var path = Path()
            path.move(to: cg(first))
            for p in o.points.dropFirst() { path.addLine(to: cg(p)) }
            ctx.stroke(path, with: .color(colour.opacity(colour == .white ? 0.75 : 0.9)),
                       style: StrokeStyle(lineWidth: colour == .white ? 1 : 1.4, dash: o.dashed ? [4, 3] : []))
        }
    }

    nonisolated static func drawOverlay(target: Target, tint: Color, rig: Rig, spec: MosaicSpec, centre: Equatorial, view: ViewState,
                            in ctx: inout GraphicsContext) {
        let v = SkyFrames.vector(ra: target.raDeg, dec: target.decDeg)
        if let o = MapOverlay.outline(target, vector: v, view: view), let first = o.points.first {
            var path = Path()
            path.move(to: cg(first))
            for p in o.points.dropFirst() { path.addLine(to: cg(p)) }
            ctx.stroke(path, with: .color(tint),
                       style: StrokeStyle(lineWidth: 1.2, dash: o.dashed ? [5, 4] : []))
        }
        let frames = Footprint.frames(spec, rig: rig, centre: centre)
        let overlay = FramingOverlay.build(frames, view: view, anchor: view.size / 2)
        for panel in overlay.panels {
            guard let first = panel.polygon.first else { continue }
            var path = Path()
            path.move(to: cg(first))
            for p in panel.polygon.dropFirst() { path.addLine(to: cg(p)) }
            path.closeSubpath()
            ctx.stroke(path, with: .color(.black.opacity(0.5)), lineWidth: 3.5)
            ctx.stroke(path, with: .color(MapOverlayCanvas.frameColour), lineWidth: 1.6)
            if spec.panels > 1 {
                ctx.draw(Text("\(panel.number)").font(.caption2.bold()).foregroundStyle(MapOverlayCanvas.frameColour),
                         at: cg(panel.centre))
            }
        }
        ctx.draw(Text("North").font(.caption2).foregroundStyle(.white.opacity(0.8)), at: CGPoint(x: view.size.x / 2, y: 9))
        ctx.draw(Text("East").font(.caption2).foregroundStyle(.white.opacity(0.8)), at: CGPoint(x: 18, y: view.size.y / 2))
    }
}
