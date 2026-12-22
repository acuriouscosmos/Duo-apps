import PlannerCore
import SwiftUI

/// "Look ahead": a plan's coming nights. Six follow the weather (weather-aware runs, Phase A), the later ones the Moon and
/// the horizon alone, taken as clear. The pieces below are shared with the run builder.
struct LookAheadView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @Environment(\.horizontalSizeClass) private var horizontal
    let plan: Plan
    @State private var ahead: AppModel.LookAhead?
    @State private var night = 0

    private var count: Int { plan.nightsAhead(from: model.nightDay(0), timeZone: model.timeZone) }

    var body: some View {
        GeometryReader { proxy in
            let insets = proxy.safeAreaInsets
            let full = CGSize(width: proxy.size.width + insets.leading + insets.trailing,
                              height: proxy.size.height + insets.top + insets.bottom)
            if horizontal == .regular, let ahead, count > 0 {
                HingeSplit(full: full, insets: insets) {
                    NavigationStack {
                        List { RunWeatherSection(run: ahead.run); finish(ahead); RunProjectsSection(ahead: ahead) }.appBackground()
                            .navigationTitle("Look ahead")
                            .navigationBarTitleDisplayMode(.inline)
                    }
                } second: {
                    NavigationStack {
                        List { RunCalendarSection(ahead: ahead, selected: $night) }.appBackground()
                            .navigationTitle(plan.name)
                            .navigationBarTitleDisplayMode(.inline)
                            .toolbar { done }
                    }
                }
            } else {
                NavigationStack {
                    List {
                        if count == 0 {
                            ContentUnavailableView("This plan has run its nights", systemImage: "calendar",
                                                   description: Text("Raise its number of nights to look further ahead."))
                        } else if let ahead {
                            RunWeatherSection(run: ahead.run)
                            finish(ahead)
                            RunProjectsSection(ahead: ahead)
                            RunCalendarSection(ahead: ahead, selected: $night)
                        } else {
                            ProgressView("Working out the next \(count) nights…")
                        }
                    }
                    .appBackground()
                    .navigationTitle("Look ahead")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar { done }
                }
            }
        }
        // Opened in the first moments after a launch, the plan's targets are not there yet: wait for the catalog. A new
        // forecast lays the nights out again.
        .task(id: "\(model.seasonKey) \(model.weatherKey) \(model.catalog != nil)") {
            guard count > 0, model.catalog != nil else { return }
            ahead = await model.lookAhead(plan, nights: count)
        }
    }

    private func finish(_ ahead: AppModel.LookAhead) -> some View {
        RunFinishSection(plan: plan, nights: count, run: ahead.run)
    }

    private var done: some ToolbarContent {
        ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
    }
}

/// The plan's look ahead as a row: always on the Plan tab, and on Tonight when the Moon leaves a target out.
struct LookAheadRow: View {
    let plan: Plan
    @State private var isShown = false

    var body: some View {
        Button("Look ahead", systemImage: "moon.stars") { isShown = true }
            .fullScreenCover(isPresented: $isShown) { LookAheadView(plan: plan) }
    }
}

/// The nights the weather speaks for: times where the forecast covers the night, then a label and the targets alone.
struct RunWeatherSection: View {
    @Environment(AppModel.self) private var model
    let run: RunSchedule

    var body: some View {
        let nights = Array(run.nights.prefix(run.weatherNights))
        let timed = nights.count { if case .forecast = $0.weather { true } else { false } }
        if !nights.isEmpty {
            Section {
                ForEach(Array(nights.enumerated()), id: \.offset) { k, n in row(n, tonight: k == 0) }
                InfoRow(title: "What Likely, Open and Unlikely mean", text: Self.note)
            } header: {
                Text(nights.count == 1 ? "Tonight" : "Next \(nights.count) nights")
            } footer: {
                Text(timed == 0 ? "Chances from the National Weather Service."
                     : timed == nights.count ? "Times from the forecast, laid out again with every new one."
                     : "Times from the forecast, then chances from the National Weather Service.")
            }
        }
    }

    private func row(_ n: RunSchedule.Night, tonight: Bool) -> some View {
        VStack(alignment: .leading, spacing: Theme.Space.tight) {
            HStack(alignment: .firstTextBaseline) {
                Text(tonight ? "Tonight" : model.day(n.night, format: "EEE d MMM")).font(.rowTitle)
                Spacer(minLength: Theme.Space.small)
                switch n.weather {
                case .forecast(let clear):
                    Text(clear < 0.1 ? "No clear hours" : String(format: "%.1f of %.1f hours clear", clear, max(n.darkHours, clear)))
                        .font(.value).foregroundStyle(.secondary)
                case .outlook(let o):
                    Text(o.label.words).font(.rowTitle).foregroundStyle(o.label.color)
                case .none:
                    EmptyView()
                }
            }
            Text(facts(n)).noteText()
            RunNightLines(night: n, projects: run.projects)
        }
        .accessibilityElement(children: .combine)
    }

    private func facts(_ n: RunSchedule.Night) -> String {
        let moon = String(format: "Moon %.0f%% lit", n.moonIllumination * 100)
        if case .outlook(let o) = n.weather { return "\(moon) · sky cover \(o.cover)%" }
        return moon
    }

    private static let note = """
    The first nights have times because the Astrospheric forecast covers their dark hours. After that the app reads the \
    National Weather Service's average sky cover over the dark hours and gives a night one of three labels:

    Likely: 30% or less. Open: 31 to 70%. Unlikely: over 70%.

    Checked against three years of airport reports near Providence, five nights ahead: 91% of Likely nights had two clear \
    hours in a row, 57% of Open ones and 16% of Unlikely ones.

    A Likely or Open night names its targets and counts their hours as if it were clear. An Unlikely one counts for \
    nothing, so its work moves to the nights after it.
    """
}

extension NightOutlook.Label {
    var color: Color {
        switch self {
        case .likely: Theme.good
        case .open: Theme.marginal
        case .unlikely: Theme.poor
        }
    }
}

/// When the hour goals are likely reached, from the weather of past years: one line per target, or the clear hours to
/// expect while a target has no goal.
struct RunFinishSection: View {
    @Environment(AppModel.self) private var model
    let plan: Plan
    let nights: Int
    let run: RunSchedule
    @State private var finish: AppModel.LikelyFinish?

    /// Targets still without an hour goal; a standby has no part in this.
    private var open: Int { plan.mainEntries.count { $0.goals.isEmpty } }

    var body: some View {
        Section {
            switch finish {
            case nil:
                ProgressView("Playing the run through past years…")
            case .noRecord:
                Text("No typical weather for this site: the record covers places within about 100 km of Providence.").noteText()
            case .range(let f):
                ForEach(f.finishes) { row($0) }
                if open > 0 || f.finishes.isEmpty, let clear = f.clearHours {
                    LabeledContent {
                        Text(String(format: "%.0f to %.0f hours", clear.low, clear.high)).font(.value).foregroundStyle(.primary)
                    } label: {
                        Text("Clear dark sky to expect").font(.label)
                        Text(nights == 1 ? "Tonight" : "Over the next \(nights) nights, if you shot every one").font(.note)
                    }
                }
                InfoRow(title: "How likely finish is worked out", text: Self.note)
            }
        } header: {
            Text("Likely finish")
        } footer: {
            if case .range = finish {
                Text(open > 0 ? "A target needs an hour goal, set under Goals on the Plan tab, to have a finish."
                     : "It moves with the weather and with the hours you log.")
            }
        }
        .task(id: Request(plan: plan, nights: nights, key: model.finishKey)) {
            if let made = await model.likelyFinish(plan, nights: nights) { finish = made }
        }
    }

    private struct Request: Equatable {
        let plan: Plan
        let nights: Int
        let key: String
    }

    private func row(_ f: RunFinish.Finish) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Theme.Space.small) {
            RunSwatch(index: run.projects.firstIndex { $0.id == f.id } ?? 0)
            VStack(alignment: .leading, spacing: 2) {
                Text(f.name).font(.rowTitle).lineLimit(1)
                Text(f.words { model.day($0, format: "d MMMM") }).font(.label)
                if let last = lastNight, let middle = f.middle, middle > last {
                    Text("Past this plan's last night, \(model.day(last, format: "d MMMM"))").font(.note).foregroundStyle(.secondary)
                }
            }
        }
        .accessibilityElement(children: .combine)
    }

    /// The last night of a plan kept for a number of nights.
    private var lastNight: Date? { plan.untilGoals ? nil : run.nights.last?.night }

    private static let note = """
    The app plays the rest of this run through the weather of each year since 2010, night by night from tonight, with the \
    same rules that lay out your nights: the Moon rules, setup, the meridian flip and how the targets share the mount. The \
    next nights follow the forecast.

    The first date is when one past year in ten was done, the second when nine in ten were. Tried on past years, such a \
    range held about three times in four, so take it as likely and not as a promise.

    You don't shoot every clear night. "Clear nights you shoot", in Settings under Plans and logging, sets how many count.

    The weather is the hourly cloud record of the airports at Providence, Boston and Hartford (NOAA). It comes with the \
    app, so nothing about your site is sent anywhere.

    The hours are the goals you set yourself.
    """
}

/// The calendar of the nights past the weather: a colour per target, the picked night under it.
struct RunCalendarSection: View {
    let ahead: AppModel.LookAhead
    @Binding var selected: Int

    var body: some View {
        let run = ahead.run, first = run.weatherNights
        let empty = run.emptyNights.count { $0 >= first }
        if first < run.nights.count {
            Section {
                RunCalendar(ahead: ahead, first: first, selected: $selected)
            } header: {
                Text(first == 0 ? "What the sky allows if clear" : "After that: what the sky allows if clear")
            } footer: {
                Text(empty == 0 ? "Every night here counts as clear."
                     : empty == 1 ? "Even if clear, one night has nothing to shoot." : "Even if clear, \(empty) nights have nothing to shoot.")
            }
        }
    }
}

/// `first`: the calendar's first night, as an index into the run; `selected` counts from the run's first night too.
struct RunCalendar: View {
    @Environment(AppModel.self) private var model
    let ahead: AppModel.LookAhead
    let first: Int
    @Binding var selected: Int

    var body: some View {
        let run = ahead.run
        let index = Dictionary(run.projects.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { a, _ in a })
        let nights = (first..<run.nights.count).map { k in
            CalendarNight(id: k, night: ahead.sky.nights[k], blocks: run.nights[k].blocks.map {
                CalendarNight.Block(hours: $0.span, color: Theme.runColor(index[$0.entryID] ?? 0))
            })
        }
        // A new forecast can move the first night on past the picked one.
        let shown = min(max(selected, first), run.nights.count - 1)
        let column = Binding(get: { shown - first }, set: { selected = $0 + first })
        VStack(alignment: .leading, spacing: Theme.Space.small) {
            NightCalendar(nights: nights, selected: column)
            ChartKey(items: run.projects.enumerated().map { ChartKeyItem(.bar(Theme.runColor($0)), $1.name) }
                     + [ChartKeyItem(.bar(Theme.Series.moonUp), "Moon up"), ChartKeyItem(.bar(Theme.Series.darkHours), "Dark")])
            CalendarNightPicker(nights: nights, detail: String(format: "Moon %.0f%% lit", run.nights[shown].moonIllumination * 100),
                                selected: column)
            RunNightLines(night: run.nights[shown], projects: run.projects)
        }
        .padding(.vertical, Theme.Space.tight)
    }
}

/// One night's blocks, a line each, or why it is empty. A night known only by its label has no times or hours.
struct RunNightLines: View {
    @Environment(AppModel.self) private var model
    let night: RunSchedule.Night
    let projects: [RunSchedule.Project]

    var body: some View {
        let timed = if case .outlook = night.weather { false } else { true }
        VStack(alignment: .leading, spacing: Theme.Space.tight) {
            if !night.ifClear.isEmpty {
                Text("If it clears: " + night.ifClear.map(name).joined(separator: ", then ")).font(.label).foregroundStyle(.secondary)
            } else if let reason = night.emptyReason {
                Text(reason).font(.label).foregroundStyle(.secondary)
            }
            ForEach(night.blocks) { b in
                HStack(alignment: .firstTextBaseline, spacing: Theme.Space.small) {
                    RunSwatch(index: projects.firstIndex { $0.id == b.entryID } ?? 0)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(name(b)).font(.label)
                        if timed {
                            Text("\(model.time(b.start)) to \(model.time(b.end))").font(.note.monospacedDigit()).foregroundStyle(.secondary)
                        }
                    }
                    Spacer(minLength: Theme.Space.small)
                    if timed { Text(String(format: "%.1f hours", b.hours)).font(.value) }
                }
                .accessibilityElement(children: .combine)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// "NGC 7000 with D1", with ", standby" for one.
    private func name(_ b: RunSchedule.Block) -> String {
        let p = projects.first { $0.id == b.entryID }
        return "\(p?.name ?? b.targetID) with \(b.filter.rawValue)" + (p?.isStandby == true ? ", standby" : "")
    }
}

/// The square that ties a target's name to its blocks.
struct RunSwatch: View {
    let index: Int

    var body: some View {
        RoundedRectangle(cornerRadius: 2).fill(Theme.runColor(index)).frame(width: 10, height: 10).accessibilityHidden(true)
    }
}

/// Both numbers for each target: what this run gives it and the most the sky allows.
struct RunProjectsSection: View {
    @Environment(AppModel.self) private var model
    let ahead: AppModel.LookAhead

    var body: some View {
        let run = ahead.run
        Section {
            ForEach(Array(run.projects.enumerated()), id: \.element.id) { i, p in
                VStack(alignment: .leading, spacing: Theme.Space.tight) {
                    HStack(spacing: Theme.Space.small) {
                        RunSwatch(index: i)
                        Text(p.name).font(.rowTitle).lineLimit(1)
                        if p.isStandby { StateChip(text: "Standby").fixedSize() }
                        Spacer(minLength: Theme.Space.small)
                        Text("\(p.nights) \(p.nights == 1 ? "night" : "nights")").font(.value).foregroundStyle(.secondary)
                    }
                    ForEach(p.totals, id: \.filter) { t in
                        LabeledContent {
                            Text(String(format: "%.0f hours", t.hours)).font(.value).foregroundStyle(.primary)
                        } label: {
                            Text(t.filter.rawValue).font(.label)
                            Text(t.ceiling > 0 ? String(format: "The sky allows at most %.0f", t.ceiling) : "The Moon rule allows none")
                                .font(.note)
                        }
                    }
                    if p.hasGoals {
                        Text(p.goalReached.map { "With every later night clear, done on \(model.day($0, format: "EEE d MMM"))" }
                             ?? "Not done in these nights, even if clear")
                            .font(.note).foregroundStyle(.secondary)
                    }
                }
                .accessibilityElement(children: .combine)
            }
            InfoRow(text: Self.note)
        } header: {
            Text("Hours for each target")
        } footer: {
            Text(String(format: run.weatherNights > 0 ? "%.0f of %.0f dark hours used, if every night past the forecast is clear."
                        : "%.0f of %.0f dark hours used, if every night is clear.", run.hours, run.darkHours))
        }
    }

    private static let note = """
    The hours are dark time on the target, above your horizon profile and inside its filter's Moon rule, less setup and \
    the meridian flip. The next nights follow the weather, and an Unlikely night gives nothing. Every later night counts as \
    clear, so real nights give less.

    "The sky allows at most" is the target alone on the mount. The number beside it is what is left once the targets \
    share the nights: a UV/IR cut or IR pass target gets Moon-down time first, and D1 or D2 targets fill the rest.

    A standby gets only hours that neither of the others can use.

    Nothing here says how many hours a target needs.
    """
}
