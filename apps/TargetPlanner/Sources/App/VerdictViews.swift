import Charts
import PlannerCore
import SwiftUI

extension VerdictLevel {
    var color: Color {
        switch self {
        case .go: .green
        case .marginal: .yellow
        case .noGo: .red
        }
    }
}

extension HourClass {
    var color: Color {
        switch self {
        case .good: .green
        case .fair: .yellow
        case .bad: .red
        }
    }
}

/// Tonight's go/no-go for the active rig: level, best window, good hours, dew and wind (spec, Tonight).
struct VerdictCard: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let fmt = model.formatter
        VStack(alignment: .leading, spacing: 8) {
            if let v = model.verdict {
                HStack(alignment: .firstTextBaseline) {
                    Text(v.level?.rawValue ?? "Astronomy only")
                        .font(.largeTitle.bold())
                        .foregroundStyle(v.level?.color ?? .secondary)
                    Spacer()
                    Text(model.rig.id).font(.subheadline).foregroundStyle(.secondary)
                }
                if let clear = VerdictText.clear(v.clear, time: fmt.time) {
                    Label(clear, systemImage: v.clear?.isEmpty == false ? "moon.stars" : "cloud.fill")
                        .font(.headline)
                        .foregroundStyle(v.clear?.isEmpty == false ? Color.green : .secondary)
                }
                if let w = v.bestWindow {
                    LabeledContent(v.level == nil ? "Moon down" : "Best window", value: fmt.window(w))
                }
                if v.level != nil {
                    LabeledContent("Good hours", value: Scorer.formatHours(v.goodHours))
                }
                if let fetched = v.forecastFetchedAt {
                    LabeledContent("Forecast", value: NightFormatter.age(from: fetched, to: .now))
                } else {
                    Text("No forecast for tonight yet; times are from astronomy only.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                if let rain = v.rain {
                    Label(VerdictText.rain(rain, time: fmt.time), systemImage: rain.kind?.contains("snow") == true ? "cloud.snow" : "cloud.rain")
                        .foregroundStyle(rain.level == .likely ? Color.red : .orange)
                }
                ForEach(Array(v.dew.enumerated()), id: \.offset) { _, alert in
                    Label(VerdictText.dew(alert, time: fmt.time), systemImage: alert.level == .frost ? "snowflake" : "drop")
                        .foregroundStyle(alert.level == .watch ? Color.primary : .orange)
                }
                if let wind = v.wind {
                    Label(VerdictText.wind(wind, time: fmt.time), systemImage: "wind")
                        .foregroundStyle(wind.level == .noGo ? .red : .orange)
                }
            } else {
                HStack {
                    ProgressView()
                    Text("Working out tonight's verdict…").foregroundStyle(.secondary)
                }
            }
        }
        .padding(.vertical, 4)
    }
}

/// Tonight's hours: cloud bars coloured by hour class, a class strip along the bottom (so clear hours show),
/// the Moon's altitude, and the dark window shaded.
struct ConditionsTimeline: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if let feed = model.feed, let v = feed.rig(model.settings.activeRigID)?.verdict {
            VStack(alignment: .leading, spacing: 6) {
                Chart {
                    if let s = feed.darkStart, let e = feed.darkEnd {
                        RectangleMark(xStart: .value("Dark from", s), xEnd: .value("Dark to", e),
                                      yStart: .value("Bottom", -12), yEnd: .value("Top", 100))
                            .foregroundStyle(.indigo.opacity(0.18))
                    }
                    ForEach(v.hours, id: \.start) { h in
                        RectangleMark(xStart: .value("Hour", h.start), xEnd: .value("Hour end", h.start.addingTimeInterval(3540)),
                                      yStart: .value("Strip bottom", -10), yEnd: .value("Strip top", -3))
                            .foregroundStyle(h.hourClass.color)
                        if let cloud = h.cloud {
                            RectangleMark(xStart: .value("Hour", h.start), xEnd: .value("Hour end", h.start.addingTimeInterval(3540)),
                                          yStart: .value("Cloud bottom", 0), yEnd: .value("Cloud", cloud))
                                .foregroundStyle(h.hourClass.color.opacity(0.55))
                        }
                    }
                    ForEach(feed.moonCurve, id: \.date) { p in
                        LineMark(x: .value("Time", p.date), y: .value("Moon altitude", max(p.value, -12)))
                            .foregroundStyle(.gray)
                            .lineStyle(StrokeStyle(lineWidth: 2, dash: [4, 3]))
                    }
                }
                .chartYScale(domain: -12...100)
                .chartYAxis {
                    AxisMarks(values: [0, 50, 100]) { AxisGridLine(); AxisValueLabel() }
                }
                .chartXAxis {
                    AxisMarks(values: .stride(by: .hour, count: 2)) { _ in
                        AxisGridLine()
                        AxisValueLabel(format: .dateTime.hour(), centered: false)
                    }
                }
                .environment(\.timeZone, model.timeZone)
                .frame(height: 170)
                Text("Bars: cloud in percent, coloured Good, Fair or Bad; the strip below shows each hour's class. Dashed line: Moon altitude in degrees. Shaded: dark window.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            .padding(.vertical, 4)
        } else if model.feed != nil {
            Text("No conditions yet.").foregroundStyle(.secondary)
        }
    }
}
