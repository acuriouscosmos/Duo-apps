import Charts
import SwiftUI

/// One chart style for the whole app (aesthetics audit E2): the same series colours, the same axis text and grid
/// weight, the two heights in `Theme.Chart`, and a swatch key instead of a sentence that explains the colours.
extension Theme {
    /// What each mark means, wherever it is drawn. Lines that are not a verdict carry no verdict colour.
    enum Series {
        /// The target's own line or bar.
        static let target = Color(white: 0.95)
        /// The horizon profile.
        static let horizon = Color(white: 0.45)
        /// The Moon, always dashed.
        static let moon = Color(white: 0.72)
        /// Dark time with the Moon up, in the calendar of coming nights.
        /// Opaque, like `darkHours`, so the key's swatch is exactly the colour of the bars.
        static let moonUp = Color(white: 0.42)
        /// Dark time in the same calendar.
        static let darkHours = Color(white: 0.23)
        /// Dark time: the wash behind the dark window, and the season's dark hours with the target up.
        static let night = Color.indigo
        static let nightWash = Color.indigo.opacity(0.18)
        /// Cloud where it is not coloured by hour class.
        static let cloud = Color.gray
        /// A plan block that is already behind you.
        static let done = Color(white: 0.4)
        /// A reference line (now, the two-hour line).
        static let rule = Color.white.opacity(0.6)

        static let line = StrokeStyle(lineWidth: 2)
        static let thinLine = StrokeStyle(lineWidth: 1.2)
        static let moonLine = StrokeStyle(lineWidth: 1.5, dash: [4, 3])
        static let ruleLine = StrokeStyle(lineWidth: 1, dash: [2, 2])
        static let grid = StrokeStyle(lineWidth: 0.5)
    }
}

extension View {
    /// Night charts: an hour label every two hours in the site's time (not the phone's), value labels on the given
    /// lines, a thin grid, axis text in the axis role.
    func nightAxes(values: [Int], timeZone: TimeZone) -> some View {
        let calendar: Calendar = {
            var c = Calendar(identifier: .gregorian)
            c.timeZone = timeZone
            return c
        }()
        let hour = Date.FormatStyle(timeZone: timeZone).hour()
        return self
            .chartXAxis {
                AxisMarks(values: .stride(by: .hour, count: 2, calendar: calendar)) { _ in
                    AxisGridLine(stroke: Theme.Series.grid)
                    AxisValueLabel(format: hour, centered: false).font(.axis)
                }
            }
            .chartYAxis {
                AxisMarks(values: values) { _ in
                    AxisGridLine(stroke: Theme.Series.grid)
                    AxisValueLabel().font(.axis)
                }
            }
            .chartLegend(.hidden)
            .environment(\.timeZone, timeZone)
    }
}

/// One entry of a chart key: a swatch drawn the way the mark is drawn, and what it is.
nonisolated struct ChartKeyItem: Identifiable {
    enum Swatch {
        case line(Color)
        case dashed(Color)
        case bar(Color)
        /// Several colours side by side (Good, Fair, Bad).
        case bars([Color])
        case wash(Color)
    }

    let swatch: Swatch
    let label: String
    var id: String { label }

    init(_ swatch: Swatch, _ label: String) {
        self.swatch = swatch
        self.label = label
    }
}

/// The key under a chart: swatches with two or three words each, on one line when they fit and two when not.
struct ChartKey: View {
    let items: [ChartKeyItem]

    var body: some View {
        ViewThatFits(in: .horizontal) {
            row(items)
            VStack(alignment: .leading, spacing: Theme.Space.tight) {
                row(Array(items.prefix((items.count + 1) / 2)))
                row(Array(items.dropFirst((items.count + 1) / 2)))
            }
            VStack(alignment: .leading, spacing: Theme.Space.tight) {
                ForEach(items) { item in row([item]) }
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func row(_ items: [ChartKeyItem]) -> some View {
        HStack(spacing: Theme.Space.medium) {
            ForEach(items) { item in
                HStack(spacing: Theme.Space.tight) {
                    swatch(item.swatch)
                    Text(item.label).font(.axis).foregroundStyle(.secondary).lineLimit(1).fixedSize()
                }
            }
        }
    }

    @ViewBuilder
    private func swatch(_ s: ChartKeyItem.Swatch) -> some View {
        switch s {
        case .line(let c):
            Capsule().fill(c).frame(width: 14, height: 2)
        case .dashed(let c):
            HStack(spacing: 2) {
                ForEach(0..<3, id: \.self) { _ in Capsule().fill(c).frame(width: 4, height: 2) }
            }
        case .bar(let c):
            RoundedRectangle(cornerRadius: 2).fill(c).frame(width: 10, height: 10)
        case .bars(let colours):
            HStack(spacing: 1) {
                ForEach(colours.indices, id: \.self) { i in
                    RoundedRectangle(cornerRadius: 1).fill(colours[i]).frame(width: 5, height: 10)
                }
            }
        case .wash(let c):
            RoundedRectangle(cornerRadius: 2).fill(c).frame(width: 14, height: 10)
                .overlay(RoundedRectangle(cornerRadius: 2).strokeBorder(Color.secondary.opacity(0.4), lineWidth: 0.5))
        }
    }
}
