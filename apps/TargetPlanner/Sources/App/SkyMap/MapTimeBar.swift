import PlannerCore
import SwiftUI

/// The time scrubber (sky map Phase G): tonight from sunset to sunrise, shaded by how dark it is, with the map's time
/// as a line. Drag anywhere on the track (5-minute steps) or step 15 minutes; the button beside the time goes back
/// to the default (the start of astronomical darkness while it is ahead, otherwise now).
struct MapTimeBar: View {
    let map: SkyMapModel

    var body: some View {
        if let line = map.timeline {
            let date = map.viewpoint.date
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .center) {
                    Text(clock(date)).font(.headline.monospacedDigit())
                    Spacer(minLength: 4)
                    Button(defaultLabel(line)) { map.scrub(to: nil) }
                        .font(.subheadline)
                        .lineLimit(1)
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(map.scrubbedTime == nil)
                    Button {
                        map.showTimeBar = false
                    } label: {
                        Image(systemName: "xmark.circle.fill").font(.title3).foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Close the time scrubber")
                }
                Text(line.light(at: date).label).font(.subheadline).foregroundStyle(.secondary)
                if let moon = map.moon {
                    Text(moonText(moon)).font(.caption).foregroundStyle(.secondary)
                }
                TimeTrack(line: line, date: date, now: map.timeIsNow ? nil : Date.now,
                          zone: map.timeZone) { map.scrub(to: $0) }
                    .frame(height: 30)
                HStack {
                    Text("Sunset \(clock(line.range.lowerBound))")
                    Spacer()
                    Text("Sunrise \(clock(line.range.upperBound))")
                }
                .font(.caption2.monospacedDigit())
                .foregroundStyle(.secondary)
                HStack {
                    Button {
                        map.scrub(to: line.stepped(date, minutes: -MapTimeline.stepMinutes))
                    } label: {
                        Label("15 minutes", systemImage: "chevron.left")
                    }
                    .disabled(date <= line.range.lowerBound)
                    Spacer()
                    Button {
                        map.scrub(to: line.stepped(date, minutes: MapTimeline.stepMinutes))
                    } label: {
                        Label("15 minutes", systemImage: "chevron.right").labelStyle(TrailingIconLabelStyle())
                    }
                    .disabled(date >= line.range.upperBound)
                }
                .font(.subheadline)
                .lineLimit(1)
                .buttonStyle(.bordered)
            }
            .padding(10)
            .frame(maxWidth: 520)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 12))
        }
    }

    private func clock(_ d: Date) -> String {
        d.formatted(Date.FormatStyle(date: .omitted, time: .shortened, timeZone: map.timeZone))
    }

    /// "Now", or "Darkness 5:58 PM" while the default is the coming dusk.
    private func defaultLabel(_ line: MapTimeline) -> String {
        line.defaultTime == line.now ? "Now" : "Darkness \(clock(line.defaultTime))"
    }

    private func moonText(_ m: MapMoon) -> String {
        let lit = "Moon \(Int((m.illuminated * 100).rounded()))% lit"
        guard m.horizontal.alt > -m.radius else { return lit + ", below the horizon" }
        return lit + ", \(Int(m.horizontal.alt.rounded()))° up in the \(Compass.point(azimuth: m.horizontal.az).lowercased())"
    }
}

/// The scrubber's track: tonight's light as bands, the map's time as a bright line, the real time (when the map is
/// not showing it) as a small mark.
private struct TimeTrack: View {
    let line: MapTimeline
    let date: Date
    let now: Date?
    let zone: TimeZone
    let pick: @MainActor (Date) -> Void

    var body: some View {
        GeometryReader { proxy in
            let w = proxy.size.width, h = proxy.size.height
            Canvas { ctx, size in
                let track = CGRect(x: 0, y: 6, width: size.width, height: size.height - 12)
                ctx.clip(to: Path(roundedRect: track, cornerRadius: 5))
                for band in line.bands {
                    let x0 = line.fraction(of: band.start) * size.width, x1 = line.fraction(of: band.end) * size.width
                    ctx.fill(Path(CGRect(x: x0, y: track.minY, width: x1 - x0, height: track.height)),
                             with: .color(Self.colour(band.light)))
                }
                if let now, line.range.contains(now) {
                    let x = line.fraction(of: now) * size.width
                    ctx.fill(Path(CGRect(x: x - 1, y: track.minY, width: 2, height: track.height)),
                             with: .color(.white.opacity(0.55)))
                }
            }
            let x = line.fraction(of: date) * w
            RoundedRectangle(cornerRadius: 2)
                .fill(Color(red: 1.0, green: 0.84, blue: 0.47))
                .frame(width: 4, height: h)
                .shadow(color: .black.opacity(0.6), radius: 1.5)
                .position(x: x, y: h / 2)
                .allowsHitTesting(false)
            Color.clear
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0).onChanged { g in
                    let t = line.time(at: Double(g.location.x / max(w, 1)))
                    if abs(t.timeIntervalSince(date)) >= 1 { pick(t) }
                })
        }
        .accessibilityElement()
        .accessibilityLabel("Map time")
        .accessibilityValue(date.formatted(Date.FormatStyle(date: .omitted, time: .shortened, timeZone: zone)))
        .accessibilityAdjustableAction { direction in
            let step = direction == .increment ? MapTimeline.stepMinutes : -MapTimeline.stepMinutes
            pick(line.stepped(date, minutes: step))
        }
    }

    static func colour(_ light: SkyLight) -> Color {
        switch light {
        case .day: Color(red: 0.45, green: 0.62, blue: 0.85)
        case .twilight: Color(red: 0.2, green: 0.3, blue: 0.55)
        case .astronomicalTwilight: Color(red: 0.1, green: 0.13, blue: 0.3)
        case .dark: Color(red: 0.03, green: 0.03, blue: 0.07)
        }
    }
}

/// Text first, icon after (the forward step).
private struct TrailingIconLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 4) {
            configuration.title
            configuration.icon
        }
    }
}
