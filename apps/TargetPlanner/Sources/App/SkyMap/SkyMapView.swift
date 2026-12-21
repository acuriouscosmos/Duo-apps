import MetalKit
import PlannerCore
import SwiftUI
import UIKit

/// The Metal map view with UIKit gestures: drag pans (the grabbed sky point stays under the finger), pinch zooms
/// about the fingers and pans with them, double tap zooms in two times, a two-finger tap zooms out, a single tap
/// selects a target by the tap rule (AppModel.mapTapped). Draws on demand.
struct SkyMapView: UIViewRepresentable {
    let map: SkyMapModel

    func makeCoordinator() -> Coordinator { Coordinator(map: map) }

    func makeUIView(context: Context) -> SkyMTKView {
        let view = SkyMTKView(frame: .zero, device: map.engine?.device)
        view.colorPixelFormat = .bgra8Unorm
        view.clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
        view.framebufferOnly = true
        view.isPaused = true
        view.enableSetNeedsDisplay = true
        view.autoResizeDrawable = true
        view.backgroundColor = .black
        (view.layer as? CAMetalLayer)?.presentsWithTransaction = true
        view.delegate = context.coordinator
        context.coordinator.attach(view)
        return view
    }

    func updateUIView(_ view: SkyMTKView, context: Context) {
        // Reading these registers the view for their changes; any change draws again.
        _ = map.settings
        _ = map.packStatus
        _ = map.viewpoint
        _ = map.horizon
        view.setNeedsDisplay()
    }

    static func dismantleUIView(_ view: SkyMTKView, coordinator: Coordinator) {
        coordinator.detach()
    }

    final class SkyMTKView: MTKView {
        var onLayout: (() -> Void)?
        override func layoutSubviews() {
            super.layoutSubviews()
            onLayout?()
            setNeedsDisplay()
        }
    }

    @MainActor
    final class Coordinator: NSObject, MTKViewDelegate, UIGestureRecognizerDelegate {
        let map: SkyMapModel
        private weak var view: SkyMTKView?
        private var panGrab: SkyVector?
        private var pinchStart: (camera: SkyCamera, grab: SkyVector)?
        private var pinching = false
        private var momentum: CADisplayLink?
        private var velocity = SIMD2<Double>.zero
        private var lastTick: CFTimeInterval = 0

        init(map: SkyMapModel) { self.map = map }

        func attach(_ v: SkyMTKView) {
            view = v
            map.drawHook = { [weak v] in v?.setNeedsDisplay() }
            v.onLayout = { [weak self, weak v] in
                guard let self, let v else { return }
                self.map.viewSize = SIMD2(Double(v.bounds.width), Double(v.bounds.height))
                self.map.viewScale = Double(v.contentScaleFactor)
            }
            let pan = UIPanGestureRecognizer(target: self, action: #selector(onPan(_:)))
            pan.maximumNumberOfTouches = 1
            let pinch = UIPinchGestureRecognizer(target: self, action: #selector(onPinch(_:)))
            let doubleTap = UITapGestureRecognizer(target: self, action: #selector(onDoubleTap(_:)))
            doubleTap.numberOfTapsRequired = 2
            let twoFinger = UITapGestureRecognizer(target: self, action: #selector(onTwoFingerTap(_:)))
            twoFinger.numberOfTouchesRequired = 2
            let tap = UITapGestureRecognizer(target: self, action: #selector(onTap(_:)))
            tap.require(toFail: doubleTap)
            // Phase F: a long press frames here.
            let press = UILongPressGestureRecognizer(target: self, action: #selector(onLongPress(_:)))
            press.minimumPressDuration = 0.5
            for g in [pan, pinch, doubleTap, twoFinger, tap, press] as [UIGestureRecognizer] {
                g.delegate = self
                v.addGestureRecognizer(g)
            }
        }

        func detach() {
            stopMomentum()
            map.drawHook = nil
        }

        private var size: SIMD2<Double> {
            guard let view else { return SIMD2(1, 1) }
            return SIMD2(Double(view.bounds.width), Double(view.bounds.height))
        }

        private func point(_ g: UIGestureRecognizer) -> SIMD2<Double> {
            let p = g.location(in: view)
            return SIMD2(Double(p.x), Double(p.y))
        }

        func gestureRecognizer(_ g: UIGestureRecognizer,
                               shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
            (g is UIPanGestureRecognizer && other is UIPinchGestureRecognizer)
                || (g is UIPinchGestureRecognizer && other is UIPanGestureRecognizer)
        }

        @objc func onPan(_ g: UIPanGestureRecognizer) {
            let p = point(g)
            switch g.state {
            case .began:
                stopMomentum()
                panGrab = map.camera.view(size: size, viewpoint: map.viewpoint).sky(at: p)
            case .changed:
                guard !pinching else { panGrab = nil; return }
                guard let grab = panGrab else {
                    panGrab = map.camera.view(size: size, viewpoint: map.viewpoint).sky(at: p)
                    return
                }
                map.camera = map.camera.panned(keeping: grab, at: p, size: size, viewpoint: map.viewpoint)
            case .ended:
                panGrab = nil
                let v = g.velocity(in: view)
                startMomentum(SIMD2(Double(v.x), Double(v.y)))
            default:
                panGrab = nil
            }
        }

        @objc func onPinch(_ g: UIPinchGestureRecognizer) {
            let mid = point(g)
            switch g.state {
            case .began:
                stopMomentum()
                pinching = true
                pinchStart = (map.camera, map.camera.view(size: size, viewpoint: map.viewpoint).sky(at: mid))
            case .changed:
                guard let s = pinchStart, g.numberOfTouches >= 2 else { return }
                map.camera = SkyCamera.pinched(from: s.camera, grabbed: s.grab, scale: Double(g.scale), midpoint: mid,
                                               size: size, viewpoint: map.viewpoint)
            default:
                pinching = false
                pinchStart = nil
            }
        }

        @objc func onTap(_ g: UITapGestureRecognizer) {
            stopMomentum()
            map.tapHandler?(point(g))
        }

        @objc func onLongPress(_ g: UILongPressGestureRecognizer) {
            guard g.state == .began else { return }
            stopMomentum()
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            map.longPressHandler?(point(g))
        }

        @objc func onDoubleTap(_ g: UITapGestureRecognizer) {
            stopMomentum()
            map.camera = map.camera.zoomed(by: 2, about: point(g), size: size, viewpoint: map.viewpoint)
        }

        @objc func onTwoFingerTap(_ g: UITapGestureRecognizer) {
            stopMomentum()
            map.camera = map.camera.zoomed(by: 0.5, about: point(g), size: size, viewpoint: map.viewpoint)
        }

        // MARK: Flick

        private func startMomentum(_ v: SIMD2<Double>) {
            guard (v * v).sum().squareRoot() > 150, view != nil else { return }
            velocity = v
            lastTick = CACurrentMediaTime()
            let link = CADisplayLink(target: self, selector: #selector(tick))
            link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
            link.add(to: .main, forMode: .common)
            momentum = link
        }

        private func stopMomentum() {
            momentum?.invalidate()
            momentum = nil
        }

        @objc private func tick(_ link: CADisplayLink) {
            let now = CACurrentMediaTime()
            let dt = min(0.05, now - lastTick)
            lastTick = now
            velocity *= exp(-4.5 * dt)
            guard (velocity * velocity).sum().squareRoot() > 20 else { stopMomentum(); return }
            let c = size / 2
            let grab = map.camera.view(size: size, viewpoint: map.viewpoint).sky(at: c)
            map.camera = map.camera.panned(keeping: grab, at: c + velocity * dt, size: size, viewpoint: map.viewpoint)
        }

        // MARK: MTKViewDelegate

        func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {
            view.setNeedsDisplay()
        }

        func draw(in view: MTKView) {
            guard let engine = map.engine else { return }
            let s = map.settings
            let layers = SkyMapEngine.Layers(lines: s.lines, photo: s.photo.survey, photoOpacity: s.photoOpacity,
                                             dust: s.showDust ? s.dustSurvey : nil, dustOpacity: s.dustOpacity,
                                             brightness: s.brightness, palette: s.palette,
                                             levels: s.levels, stars: s.showStars, ground: s.showGround,
                                             meridian: s.showMeridian, altAzGrid: s.showAltAzGrid,
                                             equatorialGrid: s.showEquatorialGrid)
            let info = engine.draw(in: view, camera: map.camera, viewpoint: map.viewpoint, horizon: map.horizon,
                                   layers: layers)
            if map.settings.alignmentDiagnostics, info != map.frameInfo { map.frameInfo = info }
        }
    }
}
