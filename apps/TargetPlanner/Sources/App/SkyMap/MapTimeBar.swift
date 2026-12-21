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
            // Aesthetics audit C3: three rows in glass instead of six in flat blur. The time and how dark it is; the
            // track with a 15-minute step at each end; sunset, sunrise and the Moon in one line.
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline) {
                    Text(clock(date)).font(.headline.monospacedDigit())
                    Text(line.light(at: date).label).font(.subheadline).foregroundStyle(.secondary)
                        .lineLimit(1).minimumScaleFactor(0.8)
                    Spacer(minLength: 4)
                    // Only while the time has been moved, and one short word, so the row fits the outer display.
                    if map.scrubbedTime != nil {
                        Button(line.defaultTime == line.now ? "Now" : "Dusk") { map.scrub(to: nil) }
                            .font(.subheadline)
                            .fixedSize()
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .accessibilityLabel("Back to \(defaultLabel(line))")
                    }
                    Button {
                        map.showTimeBar = false
                    } label: {
                        Image(systemName: "xmark.circle.fill").font(.title3).foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Close the time scrubber")
                }
                HStack(spacing: 6) {
                    Button {
                        map.scrub(to: line.stepped(date, minutes: -MapTimeline.stepMinutes))
                    } label: {
                        Image(systemName: "chevron.left").frame(width: 30, height: 30).contentShape(Rectangle())
                    }
                    .disabled(date <= line.range.lowerBound)
                    .accessibilityLabel("15 minutes earlier")
                    TimeTrack(line: line, date: date, now: map.timeIsNow ? nil : Date.now,
                              zone: map.timeZone) { map.scrub(to: $0) }
                        .frame(height: 30)
                    Button {
                        map.scrub(to: line.stepped(date, minutes: MapTimeline.stepMinutes))
                    } label: {
                        Image(systemName: "chevron.right").frame(width: 30, height: 30).contentShape(Rectangle())
                    }
                    .disabled(date >= line.range.upperBound)
                    .accessibilityLabel("15 minutes later")
                }
                .buttonStyle(.plain)
                Text(footText(line))
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .frame(maxWidth: 520)
            .mapGlass(in: RoundedRectangle(cornerRadius: 24))
            // A light tick as the scrubbed time crosses each hour (aesthetics audit D1).
            .sensoryFeedback(.selection, trigger: Int((date.timeIntervalSince1970 / 3600).rounded(.down)))
        }
    }

    /// "Sunset 4:20 PM · Sunrise 7:10 AM · Moon 45% lit, 30° up in the east"
    private func footText(_ line: MapTimeline) -> String {
        var parts = ["Sunset \(clock(line.range.lowerBound))", "Sunrise \(clock(line.range.upperBound))"]
        if let moon = map.moon { parts.append(moonText(moon)) }
        return parts.joined(separator: " · ")
    }

    private func clock(_ d: Date) -> String {
        d.formatted(Date.FormatStyle(date: .omitted, time: .shortened, timeZone: map.timeZone))
    }

    /// "now", or "darkness at 5:58 PM" while the default is the coming dusk.
    private func defaultLabel(_ line: MapTimeline) -> String {
        line.defaultTime == line.now ? "now" : "darkness at \(clock(line.defaultTime))"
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
                .fill(Theme.accent)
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
