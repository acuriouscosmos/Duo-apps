import PlannerCore
import SwiftUI

/// Settings, Diagnostics, Map alignment: tile borders and numbers drawn from the CPU projection over the Metal
/// tiles, with frame time, tiles drawn, tiles loading and the current order. A projection fault shows as borders
/// that do not sit on the tile edges in the picture.
struct MapDiagnosticsCanvas: View {
    let map: SkyMapModel

    var body: some View {
        let info = map.frameInfo
        let camera = map.camera
        Canvas { ctx, size in
            let s = SIMD2(Double(size.width), Double(size.height))
            let view = camera.clamped(size: s).view(size: s)
            for key in info.tiles.prefix(200) {
                let ring = HEALPix.boundary(pixel: key.pixel, order: key.order, steps: 8)
                var path = Path()
                var started = false
                for v in ring + [ring[0]] {
                    guard let p = view.screen(of: v), p.x.isFinite, p.y.isFinite else { started = false; continue }
                    let cg = CGPoint(x: p.x, y: p.y)
                    if started { path.addLine(to: cg) } else { path.move(to: cg); started = true }
                }
                ctx.stroke(path, with: .color(.yellow.opacity(0.8)), lineWidth: 1)
                if let c = view.screen(of: HEALPix.vector(pixel: key.pixel, order: key.order)),
                   c.x > 0, c.y > 0, c.x < s.x, c.y < s.y {
                    ctx.draw(Text(key.description).font(.caption2.monospacedDigit()).foregroundStyle(.yellow),
                             at: CGPoint(x: c.x, y: c.y))
                }
            }
        }
        .overlay(alignment: .bottomLeading) {
            Text("Order \(info.order) · drawn \(info.drawn) (\(info.fallback) from a parent) · loading \(info.loading) · \(String(format: "%.1f", info.milliseconds)) ms")
                .font(.caption2.monospacedDigit())
                .padding(6)
                .background(.black.opacity(0.6))
                .foregroundStyle(.yellow)
                .padding(.bottom, 70)
                .padding(.leading, 12)
        }
    }
}
