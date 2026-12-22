import PlannerCore
import SwiftUI

/// "Look ahead by the Moon" (run planner, Phase B): a plan's coming nights from the Moon and the horizon alone, every
/// night taken as clear. The pieces below are shared with the run builder.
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
                        List { overview(ahead) }.appBackground()
                            .navigationTitle("Look ahead")
                            .navigationBarTitleDisplayMode(.inline)
                    }
                } second: {
                    NavigationStack {
                        List { RunNightsSection(ahead: ahead, selected: $night) }.appBackground()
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
                            overview(ahead)
                            RunNightsSection(ahead: ahead, selected: $night)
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
        // Opened in the first moments after a launch, the plan's targets are not there yet: wait for the catalog.
        .task(id: "\(model.seasonKey) \(model.catalog != nil)") {
            guard count > 0, model.catalog != nil else { return }
            ahead = await model.lookAhead(plan, nights: count)
        }
    }

    private var done: some ToolbarContent {
        ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
    }

    @ViewBuilder private func overview(_ ahead: AppModel.LookAhead) -> some View {
        Section {
            RunCalendar(ahead: ahead, selected: $night)
        } header: {
            Text("Next \(ahead.run.nights.count) nights")
        } footer: {
            Text(plan.choosesOrder ? "The order is chosen each night." : "In the plan's order.")
        }
        RunProjectsSection(ahead: ahead)
    }
}

/// The plan's look ahead as a row: always on the Plan tab, and on Tonight when the Moon leaves a target out.
struct LookAheadRow: View {
    let plan: Plan
    @State private var isShown = false

    var body: some View {
        Button("Look ahead by the Moon", systemImage: "moon.stars") { isShown = true }
            .fullScreenCover(isPresented: $isShown) { LookAheadView(plan: plan) }
    }
}

/// The run's calendar: a colour per target, the picked night under it.
struct RunCalendar: View {
    @Environment(AppModel.self) private var model
    let ahead: AppModel.LookAhead
    @Binding var selected: Int

    var body: some View {
        let run = ahead.run
        let index = Dictionary(run.projects.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { a, _ in a })
        let nights = run.nights.enumerated().map { k, n in
            CalendarNight(id: k, night: ahead.sky.nights[k], blocks: n.blocks.map {
                CalendarNight.Block(hours: $0.span, color: Theme.runColor(index[$0.entryID] ?? 0))
            })
        }
        VStack(alignment: .leading, spacing: Theme.Space.small) {
            NightCalendar(nights: nights, selected: $selected)
            ChartKey(items: run.projects.enumerated().map { ChartKeyItem(.bar(Theme.runColor($0)), $1.name) }
                     + [ChartKeyItem(.bar(Theme.Series.moonUp), "Moon up"), ChartKeyItem(.bar(Theme.Series.darkHours), "Dark")])
            if run.nights.indices.contains(selected) {
                CalendarNightPicker(nights: nights,
                                    detail: String(format: "Moon %.0f%% lit", run.nights[selected].moonIllumination * 100),
                                    selected: $selected)
                RunNightLines(night: run.nights[selected], projects: run.projects)
            }
        }
        .padding(.vertical, Theme.Space.tight)
    }
}

/// One night's blocks, a line each, or why it is empty.
struct RunNightLines: View {
    @Environment(AppModel.self) private var model
    let night: RunSchedule.Night
    let projects: [RunSchedule.Project]

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.tight) {
            if let reason = night.emptyReason {
                Text(reason).font(.label).foregroundStyle(.secondary)
            }
            ForEach(night.blocks) { b in
                let i = projects.firstIndex { $0.id == b.entryID } ?? 0
                HStack(alignment: .firstTextBaseline, spacing: Theme.Space.small) {
                    RunSwatch(index: i)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("\(projects.indices.contains(i) ? projects[i].name : b.targetID) with \(b.filter.rawValue)").font(.label)
                        Text("\(model.time(b.start)) to \(model.time(b.end))").font(.note.monospacedDigit()).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: Theme.Space.small)
                    Text(String(format: "%.1f hours", b.hours)).font(.value)
                }
                .accessibilityElement(children: .combine)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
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
                        Text(p.goalReached.map { "Could reach its hours on \(model.day($0, format: "EEE d MMM"))" }
                             ?? "Does not reach its hours in these nights")
                            .font(.note).foregroundStyle(.secondary)
                    }
                }
                .accessibilityElement(children: .combine)
            }
            InfoRow(text: Self.note)
        } header: {
            Text("Hours for each target")
        } footer: {
            Text(String(format: "%.0f of %.0f dark hours used, if every night is clear.", run.hours, run.darkHours))
        }
    }

    private static let note = """
    The hours are dark time on the target, above your horizon profile and inside its filter's Moon rule, less setup and \
    the meridian flip. Weather is left out: every night counts as clear, so real nights give less.

    "The sky allows at most" is the target alone on the mount. The number beside it is what is left once the targets \
    share the nights: a UV/IR cut or IR pass target gets Moon-down time first, and D1 or D2 targets fill the rest.

    Nothing here says how many hours a target needs.
    """
}

/// Every night in turn; tapping one picks it in the calendar. In the run builder a night with nothing names the best
/// other target for it (`filler`), with a button while the run has room (`add`).
struct RunNightsSection: View {
    @Environment(AppModel.self) private var model
    let ahead: AppModel.LookAhead
    @Binding var selected: Int
    var filler: ((Int) -> RunCandidate?)?
    var add: ((RunCandidate) -> Void)?

    var body: some View {
        Section("Night by night") {
            ForEach(Array(ahead.run.nights.enumerated()), id: \.offset) { k, n in
                Button { selected = k } label: {
                    VStack(alignment: .leading, spacing: Theme.Space.tight) {
                        HStack {
                            Text(model.day(n.night, format: "EEE d MMM")).font(.rowTitle)
                            Spacer(minLength: Theme.Space.small)
                            Text(String(format: "Moon %.0f%% lit", n.moonIllumination * 100)).font(.value).foregroundStyle(.secondary)
                        }
                        RunNightLines(night: n, projects: ahead.run.projects)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(k == selected ? .isSelected : [])
                if let filler, n.blocks.isEmpty, n.wanting > 0 { fillerRow(filler(k), night: k) }
            }
        }
    }

    @ViewBuilder private func fillerRow(_ c: RunCandidate?, night k: Int) -> some View {
        if let c {
            HStack(spacing: Theme.Space.small) {
                Text("\(c.target.displayName) with \(c.filter.rawValue) could use \(c.hours.nights[k].hours, specifier: "%.1f") hours")
                    .noteText()
                Spacer(minLength: Theme.Space.small)
                if let add {
                    Button("Add") { add(c) }.buttonStyle(.borderless).accessibilityLabel("Add \(c.target.displayName) to the run")
                }
            }
        } else {
            Text("No other target of the ticked kinds can use this night.").noteText()
        }
    }
}
