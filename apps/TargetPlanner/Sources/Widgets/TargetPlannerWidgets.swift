import AppIntents
import Charts
import PlannerCore
import SwiftUI
import WidgetKit

@main
struct TargetPlannerWidgets: WidgetBundle {
    var body: some Widget {
        TonightWidget()
    }
}

// MARK: Configuration

/// Which rig a widget follows (spec: widgets are configurable per rig).
enum RigOption: String, AppEnum {
    case active, fra400 = "FRA400", rc6 = "RC6"

    static var typeDisplayRepresentation: TypeDisplayRepresentation { "Rig" }
    static var caseDisplayRepresentations: [RigOption: DisplayRepresentation] {
        [.active: "Active rig", .fra400: "FRA400", .rc6: "RC6"]
    }

    var rigID: String? { self == .active ? nil : rawValue }
}

struct RigIntent: WidgetConfigurationIntent {
    static var title: LocalizedStringResource { "Rig" }
    static var description: IntentDescription { "Choose which rig's verdict and targets to show." }

    @Parameter(title: "Rig", default: .active)
    var rig: RigOption

    init() {}
}

// MARK: Timeline

struct TonightEntry: TimelineEntry {
    let date: Date
    let feed: WidgetFeed?
    let rigID: String?
    /// False when the shared keychain group is missing (unsigned build).
    let storeFound: Bool
}

/// Reads the feed the app last wrote. The widget never calls the network: it shows the app's last
/// result, so it keeps working in airplane mode.
struct TonightProvider: AppIntentTimelineProvider {
    func placeholder(in context: Context) -> TonightEntry {
        TonightEntry(date: .now, feed: .sample(), rigID: nil, storeFound: true)
    }

    func snapshot(for configuration: RigIntent, in context: Context) async -> TonightEntry {
        let (feed, found) = Self.read()
        if context.isPreview && feed == nil {
            return TonightEntry(date: .now, feed: .sample(), rigID: nil, storeFound: true)
        }
        let now = Date.now
        return TonightEntry(date: now, feed: feed?.night(at: now), rigID: configuration.rig.rigID, storeFound: found)
    }

    func timeline(for configuration: RigIntent, in context: Context) async -> Timeline<TonightEntry> {
        let (feed, found) = Self.read()
        let now = Date.now
        let dates = feed?.entryDates(from: now) ?? [now]
        // When a night's dark window ends, the entries move on to the next night the app wrote (feed.nextNights).
        let entries = dates.map { TonightEntry(date: $0, feed: feed?.night(at: $0), rigID: configuration.rig.rigID,
                                               storeFound: found) }
        return Timeline(entries: entries, policy: .atEnd)
    }

    static func read() -> (WidgetFeed?, Bool) {
        guard let store = SharedFeedStore.sharedKeychain() else { return (nil, false) }
        return ((try? store.read(WidgetFeed.self, from: WidgetFeed.key)) ?? nil, true)
    }
}

// MARK: Widget

struct TonightWidget: Widget {
    var body: some WidgetConfiguration {
        AppIntentConfiguration(kind: "Tonight", intent: RigIntent.self, provider: TonightProvider()) { entry in
            TonightWidgetView(entry: entry)
        }
        .configurationDisplayName("Tonight")
        .description("Go or no-go, best window, cloud, Moon and your plan with hours per filter. Updated when the app refreshes.")
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge,
                            .accessoryRectangular, .accessoryCircular, .accessoryInline])
    }
}

/// What every family needs from the entry, worked out once.
struct WidgetState {
    let entry: TonightEntry
    /// The Home Screen is tinted or clear: the system removes the background and draws everything in one colour, keeping
    /// only opacity. What colour says elsewhere (hour class, plan block, verdict) is said with opacity here.
    let oneColor: Bool
    let feed: WidgetFeed?
    let rig: WidgetFeed.RigFeed?
    let fmt: NightFormatter

    init(_ entry: TonightEntry, oneColor: Bool = false) {
        self.entry = entry
        self.oneColor = oneColor
        feed = entry.feed
        rig = entry.feed?.rig(entry.rigID)
        fmt = NightFormatter(timeZone: entry.feed.flatMap { TimeZone(identifier: $0.timeZoneID) } ?? .current)
    }

    var verdict: NightVerdict? { rig?.verdict }
    /// The feed's night has ended (its dark window ended): the app hasn't run since.
    var nightOver: Bool {
        guard let end = feed?.end else { return false }
        return entry.date >= end
    }
    var problem: String? {
        if !entry.storeFound { return "Shared data unavailable" }
        if feed == nil { return "Open Target Planner once" }
        if nightOver { return "Open Target Planner for tonight" }
        return nil
    }
    var levelText: String { verdict?.level?.rawValue ?? "No forecast" }
    var color: Color {
        if oneColor { return .white }
        return switch verdict?.level {
        case .go: .green
        case .marginal: .yellow
        case .noGo: .red
        case nil: .gray
        }
    }
    var windowText: String? { verdict?.bestWindow.map(fmt.window) }
    /// "Clear from 11:00 PM" and the like (VerdictText.clear); nil without a forecast.
    var clearText: String? { VerdictText.clear(verdict?.clear, time: fmt.time) }
    var hasClearSpell: Bool { verdict?.clear?.isEmpty == false }
    var clearColor: Color { hasClearSpell ? (oneColor ? .white : .green) : .white.opacity(0.7) }
    /// Facts beside the plan (Moon, warnings, forecast age): stepped back in one colour, so the verdict and the plan lead.
    var sideText: Color { .white.opacity(oneColor ? 0.75 : 1) }
    /// Hours per filter: full strength in one colour, where they are the plan's progress.
    var progressText: Color { .white.opacity(oneColor ? 1 : 0.85) }
    var moonText: String { "Moon \(Int(((feed?.moonIllumination ?? 0) * 100).rounded()))%" }
    var ageText: String? { verdict?.forecastFetchedAt.map { "Forecast " + NightFormatter.age(from: $0, to: entry.date) } }
    var top: [WidgetFeed.FeedTarget] { rig?.top ?? [] }

    /// Plan blocks tonight; empty without an active plan.
    var planBlocks: [WidgetFeed.FeedBlock] { feed?.planBlocks ?? [] }

    /// "Now: NGC 6888 with D1 until 11:40 PM" or "Next: … at 9:10 PM"; nil without a plan.
    var planNow: String? {
        guard let r = feed?.currentOrNextBlock(at: entry.date) else { return nil }
        let b = r.block
        if r.running, let e = b.end { return "Now \(b.name) with \(b.filter) until \(fmt.time(e))" }
        if let s = b.start { return "Next \(b.name) with \(b.filter) at \(fmt.time(s))" }
        return nil
    }

    /// Names for the Lock Screen: the plan's order; empty without a plan (Jake, 2026-12-16: no top targets).
    var lineup: [String] { planBlocks.map(\.name) }

    /// The plan's entries as written (all of them, with or without a block tonight).
    var planEntries: [WidgetFeed.FeedBlock] { feed?.plan ?? [] }

    /// "D1 3.5 of 6 hours · L-Quad 1 of 4 hours" for one entry.
    func filterLine(_ b: WidgetFeed.FeedBlock) -> String {
        if let f = b.filterHours, !f.isEmpty { return f.map(\.text).joined(separator: " · ") }
        return WidgetFeed.FilterHours(filter: b.filter, logged: b.loggedHours, goal: b.goalHours).text
    }

    /// The entry running now or next tonight, else the plan's first entry.
    var focusBlock: WidgetFeed.FeedBlock? { feed?.currentOrNextBlock(at: entry.date)?.block ?? planEntries.first }

    /// The name only: the model's filter pick said nothing for emission targets (audit B11).
    func targetLine(_ t: WidgetFeed.FeedTarget) -> String { t.name }

    /// Hour colour for the cloud strip: the verdict's class during the night, grey in daylight. In one colour the
    /// usable hours are the brightest.
    func color(forHour date: Date) -> Color {
        guard let mark = verdict?.hours.first(where: { abs($0.start.timeIntervalSince(date)) < 1800 }) else {
            return oneColor ? .white.opacity(0.2) : .gray
        }
        switch mark.hourClass {
        case .good: return oneColor ? .white : .green
        case .fair: return oneColor ? .white.opacity(0.65) : .yellow
        case .bad: return oneColor ? .white.opacity(0.38) : .red
        }
    }
}

struct TonightWidgetView: View {
    @Environment(\.widgetFamily) private var family
    @Environment(\.widgetRenderingMode) private var renderingMode
    let entry: TonightEntry

    var body: some View {
        let s = WidgetState(entry, oneColor: renderingMode == .accented)
        Group {
            switch family {
            case .accessoryInline: InlineView(s: s)
            case .accessoryCircular: CircularView(s: s)
            case .accessoryRectangular: RectangularView(s: s)
            case .systemMedium: MediumView(s: s)
            case .systemLarge: LargeView(s: s)
            default: SmallView(s: s)
            }
        }
        .containerBackground(for: .widget) {
            if family.isAccessory {
                Color.clear
            } else {
                LinearGradient(colors: [s.problem == nil ? s.color.opacity(0.45) : .gray.opacity(0.3), .black],
                               startPoint: .topLeading, endPoint: .bottomTrailing)
            }
        }
    }
}

extension WidgetFamily {
    var isAccessory: Bool { [.accessoryInline, .accessoryCircular, .accessoryRectangular].contains(self) }
}

// MARK: Home Screen families

struct VerdictBlock: View {
    let s: WidgetState

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(s.rig?.rigID ?? "Target Planner").font(.caption).foregroundStyle(.white.opacity(0.7))
            Text(s.levelText)
                .font(.title2.bold())
                .foregroundStyle(s.color)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
                .widgetAccentable()
            if let w = s.verdict?.bestWindow {
                Text(s.fmt.time(w.start)).font(.subheadline.bold())
                Text("to \(s.fmt.time(w.end))").font(.subheadline)
            }
        }
        .foregroundStyle(.white)
    }
}

struct SmallView: View {
    let s: WidgetState

    var body: some View {
        VStack(alignment: .leading) {
            if let problem = s.problem {
                ProblemView(text: problem)
            } else {
                VerdictBlock(s: s)
                if let clear = s.clearText {
                    Text(clear)
                        .font(.caption.bold())
                        .foregroundStyle(s.clearColor)
                        .lineLimit(2)
                        .minimumScaleFactor(0.7)
                }
                Spacer(minLength: 0)
                Label(s.moonText, systemImage: "moon.fill").font(.caption).foregroundStyle(s.sideText)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

struct MediumView: View {
    let s: WidgetState

    var body: some View {
        if let problem = s.problem {
            ProblemView(text: problem).frame(maxWidth: .infinity, alignment: .leading)
        } else {
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading) {
                    VerdictBlock(s: s)
                    Spacer(minLength: 0)
                    Label(s.moonText, systemImage: "moon.fill").font(.caption).foregroundStyle(s.sideText)
                }
                .frame(width: 110, alignment: .leading)
                VStack(alignment: .leading, spacing: 4) {
                    CloudStrip(s: s, hours: 12).frame(height: 44)
                    WarningLines(s: s, compact: true)
                    if let b = s.focusBlock {
                        Label(s.planNow ?? "\(b.name) with \(b.filter)", systemImage: "calendar")
                            .font(.caption.bold()).lineLimit(1).minimumScaleFactor(0.8)
                            .widgetAccentable()
                        Text(s.filterLine(b)).font(.caption2.monospacedDigit()).lineLimit(1).minimumScaleFactor(0.7)
                            .foregroundStyle(s.progressText)
                            .widgetAccentable()
                    }
                }
            }
            .foregroundStyle(.white)
        }
    }
}

struct LargeView: View {
    let s: WidgetState

    var body: some View {
        if let problem = s.problem {
            ProblemView(text: problem).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        } else {
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .top) {
                    VerdictBlock(s: s)
                    Spacer()
                    VStack(alignment: .trailing, spacing: 2) {
                        Label(s.moonText, systemImage: "moon.fill")
                        if let age = s.ageText { Text(age) }
                    }
                    .font(.caption)
                    .foregroundStyle(s.sideText)
                }
                Text("Cloud, next 12 hours").font(.caption2).foregroundStyle(.white.opacity(0.7))
                CloudStrip(s: s, hours: 12).frame(height: 40)
                Text("Moon altitude through the dark hours").font(.caption2).foregroundStyle(.white.opacity(0.7))
                MoonCurve(s: s).frame(height: 30)
                WarningLines(s: s, compact: false)
                Divider().overlay(.white.opacity(0.3))
                if !s.planEntries.isEmpty {
                    if !s.planBlocks.isEmpty { PlanStrip(s: s).frame(height: 22) }
                    ForEach(Array(s.planEntries.enumerated()), id: \.offset) { i, b in
                        VStack(alignment: .leading, spacing: 1) {
                            HStack {
                                Circle().fill(PlanStrip.color(i, oneColor: s.oneColor)).frame(width: 8, height: 8)
                                Text("\(b.name) with \(b.filter)").font(.caption.bold()).lineLimit(1).widgetAccentable()
                                Spacer()
                                if let st = b.start, let e = b.end {
                                    Text("\(s.fmt.time(st)) to \(s.fmt.time(e))").font(.caption2)
                                } else {
                                    Text(b.dropped ?? "Not tonight").font(.caption2).foregroundStyle(.white.opacity(0.6))
                                        .lineLimit(1)
                                }
                            }
                            Text(s.filterLine(b)).font(.caption2.monospacedDigit()).foregroundStyle(s.progressText)
                                .lineLimit(1).minimumScaleFactor(0.7).padding(.leading, 14).widgetAccentable()
                        }
                    }
                }
                Spacer(minLength: 0)
            }
            .foregroundStyle(.white)
        }
    }
}

struct ProblemView: View {
    let text: String

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Image(systemName: "moon.stars").foregroundStyle(.yellow)
            Text(text).font(.headline).foregroundStyle(.white)
        }
    }
}

/// Dew and wind lines with their times; "None" when the night is calm and dry.
struct WarningLines: View {
    let s: WidgetState
    let compact: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            if let clear = s.clearText {
                Label(clear, systemImage: s.hasClearSpell ? "moon.stars.fill" : "cloud.fill")
                    .foregroundStyle(s.clearColor)
                    .minimumScaleFactor(0.8)
            }
            if let rain = s.verdict?.rain {
                Label(compact ? "\(rain.level == .likely ? "Rain likely" : "Chance of rain") from \(s.fmt.time(rain.from))"
                              : VerdictText.rain(rain, time: s.fmt.time),
                      systemImage: rain.kind?.contains("snow") == true ? "cloud.snow.fill" : "cloud.rain.fill")
            }
            if let dew = s.verdict?.dew.first {
                Label(compact ? "Dew from \(s.fmt.time(dew.from))" : VerdictText.dew(dew, time: s.fmt.time),
                      systemImage: dew.level == .frost ? "snowflake" : "drop.fill")
            }
            if let wind = s.verdict?.wind {
                Label(compact ? "\(wind.level == .noGo ? "Too windy" : "Windy") from \(s.fmt.time(wind.from))"
                              : VerdictText.wind(wind, time: s.fmt.time),
                      systemImage: "wind")
            }
        }
        .font(.caption)
        .foregroundStyle(s.sideText)
        .lineLimit(compact ? 1 : 2)
    }
}

/// Hourly cloud bars from the entry's hour, coloured by the night's hour class.
struct CloudStrip: View {
    let s: WidgetState
    let hours: Int

    var body: some View {
        let points = s.feed?.cloudStrip(from: s.entry.date, hours: hours) ?? []
        Chart(points, id: \.date) { p in
            BarMark(x: .value("Hour", p.date, unit: .hour), y: .value("Cloud", max(p.value, 3)))
                .foregroundStyle(s.color(forHour: p.date))
        }
        .chartYScale(domain: 0...100)
        .chartYAxis(.hidden)
        .chartXAxis {
            AxisMarks(values: .stride(by: .hour, count: 3)) { _ in
                AxisValueLabel(format: .dateTime.hour(), centered: false).foregroundStyle(.white.opacity(0.8))
            }
        }
    }
}

struct MoonCurve: View {
    let s: WidgetState

    var body: some View {
        Chart(s.feed?.moonCurve ?? [], id: \.date) { p in
            AreaMark(x: .value("Time", p.date), y: .value("Moon altitude", max(p.value, 0)))
                .foregroundStyle(.white.opacity(0.35))
        }
        .chartYScale(domain: 0...90)
        .chartYAxis(.hidden)
        .chartXAxis {
            AxisMarks(values: .stride(by: .hour, count: 2)) { _ in
                AxisValueLabel(format: .dateTime.hour(), centered: false).foregroundStyle(.white.opacity(0.8))
            }
        }
    }
}

// MARK: Lock Screen families

struct RectangularView: View {
    let s: WidgetState

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            if let problem = s.problem {
                Text("Target Planner").font(.headline)
                Text(problem).font(.caption)
            } else {
                Text([s.levelText, s.windowText].compactMap { $0 }.joined(separator: " "))
                    .font(.headline)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                if let clear = s.clearText {
                    Text(clear).font(.caption).lineLimit(1).minimumScaleFactor(0.7)
                }
                if let rain = s.verdict?.rain {
                    Text("\(rain.level == .likely ? "Rain likely" : "Chance of rain") from \(s.fmt.time(rain.from))").font(.caption2)
                } else if let dew = s.verdict?.dew.first {
                    Text("Dew from \(s.fmt.time(dew.from))").font(.caption2)
                } else if !s.lineup.isEmpty {
                    Text(s.lineup.joined(separator: " then ")).font(.caption2).lineLimit(1)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Good hours tonight, out of 8.
struct CircularView: View {
    let s: WidgetState

    var body: some View {
        if s.problem != nil || s.verdict?.level == nil {
            ZStack {
                AccessoryWidgetBackground()
                Image(systemName: "moon.stars")
            }
        } else {
            let good = s.verdict?.goodHours ?? 0
            Gauge(value: min(good, 8), in: 0...8) {
                Text("Good hours")
            } currentValueLabel: {
                Text("\(Int(good.rounded()))")
            }
            .gaugeStyle(.accessoryCircular)
        }
    }
}

struct InlineView: View {
    let s: WidgetState

    var body: some View {
        if let problem = s.problem {
            Text(problem)
        } else {
            if let clear = s.clearText {
                Text(s.levelText + " · " + clear)
            } else {
                let start = s.verdict?.bestWindow.map { " " + s.fmt.time($0.start) } ?? ""
                let dew = s.verdict?.dew.first.map { " · dew \(s.fmt.time($0.from))" } ?? ""
                Text(s.levelText + start + dew)
            }
        }
    }
}

/// Plan blocks across the dark window, with a marker at the entry's time.
struct PlanStrip: View {
    let s: WidgetState
    static let palette: [Color] = [.orange, .cyan, .pink, .mint]
    /// One colour (tinted or clear Home Screen): opacity steps, matched by the circles in the list below.
    static let steps: [Double] = [1, 0.7, 0.48, 0.3]
    static func color(_ i: Int, oneColor: Bool) -> Color {
        oneColor ? .white.opacity(steps[i % steps.count]) : palette[i % palette.count]
    }

    var body: some View {
        let plan = s.feed?.plan ?? []
        let start = s.feed?.darkStart ?? s.entry.date, end = s.feed?.darkEnd ?? s.entry.date.addingTimeInterval(36_000)
        let top = s.oneColor ? 0.7 : 1.0   // the now marker stands above the blocks, since it can't differ in colour
        Chart {
            ForEach(Array(plan.enumerated()), id: \.offset) { i, b in
                if let bs = b.start, let be = b.end {
                    RectangleMark(xStart: .value("Start", bs), xEnd: .value("End", be), yStart: .value("Bottom", 0), yEnd: .value("Top", top))
                        .foregroundStyle(Self.color(i, oneColor: s.oneColor))
                }
            }
            if s.entry.date > start && s.entry.date < end {
                RuleMark(x: .value("Now", s.entry.date)).foregroundStyle(.white)
            }
        }
        .chartXScale(domain: start...max(end, start.addingTimeInterval(60)))
        .chartYScale(domain: 0...1)
        .chartYAxis(.hidden)
        .chartXAxis(.hidden)
    }
}
