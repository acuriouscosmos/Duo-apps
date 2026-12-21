import PlannerCore
import SwiftUI

/// Horizon editor (spec, Settings model): polar plot with 36 draggable spokes and a list of the same
/// values. Edits a copy; Save writes it to settings, which re-ranks.
struct HorizonEditorView: View {
    @Environment(AppModel.self) private var model
    @State private var profile = HorizonProfile.flat(30)
    @State private var flat = 30.0
    @State private var loaded = false

    var body: some View {
        List {
            Section {
                HorizonPlot(profile: $profile)
                    .frame(height: 320)
            } footer: {
                Text("Drag along a spoke to set the lowest usable altitude in that direction. The centre is the zenith and the edge is 0°; north is up, east is right.")
            }
            Section("Preset") {
                Stepper("Flat \(Int(flat))°", value: $flat, in: 0...80, step: 5)
                Button("Apply to every direction") { profile = .flat(flat) }
            }
            Section("By azimuth") {
                ForEach(0..<36, id: \.self) { i in
                    Stepper(value: Binding(get: { profile[i] }, set: { profile[i] = $0 }), in: 0...90, step: 1) {
                        LabeledContent(Self.label(i), value: "\(Int(profile[i].rounded()))°")
                    }
                }
            }
        }
        .appBackground()
        .navigationTitle("Horizon")
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Save") { model.settings.site.horizon = profile }
                    .disabled(profile == model.settings.site.horizon)
            }
        }
        .onAppear {
            if !loaded {
                profile = model.settings.site.horizon
                loaded = true
            }
        }
    }

    static func label(_ i: Int) -> String {
        let names = [0: "North", 9: "East", 18: "South", 27: "West"]
        let az = "\(i * 10)°"
        return names[i].map { "\($0) \(az)" } ?? az
    }
}

struct HorizonPlot: View {
    @Binding var profile: HorizonProfile

    var body: some View {
        GeometryReader { geo in
            let r = min(geo.size.width, geo.size.height) / 2 - 34
            let c = CGPoint(x: geo.size.width / 2, y: geo.size.height / 2)
            let current = profile
            Canvas { ctx, _ in
                for alt in [0.0, 30, 60] {
                    let rr = r * (90 - alt) / 90
                    ctx.stroke(Path(ellipseIn: CGRect(x: c.x - rr, y: c.y - rr, width: 2 * rr, height: 2 * rr)),
                               with: .color(.gray.opacity(0.4)), lineWidth: 1)
                }
                for i in 0..<36 {
                    var spoke = Path()
                    spoke.move(to: c)
                    spoke.addLine(to: Self.point(i, 0, c, r))
                    ctx.stroke(spoke, with: .color(.gray.opacity(0.2)), lineWidth: 0.5)
                }
                var sky = Path()
                for i in 0...36 {
                    let p = Self.point(i % 36, current[i % 36], c, r)
                    if i == 0 { sky.move(to: p) } else { sky.addLine(to: p) }
                }
                sky.closeSubpath()
                ctx.fill(sky, with: .color(.blue.opacity(0.25)))
                ctx.stroke(sky, with: .color(.yellow), lineWidth: 2)
                for i in 0..<36 {
                    let p = Self.point(i, current[i], c, r)
                    ctx.fill(Path(ellipseIn: CGRect(x: p.x - 3, y: p.y - 3, width: 6, height: 6)), with: .color(.yellow))
                }
                for (i, name) in [(0, "North"), (9, "East"), (18, "South"), (27, "West")] {
                    ctx.draw(Text(name).font(.caption2.bold()), at: Self.point(i, -16, c, r))
                }
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { v in
                let dx = v.location.x - c.x, dy = v.location.y - c.y
                var az = atan2(dx, -dy) * 180 / .pi
                if az < 0 { az += 360 }
                let i = Int((az / 10).rounded()) % 36
                let dist = min((dx * dx + dy * dy).squareRoot(), r)
                profile[i] = (90 * (1 - dist / r)).rounded()
            })
        }
    }

    /// Screen point for spoke `i` at altitude `alt` (centre = 90°, edge = 0°; negative = outside the edge).
    static func point(_ i: Int, _ alt: Double, _ c: CGPoint, _ r: Double) -> CGPoint {
        let az = Double(i) * 10 * .pi / 180
        let rr = r * (90 - alt) / 90
        return CGPoint(x: c.x + rr * sin(az), y: c.y - rr * cos(az))
    }
}
