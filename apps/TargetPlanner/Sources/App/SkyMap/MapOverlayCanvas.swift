import PlannerCore
import SwiftUI

/// Targets, star names and constellation lines over the Metal map (sky map Phase D). Everything comes from
/// PlannerCore's `MapOverlay.build` for the same camera the map draws, so outlines and taps agree.
struct MapOverlayCanvas: View {
    @Environment(AppModel.self) private var model

    nonisolated static let selectedColour = Color(red: 1.0, green: 0.84, blue: 0.47)
    nonisolated static let plannedColour = Color(red: 0.55, green: 0.95, blue: 0.62)
    /// Dark nebula outlines that come with the photo and dust (Phase E): dust brown, apart from the rest of All.
    nonisolated static let darkColour = Color(red: 0.95, green: 0.72, blue: 0.48)

    nonisolated static func colour(_ item: OverlayFrame.Item) -> Color {
        item.tier == .other && item.kind == .dark ? darkColour : colour(item.tier)
    }

    nonisolated static func colour(_ tier: MapTargetTier) -> Color {
        switch tier {
        case .selected: selectedColour
        case .planned: plannedColour
        case .ranked: Color(white: 0.92)
        case .other: Color(white: 0.7)
        }
    }

    var body: some View {
        // Plain values are read here (registering the canvas for their changes); the frame is built in the renderer,
        // which knows the size, from the same PlannerCore call the tap rule makes (AppModel.mapOverlay).
        let map = model.skyMap
        let input = model.mapOverlayInput()
        let index = model.catalog.map { map.targetIndex(for: $0) }
        let camera = map.camera
        let viewpoint = map.viewpoint
        Canvas { ctx, size in
            let s = SIMD2(Double(size.width), Double(size.height))
            let view = camera.clamped(size: s).view(size: s, viewpoint: viewpoint)
            Self.draw(MapOverlay.build(input, index: index, view: view), in: &ctx)
        }
    }

    nonisolated private static func cg(_ p: SIMD2<Double>) -> CGPoint { CGPoint(x: p.x, y: p.y) }

    nonisolated private static func path(_ points: [SIMD2<Double>]) -> Path {
        var path = Path()
        guard let first = points.first else { return path }
        path.move(to: cg(first))
        for p in points.dropFirst() { path.addLine(to: cg(p)) }
        return path
    }

    nonisolated private static func draw(_ frame: OverlayFrame, in ctx: inout GraphicsContext) {
        // Constellation figures, faint.
        if !frame.constellationLines.isEmpty {
            var lines = Path()
            for run in frame.constellationLines { lines.addPath(path(run)) }
            ctx.stroke(lines, with: .color(Color(red: 0.55, green: 0.65, blue: 0.85).opacity(0.45)), lineWidth: 0.8)
        }

        // Outlines, lowest priority first so the selected target is drawn on top.
        for item in frame.items.reversed() {
            let tint = colour(item)
            let width: CGFloat = item.tier == .selected ? 2 : item.tier == .other ? 1 : 1.3
            let style = StrokeStyle(lineWidth: width, dash: item.dashed ? [5, 4] : [])
            ctx.stroke(path(item.outline), with: .color(tint.opacity(item.tier == .other ? 0.75 : 0.95)), style: style)
            if item.hasMarker {
                let c = cg(item.centre)
                let r: CGFloat = item.tier == .selected ? 6 : 4.5
                ctx.stroke(Path(ellipseIn: CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r)),
                           with: .color(tint), lineWidth: width)
            }
        }

        // Names on a dark backing so they read over bright nebulae.
        for item in frame.items {
            guard let r = item.labelRect else { continue }
            label(item.label, in: r, colour: Self.colour(item), bold: item.tier == .selected, ctx: &ctx)
        }
        for star in frame.starLabels {
            label(star.name, in: star.rect, colour: Color(white: 0.85), bold: false, italic: true, ctx: &ctx)
        }
    }

    nonisolated private static func label(_ text: String, in r: ScreenRect, colour: Color, bold: Bool,
                                          italic: Bool = false, ctx: inout GraphicsContext) {
        let rect = CGRect(x: r.x, y: r.y, width: r.width, height: r.height)
        ctx.fill(Path(roundedRect: rect, cornerRadius: 4), with: .color(.black.opacity(0.4)))
        var font = Font.caption
        if bold { font = font.weight(.semibold) }
        if italic { font = font.italic() }
        ctx.draw(Text(text).font(font).foregroundStyle(colour),
                 at: CGPoint(x: rect.midX, y: rect.midY), anchor: .center)
    }
}
