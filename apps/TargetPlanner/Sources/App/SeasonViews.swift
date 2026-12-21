import PlannerCore
import SwiftUI

/// Target page "Season" (audit F2, package 6): dark hours above your horizon on each night of the coming year, with
/// the Moon, the best weeks and the night it drops below two such hours.
struct SeasonSection: View {
    @Environment(AppModel.self) private var model
    let target: Target
    @State private var season: Season?

    var body: some View {
        Section {
            if let s = season {
                SeasonStrip(season: s)
                    .accessibilityElement()
                    .accessibilityLabel(statusText(s))
                ChartKey(items: [ChartKeyItem(.bar(Theme.Series.night), "Up, Moon down"),
                                 ChartKeyItem(.bar(Theme.Series.night.opacity(0.35)), "Up, Moon up"),
                                 ChartKeyItem(.bar(Theme.Series.cloud.opacity(0.3)), "Dark hours"),
                                 ChartKeyItem(.bar(Theme.good), "Best weeks"),
                                 ChartKeyItem(.dashed(Theme.Series.rule), "Two hours")])
                Text(statusText(s)).font(.callout)
                if !s.bestWeeks.isEmpty {
                    Text("Best weeks (most moonless dark hours): " + s.bestWeeks.map { weekText($0, in: s) }.joined(separator: "; "))
                        .font(.caption).foregroundStyle(.secondary)
                }
            } else {
                ProgressView("Working out the year…")
            }
        } header: {
            Text("Season from your site")
        } footer: {
            Text("Each bar is one night of the coming year: hours in \(model.settings.darknessLimit == .nautical ? "nautical" : "astronomical") darkness with the target above your horizon. Clouds are not included.")
        }
        .task(id: target.id + " " + model.seasonKey) {
            season = nil
            season = await model.season(for: target)
        }
    }

    private func statusText(_ s: Season) -> String {
        let first = s.nights.first?.night ?? .now
        func nightsFrom(_ d: Date) -> Int { Int((d.timeIntervalSince(first) / 86_400).rounded()) }
        switch s.status {
        case .allYear:
            return "In season all year: two or more dark hours above your horizon every night."
        case .never:
            return "Never two dark hours above your horizon in the coming year."
        case .inSeason(let end):
            return "In season now. Drops below two dark hours on \(model.day(end, format: "EEE d MMM")), in \(nightsFrom(end)) nights."
        case .later(let start, let end):
            return "Out of season now. Back from \(model.day(start, format: "EEE d MMM"))"
                + (end.map { " until \(model.day($0, format: "d MMM"))" } ?? "") + "."
        }
    }

    /// "4–10 Jan, 31 moonless hours"
    private func weekText(_ r: Range<Int>, in s: Season) -> String {
        let a = s.nights[r.lowerBound].night, b = s.nights[r.upperBound - 1].night
        let sameMonth = model.day(a, format: "MMM") == model.day(b, format: "MMM")
        let span = sameMonth ? "\(model.day(a, format: "d"))–\(model.day(b, format: "d MMM"))"
            : "\(model.day(a))–\(model.day(b))"
        return span + String(format: ", %.0f moonless hours", s.moonlessHours(r))
    }
}

/// One thin bar per night: the dark window in grey, hours up with the Moon down (solid) and up (light), the best
/// weeks shaded, the two-hour line dashed, and month names along the bottom.
struct SeasonStrip: View {
    @Environment(AppModel.self) private var model
    let season: Season

    var body: some View {
        // Month names at each month's first night, worked out here rather than inside the drawing closure.
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = model.timeZone
        let months: [(index: Int, name: String)] = season.nights.enumerated().compactMap { k, n in
            cal.component(.day, from: n.night) == 1 ? (k, model.day(n.night, format: "MMM")) : nil
        }
        return Canvas { ctx, size in
            let nights = season.nights
            guard !nights.isEmpty else { return }
            let labelHeight: CGFloat = 14, band: CGFloat = 5
            let h = size.height - labelHeight - band
            let top = max(nights.map(\.darkHours).max() ?? 1, SeasonSky.usableHours + 1)
            let w = size.width / CGFloat(nights.count)
            func y(_ hours: Double) -> CGFloat { h - CGFloat(hours / top) * h }

            // Best weeks: a green band under the bars (shading behind them was hidden where the bars are tall).
            for r in season.bestWeeks {
                let rect = CGRect(x: CGFloat(r.lowerBound) * w, y: h + 1, width: max(CGFloat(r.count) * w, 3), height: band - 1)
                ctx.fill(Path(rect), with: .color(Theme.good))
            }
            for (k, n) in nights.enumerated() {
                let x = CGFloat(k) * w
                ctx.fill(Path(CGRect(x: x, y: y(n.darkHours), width: w, height: h - y(n.darkHours))),
                         with: .color(Theme.Series.cloud.opacity(0.15)))
                if n.upHours > 0 {
                    let moonUp = n.upHours - n.moonlessHours
                    ctx.fill(Path(CGRect(x: x, y: y(n.moonlessHours), width: w, height: h - y(n.moonlessHours))),
                             with: .color(Theme.Series.night))
                    if moonUp > 0 {
                        ctx.fill(Path(CGRect(x: x, y: y(n.upHours), width: w, height: y(n.moonlessHours) - y(n.upHours))),
                                 with: .color(Theme.Series.night.opacity(0.35)))
                    }
                }
            }
            var line = Path()
            line.move(to: CGPoint(x: 0, y: y(SeasonSky.usableHours)))
            line.addLine(to: CGPoint(x: size.width, y: y(SeasonSky.usableHours)))
            ctx.stroke(line, with: .color(Theme.Series.rule), style: Theme.Series.ruleLine)

            var lastX: CGFloat = -100
            for m in months {
                let x = CGFloat(m.index) * w
                var tick = Path()
                tick.move(to: CGPoint(x: x, y: h + band))
                tick.addLine(to: CGPoint(x: x, y: h + band + 3))
                ctx.stroke(tick, with: .color(.secondary), lineWidth: 1)
                // Every month when there is room; never a name cut off at the right edge.
                guard x - lastX > 20, x + 20 < size.width else { continue }
                ctx.draw(Text(m.name).font(.axis).foregroundColor(.secondary),
                         at: CGPoint(x: x + 2, y: h + band + 2), anchor: .topLeading)
                lastX = x
            }
        }
        .frame(height: Theme.Chart.strip)
    }
}
