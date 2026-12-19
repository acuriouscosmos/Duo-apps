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
        let viewpoint = map.viewpoint
        Canvas { ctx, size in
            let s = SIMD2(Double(size.width), Double(size.height))
            let view = camera.clamped(size: s).view(size: s, viewpoint: viewpoint)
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
        .overlay(alignment: .topLeading) {
            Text("Order \(info.order) · drawn \(info.drawn) (\(info.fallback) from a parent, \(info.survey) from the survey) · photo \(info.photo) at order \(info.photoOrder) · dust \(info.dust) · loading \(info.loading) · \(String(format: "%.1f", info.milliseconds)) ms")
                .font(.caption2.monospacedDigit())
                .padding(6)
                .background(.black.opacity(0.6))
                .foregroundStyle(.yellow)
                .padding(.top, 110)
                .padding(.leading, 12)
        }
    }
}

/// Compass points on the horizon (North, East, South, West), drawn just above the horizon line.
struct MapLabelsCanvas: View {
    let map: SkyMapModel

    var body: some View {
        let camera = map.camera
        let viewpoint = map.viewpoint
        Canvas { ctx, size in
            let s = SIMD2(Double(size.width), Double(size.height))
            let view = camera.clamped(size: s).view(size: s, viewpoint: viewpoint)
            for c in Compass.cardinals {
                let v = viewpoint.vector(azimuth: c.azimuth, altitude: 0)
                // Only the half of the sky in front of the viewer (the far side maps to huge distances).
                guard view.matrix.r2.dot(v) > -0.2, let p = view.screen(of: v),
                      p.x > -60, p.y > -30, p.x < s.x + 60, p.y < s.y + 30 else { continue }
                let label = Text(c.name).font(.headline).foregroundStyle(Color(red: 0.6, green: 1, blue: 0.6))
                ctx.draw(label, at: CGPoint(x: p.x, y: p.y - 4), anchor: .bottom)
            }
        }
    }
}
