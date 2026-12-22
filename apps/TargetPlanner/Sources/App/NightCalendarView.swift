import PlannerCore
import SwiftUI

/// One column of the calendar: a night from dusk to dawn, in hours after local noon.
nonisolated struct CalendarNight: Identifiable {
    struct Block {
        let hours: Range<Double>
        let color: Color
    }

    let id: Int
    /// Local noon of the date whose evening starts the night.
    let noon: Date
    let dark: Range<Double>?
    let moonUp: [Range<Double>]
    let blocks: [Block]

    init(id: Int, night: SeasonSky.Night, blocks: [Block]) {
        self.id = id
        noon = night.noon
        dark = night.darkHours > 0 ? night.hoursAfterNoon(step: 0)..<night.hoursAfterNoon(step: night.moonUp.count) : nil
        moonUp = SeasonSky.runs(night.moonUp).map { night.hoursAfterNoon(step: $0.lowerBound)..<night.hoursAfterNoon(step: $0.upperBound) }
        self.blocks = blocks
    }

    /// Blocks of one colour from a night's steps.
    static func blocks(_ steps: [Bool], night: SeasonSky.Night, color: Color) -> [Block] {
        SeasonSky.runs(steps).map {
            Block(hours: night.hoursAfterNoon(step: $0.lowerBound)..<night.hoursAfterNoon(step: $0.upperBound), color: color)
        }
    }
}

/// Coming nights side by side (run planner): one column per night, dusk at the top and dawn at the bottom, the
/// dark window in grey, lighter while the Moon is up, coloured blocks on top. Tapping picks the nearest night.
struct NightCalendar: View {
    @Environment(AppModel.self) private var model
    let nights: [CalendarNight]
    @Binding var selected: Int
    var height = Theme.Chart.full

    private static let gutter: CGFloat = 38
    private static let labelHeight: CGFloat = 16

    var body: some View {
        // Worked out here rather than inside the drawing closure.
        let first = nights.compactMap(\.dark?.lowerBound).min() ?? 6, last = nights.compactMap(\.dark?.upperBound).max() ?? 18
        let marks = Self.hourMarks(from: first, to: last)
        let dates: [(index: Int, text: String)] = stride(from: 0, to: nights.count, by: nights.count > 40 ? 14 : 7)
            .map { ($0, model.day(nights[$0].noon)) }
        Canvas { ctx, size in
            guard !nights.isEmpty, last > first else { return }
            let plot = CGRect(x: Self.gutter, y: 0, width: size.width - Self.gutter, height: size.height - Self.labelHeight)
            let w = plot.width / CGFloat(nights.count)
            func y(_ hour: Double) -> CGFloat { plot.minY + CGFloat((hour - first) / (last - first)) * plot.height }
            func column(_ k: Int, _ r: Range<Double>, inset: CGFloat) -> Path {
                Path(CGRect(x: plot.minX + CGFloat(k) * w + inset, y: y(r.lowerBound), width: max(w - 2 * inset, 1),
                            height: y(r.upperBound) - y(r.lowerBound)))
            }
            for (k, n) in nights.enumerated() {
                if let dark = n.dark { ctx.fill(column(k, dark, inset: 0.5), with: .color(Theme.Series.cloud.opacity(0.15))) }
                for r in n.moonUp { ctx.fill(column(k, r, inset: 0.5), with: .color(Theme.Series.moonUp)) }
                for b in n.blocks { ctx.fill(column(k, b.hours, inset: 0.5), with: .color(b.color)) }
            }
            for (hour, text) in marks {
                var line = Path()
                line.move(to: CGPoint(x: plot.minX, y: y(hour)))
                line.addLine(to: CGPoint(x: plot.maxX, y: y(hour)))
                ctx.stroke(line, with: .color(.secondary.opacity(0.35)), style: Theme.Series.grid)
                ctx.draw(Text(text).font(.axis).foregroundColor(.secondary), at: CGPoint(x: plot.minX - 4, y: y(hour)), anchor: .trailing)
            }
            for d in dates {
                let x = plot.minX + CGFloat(d.index) * w
                guard x + 34 < size.width else { continue }
                ctx.draw(Text(d.text).font(.axis).foregroundColor(.secondary), at: CGPoint(x: x, y: plot.maxY + 2), anchor: .topLeading)
            }
            if nights.indices.contains(selected) {
                let frame = CGRect(x: plot.minX + CGFloat(selected) * w, y: plot.minY, width: w, height: plot.height).insetBy(dx: -0.5, dy: 0.75)
                ctx.stroke(Path(roundedRect: frame, cornerRadius: 2), with: .color(.white), lineWidth: 1.5)
            }
        }
        .frame(height: height)
        .contentShape(Rectangle())
        .overlay {
            GeometryReader { geo in
                Color.clear.contentShape(Rectangle()).onTapGesture { p in
                    let w = (geo.size.width - Self.gutter) / CGFloat(max(nights.count, 1))
                    guard w > 0, !nights.isEmpty else { return }
                    selected = min(max(Int((p.x - Self.gutter) / w), 0), nights.count - 1)
                }
            }
        }
        .sensoryFeedback(.selection, trigger: selected)
        .accessibilityElement()
        .accessibilityLabel("Calendar of the next \(nights.count) nights")
        .accessibilityValue(nights.indices.contains(selected) ? model.day(nights[selected].noon, format: "EEEE d MMMM") : "")
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: selected = min(selected + 1, nights.count - 1)
            case .decrement: selected = max(selected - 1, 0)
            @unknown default: break
            }
        }
    }

    /// Every third hour inside the axis, named: "6 PM", "9 PM", "12 AM".
    private static func hourMarks(from first: Double, to last: Double) -> [(hour: Double, text: String)] {
        stride(from: 0.0, through: 24, by: 3).filter { $0 > first + 0.3 && $0 < last - 0.3 }.map { h in
            let clock = (12 + Int(h)) % 24
            return (h, "\((clock + 11) % 12 + 1) \(clock < 12 ? "AM" : "PM")")
        }
    }
}

/// The picked night's name with a step to either side: a column is too thin to hit exactly.
struct CalendarNightPicker: View {
    @Environment(AppModel.self) private var model
    let nights: [CalendarNight]
    /// After the date: "Moon 34% lit".
    let detail: String
    @Binding var selected: Int

    var body: some View {
        HStack(spacing: Theme.Space.small) {
            arrow("chevron.left", "Night before", by: -1)
            VStack(spacing: 2) {
                Text(nights.indices.contains(selected) ? model.day(nights[selected].noon, format: "EEE d MMM") : "").font(.value)
                Text(detail).font(.note).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity)
            arrow("chevron.right", "Night after", by: 1)
        }
    }

    private func arrow(_ symbol: String, _ label: String, by step: Int) -> some View {
        Button { selected += step } label: {
            Image(systemName: symbol).frame(width: 44, height: 44).contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .buttonRepeatBehavior(.enabled)
        .disabled(!nights.indices.contains(selected + step))
        .accessibilityLabel(label)
    }
}
