import Charts
import PlannerCore
import SwiftUI

extension VerdictLevel {
    var color: Color {
        switch self {
        case .go: Theme.good
        case .marginal: Theme.marginal
        case .noGo: Theme.poor
        }
    }
}

extension HourClass {
    var color: Color {
        switch self {
        case .good: Theme.good
        case .fair: Theme.marginal
        case .bad: Theme.poor
        }
    }
}

/// Tonight's go/no-go for the active rig: level, best window, good hours, dew and wind (spec, Tonight).
struct VerdictCard: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        // No wrapper around the card: it sets its own row insets and background.
        if let v = model.verdict {
            VerdictCardContent(v: v, rigID: model.rig.id)
        } else {
            HStack {
                ProgressView()
                Text("Working out tonight's verdict…").foregroundStyle(.secondary)
            }
            .padding(.vertical, 4)
        }
    }
}

/// Tonight's verdict as a card (aesthetics audit E1; also drawn on a sample night for the package 8 screenshot
/// scene): the word large on a soft wash of its colour, when it is clear, the Moon's phase, three tiles for cloud,
/// seeing and wind, and warnings as chips. Only the verdict word and the wash carry colour.
struct VerdictCardContent: View {
    @Environment(AppModel.self) private var model
    let v: NightVerdict
    let rigID: String

    var body: some View {
        let fmt = model.formatter
        let colour = v.level?.color ?? Color.secondary
        VStack(alignment: .leading, spacing: Theme.Space.medium) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: Theme.Space.tight) {
                    Text(v.level?.rawValue ?? "Astronomy only")
                        .font(.largeTitle.bold())
                        .foregroundStyle(colour)
                    if let clear = VerdictText.clear(v.clear, time: fmt.time) {
                        Text(clear).font(.headline)
                    }
                }
                Spacer(minLength: Theme.Space.small)
                MoonBadge()
            }
            if let tiles {
                HStack(spacing: Theme.Space.small) {
                    tile("Cloud", tiles.cloudText, "cloud")
                    tile("Seeing", tiles.seeingText, "sparkles")
                    tile("Wind", tiles.windText, "wind")
                }
            }
            Text(facts(fmt)).font(.label).foregroundStyle(.secondary)
            let notes = warnings(fmt)
            if !notes.isEmpty {
                VStack(alignment: .leading, spacing: Theme.Space.tight) {
                    ForEach(notes, id: \.text) { w in
                        Label(w.text, systemImage: w.symbol)
                            .font(.label)
                            .padding(.horizontal, Theme.Space.small)
                            .padding(.vertical, Theme.Space.tight)
                            .background(Color(.tertiarySystemFill), in: RoundedRectangle(cornerRadius: Theme.Corner.chip))
                    }
                }
            }
        }
        .padding(Theme.Space.large)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(colour.opacity(v.level == nil ? 0.08 : 0.16), in: RoundedRectangle(cornerRadius: Theme.Corner.card))
        .listRowInsets(EdgeInsets())
        .listRowBackground(Color.clear)
    }

    /// Cloud, seeing and wind over tonight's dark hours, when the forecast reaches them.
    private var tiles: NightTiles? {
        guard v.level != nil, let forecast = model.forecastEntry?.forecast, let start = model.feed?.darkStart,
              let end = model.feed?.darkEnd else { return nil }
        let t = NightTiles.make(forecast: forecast, dark: TimeWindow(start: start, end: end))
        return t.hours > 0 ? t : nil
    }

    private func tile(_ label: String, _ value: String?, _ symbol: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Label(label, systemImage: symbol).font(.note).foregroundStyle(.secondary)
            Text(value ?? "No value").font(.value).lineLimit(2).minimumScaleFactor(0.8)
        }
        .padding(Theme.Space.small)
        .frame(maxWidth: .infinity, minHeight: 54, alignment: .topLeading)
        .background(Color(.tertiarySystemFill), in: RoundedRectangle(cornerRadius: Theme.Corner.chip))
        .accessibilityElement(children: .combine)
    }

    /// "Best window 9:10 PM to 3:40 AM · 5.5 good hours · forecast 40 minutes old"
    private func facts(_ fmt: NightFormatter) -> String {
        var parts: [String] = []
        if let w = v.bestWindow { parts.append((v.level == nil ? "Moon down " : "Best window ") + fmt.window(w)) }
        if v.level != nil { parts.append("\(Scorer.formatHours(v.goodHours)) good") }
        if let fetched = v.forecastFetchedAt {
            parts.append("forecast \(NightFormatter.age(from: fetched, to: .now))")
        } else {
            parts.append("no forecast for tonight yet, times are from astronomy only")
        }
        let line = parts.joined(separator: " · ")
        return line.prefix(1).uppercased() + line.dropFirst()
    }

    private struct Warning {
        let text: String
        let symbol: String
    }

    /// What needs a look tonight, in the order it matters: rain, wind, fog, dew, a second opinion that disagrees.
    private func warnings(_ fmt: NightFormatter) -> [Warning] {
        var out: [Warning] = []
        if let rain = v.rain {
            out.append(Warning(text: VerdictText.rain(rain, time: fmt.time),
                               symbol: rain.kind?.contains("snow") == true ? "cloud.snow" : "cloud.rain"))
        }
        if let wind = v.wind { out.append(Warning(text: VerdictText.wind(wind, time: fmt.time), symbol: "wind")) }
        if let fog = v.fog { out.append(Warning(text: VerdictText.fog(fog, time: fmt.time), symbol: "cloud.fog")) }
        for alert in v.dew {
            out.append(Warning(text: VerdictText.dew(alert, time: fmt.time), symbol: alert.level == .frost ? "snowflake" : "drop"))
        }
        // Audit F11: the National Weather Service's sky cover as a second opinion.
        if let a = v.agreement {
            out.append(Warning(text: VerdictText.agreement(a), symbol: a.agree ? "checkmark.circle" : "exclamationmark.triangle"))
        }
        return out
    }
}

/// Tonight's Moon as its phase glyph with the lit share under it.
struct MoonBadge: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let phase = MoonPhaseName(at: .now)
        VStack(spacing: 2) {
            Image(systemName: phase.symbol).font(.title).symbolRenderingMode(.hierarchical)
            if let lit = model.moonIllumination {
                Text("\(Int((lit * 100).rounded()))% lit").font(.note).foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Moon: \(phase.words)" + (model.moonIllumination.map { ", \(Int(($0 * 100).rounded())) percent lit" } ?? ""))
    }
}

/// The night from sunset to sunrise as one strip (aesthetics audit E1, replacing eight rows of times): twilight at
/// the ends, the dark window between, and a pale line along the top while the Moon is up.
struct DarknessStrip: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if let n = model.night, let sunset = n.sunset, let sunrise = n.sunrise, sunrise > sunset {
            let nautical = model.settings.darknessLimit == .nautical
            let dusk = nautical ? n.nauticalDusk : n.astronomicalDusk
            let dawn = nautical ? n.nauticalDawn : n.astronomicalDawn
            let span = sunrise.timeIntervalSince(sunset)
            let moonUp = model.moonNight?.upWindows(sunset: sunset, sunrise: sunrise) ?? []
            VStack(alignment: .leading, spacing: Theme.Space.small) {
                GeometryReader { geo in
                    let x = { (d: Date) -> CGFloat in geo.size.width * CGFloat(min(max(d.timeIntervalSince(sunset) / span, 0), 1)) }
                    ZStack(alignment: .topLeading) {
                        Rectangle().fill(Color(red: 0.2, green: 0.3, blue: 0.55))
                        if let dusk, let dawn, dawn > dusk {
                            Rectangle().fill(Color(red: 0.03, green: 0.03, blue: 0.07))
                                .frame(width: x(dawn) - x(dusk))
                                .offset(x: x(dusk))
                        }
                        ForEach(moonUp, id: \.start) { w in
                            Rectangle().fill(Color(white: 0.88))
                                .frame(width: max(x(w.end) - x(w.start), 2), height: 4)
                                .offset(x: x(w.start))
                        }
                    }
                    .clipShape(Capsule())
                    .overlay(Capsule().strokeBorder(Color.secondary.opacity(0.4)))
                }
                .frame(height: 18)
                .accessibilityHidden(true)
                HStack(alignment: .top) {
                    mark("Sunset", sunset, .leading)
                    Spacer()
                    mark(nautical ? "Nautical dusk" : "Dark from", dusk, .center)
                    Spacer()
                    mark(nautical ? "Nautical dawn" : "Dark until", dawn, .center)
                    Spacer()
                    mark("Sunrise", sunrise, .trailing)
                }
            }
            .padding(.vertical, Theme.Space.tight)
        }
    }

    private func mark(_ label: String, _ date: Date?, _ alignment: HorizontalAlignment) -> some View {
        VStack(alignment: alignment, spacing: 0) {
            Text(model.time(date)).font(.value)
            Text(label).font(.axis).foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
    }
}

extension NightVerdict {
    /// A mixed evening for the screenshot scene: GO on Astrospheric, the Weather Service cloudier, fog late, gusts.
    static func package8Sample(now: Date = .now) -> NightVerdict {
        let dusk = now.addingTimeInterval(3600)
        var v = NightVerdict(level: .go, bestWindow: TimeWindow(start: dusk, end: dusk.addingTimeInterval(5 * 3600)),
                             goodHours: 5, dew: [], wind: WindAlert(level: .caution, from: dusk.addingTimeInterval(2 * 3600),
                                                                    speed: 3, direction: 292.5, gust: 13.4),
                             forecastFetchedAt: now.addingTimeInterval(-1800), hours: [],
                             clear: [ClearSpell(window: TimeWindow(start: dusk, end: dusk.addingTimeInterval(5 * 3600)),
                                                fromDark: true, untilDawn: false)])
        v.agreement = ForecastAgreement(agree: false, astrospheric: 8, weatherService: 62, hours: 9, astrosphericClear: 9,
                                        weatherServiceClear: 2)
        v.fog = FogAlert(from: dusk.addingTimeInterval(7 * 3600), until: nil, words: "patchy fog")
        return v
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
                .frame(height: Theme.Chart.full)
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
