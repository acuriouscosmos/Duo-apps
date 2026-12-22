import Charts
import PlannerCore
import SwiftUI
import UIKit

/// Plan tab (spec, Plan my night): the active plan re-timed for tonight, its timeline and entries,
/// hour logging, and building or choosing plans. Inner display: timeline above or beside the entries.
struct PlanView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.horizontalSizeClass) private var horizontal
    @State private var showBuilder = false
    @State private var showHandBuilt = false
    @State private var planToDelete: Plan?
    @State private var planToRename: UUID?
    @State private var newName = ""
    @State private var lookingAhead: Plan?
    /// Launch argument -runScene (CI screenshots) starts with the run planner open.
    @State private var showRun = UserDefaults.standard.string(forKey: "runScene") != nil

    var body: some View {
        GeometryReader { proxy in
            let insets = proxy.safeAreaInsets
            let full = CGSize(width: proxy.size.width + insets.leading + insets.trailing,
                              height: proxy.size.height + insets.top + insets.bottom)
            if horizontal == .regular, let plan = model.userLog.activePlan {
                HingeSplit(full: full, insets: insets) {
                    NavigationStack {
                        List { header(plan); timelineSection(plan) }.appBackground()
                            .navigationDestination(for: String.self) { TargetDetailView(id: $0) }
                            .navigationTitle("Plan")
                            .rigSubtitle(model, night: false)
                            .toolbar { toolbar }
                    }
                } second: {
                    NavigationStack {
                        List { entriesSection(plan); otherPlansSection }.appBackground()
                            .navigationDestination(for: String.self) { TargetDetailView(id: $0) }
                            .navigationTitle(plan.name)
                            .navigationBarTitleDisplayMode(.inline)
                    }
                }
            } else {
                NavigationStack {
                    List {
                        if let plan = model.userLog.activePlan {
                            // Launch argument -planEntries 1 (CI screenshots): the entries alone, at the top.
                            if !UserDefaults.standard.bool(forKey: "planEntries") {
                                header(plan)
                                timelineSection(plan)
                            }
                            entriesSection(plan)
                        } else {
                            emptyState
                        }
                        otherPlansSection
                    }
                    .appBackground()
                    .navigationDestination(for: String.self) { TargetDetailView(id: $0) }
                    .navigationTitle("Plan")
                    .rigSubtitle(model, night: false)
                    .toolbar { toolbar }
                }
            }
        }
        .sheet(isPresented: $showBuilder, onDismiss: finishReplacedPlan) { PlanBuilderSheet() }
        .sheet(isPresented: $showHandBuilt) { HandPlanSheet() }
        .fullScreenCover(isPresented: $showRun) { RunPlannerView(rigID: model.rig.id) }
        .fullScreenCover(item: $lookingAhead) { LookAheadView(plan: $0) }
        // Launch argument -lookAhead 1 (CI screenshots): opens it once the sample run is there.
        .onChange(of: model.userLog.activePlan?.id, initial: true) {
            if UserDefaults.standard.bool(forKey: "lookAhead") { lookingAhead = model.userLog.activePlan }
        }
        // One delete confirmation for the active plan (More menu) and the other plans (swipe).
        .confirmationDialog("Delete this plan?", isPresented: Binding(get: { planToDelete != nil },
                                                                      set: { if !$0 { planToDelete = nil } }),
                            titleVisibility: .visible, presenting: planToDelete) { plan in
            Button("Delete \(plan.name)", role: .destructive) { model.deletePlan(plan.id) }
            Button("Cancel", role: .cancel) {}
        } message: { plan in
            Text(DeletePlanText.message(plan))
        }
        .alert("Plan name", isPresented: Binding(get: { planToRename != nil }, set: { if !$0 { planToRename = nil } })) {
            TextField("Name", text: $newName)
            Button("Save") {
                let name = newName.trimmingCharacters(in: .whitespacesAndNewlines)
                if let id = planToRename, !name.isEmpty { model.updatePlan(id) { $0.name = name } }
            }
            Button("Cancel", role: .cancel) {}
        }
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .topBarLeading) { RigPicker() }
        ToolbarItem(placement: .topBarTrailing) {
            Menu {
                Button("Build tonight's best plan", systemImage: "wand.and.stars") { showBuilder = true }
                Button("Build by hand", systemImage: "list.number") { showHandBuilt = true }
                Button("Plan a run", systemImage: "moon.stars") { showRun = true }
            } label: {
                Label("New plan", systemImage: "plus")
            }
        }
        // Aesthetics audit B5: the plan's actions in one menu instead of four equal text buttons in the header.
        if let plan = model.userLog.activePlan {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button("Look ahead", systemImage: "moon.stars") { lookingAhead = plan }
                    Button("Choose tonight again", systemImage: "arrow.trianglehead.2.clockwise") { model.chooseTonightAgain() }
                    Toggle("Choose the order each night", isOn: Binding(
                        get: { plan.choosesOrder }, set: { on in model.updatePlan(plan.id) { $0.orderEachNight = on } }))
                    Button("Rename", systemImage: "pencil") {
                        newName = plan.name
                        planToRename = plan.id
                    }
                    KeepUntilPicker(untilHours: Binding(get: { plan.untilGoals },
                                                        set: { model.setKeepUntilGoals($0, plan: plan.id) }))
                    Button("Pause", systemImage: "pause") { model.updatePlan(plan.id) { $0.status = .paused } }
                    Button("Finish", systemImage: "checkmark.circle") { model.updatePlan(plan.id) { $0.status = .finished } }
                    Section {
                        Button("Delete plan", systemImage: "trash", role: .destructive) { planToDelete = plan }
                    }
                } label: {
                    Label("More", systemImage: "ellipsis.circle")
                }
            }
        }
        SettingsToolbarItem(model: model)
    }

    /// The system's empty state (aesthetics audit D2): a symbol, one sentence, then the ways to start as
    /// ordinary rows (buttons inside the empty state's own actions area were squeezed to one letter a line in a
    /// list row on the outer display).
    private var emptyState: some View {
        Section {
            ContentUnavailableView {
                Label("No active plan", systemImage: "calendar.day.timeline.left")
            } description: {
                Text("A plan is one to four targets in order, re-timed every night until their hours are in.")
            }
            Button("Build tonight's best plan", systemImage: "wand.and.stars") { showBuilder = true }
            Button("Build by hand", systemImage: "list.number") { showHandBuilt = true }
            Button("Plan a run", systemImage: "moon.stars") { showRun = true }
        }
    }

    private func header(_ plan: Plan) -> some View {
        let night = plan.nightNumber(of: model.nightDay(0), timeZone: model.timeZone)
        // A standby has no part in what the plan still wants.
        let done = plan.untilGoals ? plan.mainEntries.allSatisfy(\.goalsMet) : plan.mainEntries.allSatisfy { e in
            model.goalHours(e, rigID: plan.rigID).map { model.userLog.loggedHours(for: e.targetID) >= $0 } ?? false
        }
        let totals = plan.mainEntries.reduce((logged: 0.0, goal: 0.0)) { acc, e in
            let p = e.goalProgress
            return (acc.logged + p.logged, acc.goal + p.goal)
        }
        // "Night 3 · 12.5 of 40.0 hours · FRA400"
        var state: String
        if plan.untilGoals {
            let hours = String(format: "%.1f of %.1f hours", totals.logged, totals.goal)
            state = "Night \(max(night, 1)) · \(hours)"
        } else if night > plan.nights {
            state = "Past its \(plan.nights) nights"
        } else {
            state = "Night \(night) of \(plan.nights)"
        }
        state += " · \(plan.rigID)"
        return Section {
            if let reminder = model.dueLogReminder {
                LogReminderBanner(record: reminder)
            }
            // Aesthetics audit B5: the header keeps the name, the state and the progress.
            VStack(alignment: .leading, spacing: Theme.Space.tight) {
                if plan.untilGoals, totals.goal > 0 {
                    ProgressView(value: min(totals.logged, totals.goal), total: totals.goal)
                        .tint(totals.logged >= totals.goal ? Theme.good : Theme.accent)
                }
                Text(state).font(.value).foregroundStyle(.secondary)
            }
            .accessibilityElement(children: .combine)
            if plan.rigID != model.rig.id {
                Text("Built for the \(plan.rigID); the list is ranked for the \(model.rig.id).")
                    .warningText()
            }
            if plan.isOver(at: model.nightDay(0), timeZone: model.timeZone) || done {
                VStack(alignment: .leading, spacing: 6) {
                    Text(done ? (plan.untilGoals ? "Every entry has reached its hours." : "Every entry has reached its goal.")
                              : "This plan has run its nights.")
                        .font(.callout.bold())
                    // Code audit C11: the plan is marked finished only once the next one is saved; cancelling the
                    // builder leaves it active.
                    Button("Build the next plan", systemImage: "wand.and.stars") {
                        model.planBeingReplaced = plan.id
                        showBuilder = true
                    }
                }
            }
            if !plan.untilGoals {
                Stepper("Keep for \(plan.nights) nights", value: Binding(
                    get: { plan.nights }, set: { n in model.updatePlan(plan.id) { $0.nights = n } }), in: 1...Plan.maxNights)
            }
            LookAheadRow(plan: plan)
            CopyPlanButton(plan: plan)
        } header: {
            Text(plan.name)
        }
    }

    private func finishReplacedPlan() {
        defer { model.planBeingReplaced = nil }
        guard let old = model.planBeingReplaced, let active = model.userLog.activePlan, active.id != old else { return }
        model.updatePlan(old) { $0.status = .finished }
    }

    /// Why tonight does not follow the newest forecast; nil when it does (weather-aware runs, Phase C).
    private func pickWords(_ plan: Plan) -> String? {
        guard let pick = model.tonightPick, pick.planID == plan.id else { return nil }
        if pick.isLocked(at: .now) { return "Set since \(model.time(pick.start)). A new forecast no longer moves it." }
        return pick.timings.contains { $0.dropped == .pickStands } ? "Another choice would gain under an hour, so the pick stands." : nil
    }

    private func timelineSection(_ plan: Plan) -> some View {
        Section("Tonight") {
            PlanTimeline(plan: plan)
            if !model.fromNow, let words = pickWords(plan) { Text(words).noteText() }
            FromNowToggle()
            FromNowNote()
        }
    }

    private func entriesSection(_ plan: Plan) -> some View {
        Section {
            ForEach(plan.entries) { entry in
                PlanEntryRow(plan: plan, entry: entry)
            }
            // A plan that chooses its order each night has no order to drag.
            .onMove(perform: plan.choosesOrder ? nil : { from, to in
                model.updatePlan(plan.id) { $0.entries.move(fromOffsets: from, toOffset: to) }
            })
            .onDelete { offsets in model.updatePlan(plan.id) { $0.entries.remove(atOffsets: offsets) } }
        } header: {
            HStack {
                Text(plan.choosesOrder ? "Entries, order chosen each night" : "Entries in order")
                Spacer()
                EditButton().font(.caption)
            }
        } footer: {
            Text("Hours stay with the target in the Logbook. Add targets from their pages.")
        }
    }

    @ViewBuilder private var otherPlansSection: some View {
        let others = model.userLog.plans.filter { $0.status != .active }.reversed()
        if !others.isEmpty {
            Section("Other plans") {
                ForEach(Array(others)) { plan in
                    HStack {
                        VStack(alignment: .leading) {
                            Text(plan.name)
                            Text("\(plan.status.label) · " + plan.entries.map(\.targetName).joined(separator: ", "))
                                .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Spacer()
                        Button("Make active") { model.userLog.activate(plan.id) }
                            .buttonStyle(.borderless)
                    }
                    .swipeActions(edge: .trailing) {
                        Button("Delete", systemImage: "trash", role: .destructive) { planToDelete = plan }
                    }
                    .contextMenu {
                        Button("Delete plan", systemImage: "trash", role: .destructive) { planToDelete = plan }
                    }
                }
            }
        }
    }
}

/// The delete confirmation's wording: what goes with the plan.
enum DeletePlanText {
    static func message(_ plan: Plan) -> String {
        let hours = plan.entries.reduce(0) { $0 + $1.loggedHours }
        let kept = hours > 0 ? String(format: " The %.2f hours logged for its targets stay in the Logbook.", hours) : ""
        return "This removes \(plan.name).\(kept) The plan itself can't be brought back."
    }
}

/// "Keep until": hours are reached, or a number of nights.
struct KeepUntilPicker: View {
    @Binding var untilHours: Bool

    var body: some View {
        Picker("Keep until", selection: $untilHours) {
            Text("Hours are reached").tag(true)
            Text("A number of nights").tag(false)
        }
    }
}

/// "Copy plan for the ASIAIR": the ASIAIR's Plan, Import box takes this text (Jake, 2026-12-19); mosaics go in as one
/// row per panel. Rename, Keep until, Pause, Finish and Delete are in the toolbar's More menu (aesthetics audit B5).
struct CopyPlanButton: View {
    @Environment(AppModel.self) private var model
    let plan: Plan
    @State private var copied = false

    var body: some View {
        Button(copied ? "Copied: paste into the ASIAIR's Plan, Import" : "Copy plan for the ASIAIR",
               systemImage: copied ? "checkmark" : "doc.on.clipboard") {
            UIPasteboard.general.string = model.asiairText(plan)
            copied = true
        }
        .copyFeedback(copied)
    }
}

/// One entry as a compact card (aesthetics audit B4): the block number, name, filter and tonight's window on top (the
/// whole line opens the target, chevron at the trailing edge); hours against the goal; logging; one line of actions.
/// A project with several filters shows one filter at a time (tonight's to begin with; the menu on its name changes
/// it) with one logging row, so its card is as short as a single-filter one (Jake, 2026-12-21, build 253.1: four
/// filters gave eight rows and the cards were not compact). Every filter's bar, altitudes, the flip, the Moon, the
/// horizon and tomorrow's times sit behind Details.
struct PlanEntryRow: View {
    @Environment(AppModel.self) private var model
    let plan: Plan
    let entry: PlanEntry
    @State private var copied = false
    @State private var showLog = false
    /// Launch argument -planGoals 1 (CI screenshots) opens the first entry's goals.
    @State private var showGoals = false
    /// Launch argument -planDetails 1 (CI screenshots) starts with Details open.
    @State private var showDetails = UserDefaults.standard.bool(forKey: "planDetails")
    /// The filter the goal row shows and logs, once chosen from its menu; tonight's filter until then.
    @State private var chosenFilter: ImagingFilter?

    var body: some View {
        let timing = model.tonightPlan?.planID == plan.id ? model.tonightPlan?.timing(entry.id) : nil
        let dropped = timing?.dropped
        let progress = model.progress(entry, rigID: plan.rigID)
        let hasGoals = !entry.goals.isEmpty
        let filter = model.filterTonight(entry)
        let index = plan.entries.firstIndex(of: entry) ?? 0
        VStack(alignment: .leading, spacing: Theme.Space.small) {
            NavigationLink(value: entry.targetID) {
                HStack(alignment: .top, spacing: Theme.Space.small) {
                    Text("\(index + 1)")
                        .font(.footnote.bold().monospacedDigit()).foregroundStyle(.black)
                        .frame(width: 22, height: 22)
                        .background(PlanTimeline.color(for: index), in: RoundedRectangle(cornerRadius: Theme.Corner.chip))
                        .accessibilityLabel("Entry \(index + 1)")
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: Theme.Space.small) {
                            Text(entry.displayName).font(.rowTitle).lineLimit(1)
                            if plan.isStandby(entry) { StateChip(text: "Standby").fixedSize() }
                        }
                        Text(windowText(timing, filter: filter))
                            .font(.value).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.8)
                    }
                }
                // Only what the night says is dimmed: logging and goals work on any night.
                .opacity(dropped == nil && timing?.past != true ? 1 : 0.55)
            }
            if entry.mosaic == nil, hasGoals || entry.plannedFilters.count > 1 {
                filterRows(chosenFilter.flatMap { entry.plannedFilters.contains($0) ? $0 : nil } ?? filter, hasGoals: hasGoals)
            } else if hasGoals {
                FilterGoalsList(entry: entry)
            } else {
                ProgressLine(logged: progress.logged, goal: progress.goal, level: entry.goal)
            }
            if entry.mosaic != nil {
                Text("\(model.logNightLabel): \(entry.hours(on: model.logNight()), specifier: "%.2f") hours captured over all panels")
                    .font(.value)
                MosaicPanelsList(plan: plan, entry: entry, timing: timing)
            } else if entry.plannedFilters.count == 1, !hasGoals {
                // Code audit C5: the stepper sets the entry's own filter only; a night's hours with another filter
                // (added in the hours log) are left alone.
                Stepper(value: Binding(get: { entry.hours(on: model.logNight(), filter: entry.filter) },
                                       set: { model.logHours($0, plan: plan.id, entry: entry.id, filter: entry.filter) }),
                        in: 0...14, step: 0.25) {
                    Text("\(model.logNightLabel) with \(entry.filter.rawValue): \(entry.hours(on: model.logNight(), filter: entry.filter), specifier: "%.2f") hours")
                        .font(.value)
                }
                .frame(minHeight: Self.stepperRow)
            }
            // Always with their words (Jake, 2026-12-22, could not find Goals): on the outer display the titles fit once
            // their symbols are dropped, and with larger text they take two lines.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: Theme.Space.large) { records; Spacer(minLength: 0); editing }.labelStyle(.titleAndIcon)
                HStack(spacing: Theme.Space.large) { records; Spacer(minLength: 0); editing }.labelStyle(.titleOnly)
                VStack(alignment: .leading, spacing: Theme.Space.small) {
                    HStack(spacing: Theme.Space.large) { records }
                    HStack(spacing: Theme.Space.large) { editing }
                }
                .labelStyle(.titleOnly)
            }
            .font(.label)
            .buttonStyle(.borderless)
            if showDetails {
                if hasGoals, entry.mosaic == nil, entry.goals.count > 1 {
                    FilterGoalsList(entry: entry)
                }
                details(timing)
                if plan.entries.count > 1 {
                    let standby = plan.isStandby(entry)
                    Button(standby ? "Make it a main target" : "Make it the standby", systemImage: standby ? "star" : "hourglass") {
                        model.setStandby(!standby, entry: entry.id, plan: plan.id)
                    }
                    .font(.label).buttonStyle(.borderless)
                    if !standby {
                        Text("A standby is shot only in hours the other targets can't use.").noteText()
                    }
                }
            }
        }
        .padding(.vertical, Theme.Space.tight)
        .motion(value: showDetails)
        .sheet(isPresented: $showLog) { HourLogSheet(planID: plan.id, entryID: entry.id) }
        #if targetEnvironment(simulator)
        .task { if UserDefaults.standard.bool(forKey: "planGoals"), plan.entries.first?.id == entry.id { showGoals = true } }
        #endif
        .sheet(isPresented: $showGoals) { FilterGoalsSheet(planID: plan.id, entryID: entry.id) }
    }

    /// A row that holds a stepper is at least this tall: on the phone a stepper beside a one-line label is drawn taller
    /// than the row it reports, and ran into the lines above and below (build 253.1).
    static let stepperRow: CGFloat = 44

    /// One filter of a project with hour goals or several filters: its name (a menu when there are several), a bar and
    /// hours captured of hours wanted (hours logged without a goal), then that night's hours with it.
    @ViewBuilder private func filterRows(_ f: ImagingFilter, hasGoals: Bool) -> some View {
        let night = model.logNight(), filters = entry.plannedFilters
        let wanted = entry.hourGoals?[f.rawValue] ?? 0
        let logged = entry.loggedHours(filter: f)
        HStack(spacing: Theme.Space.small) {
            if filters.count > 1 {
                Menu {
                    Picker("Filter", selection: Binding(get: { f }, set: { chosenFilter = $0 })) {
                        ForEach(filters) { g in
                            Text(hasGoals ? String(format: "%@ · %.2f of %.1f hours", g.rawValue, entry.loggedHours(filter: g),
                                                   entry.hourGoals?[g.rawValue] ?? 0)
                                 : String(format: "%@ · %.2f hours", g.rawValue, entry.loggedHours(filter: g))).tag(g)
                        }
                    }
                } label: {
                    HStack(spacing: Theme.Space.tight) {
                        Text(f.rawValue)
                        Image(systemName: "chevron.up.chevron.down").imageScale(.small)
                    }
                    .font(.label).lineLimit(1).fixedSize()
                }
                .accessibilityLabel("Filter shown: \(f.rawValue)")
            } else {
                Text(f.rawValue).font(.label).foregroundStyle(.secondary).lineLimit(1).fixedSize()
            }
            if hasGoals {
                ProgressView(value: min(logged, wanted), total: max(wanted, 0.01))
                    .tint(logged >= wanted - 1e-9 ? Theme.good : Theme.accent)
                    .frame(minWidth: 24)
                Button { showGoals = true } label: {
                    Text("\(logged, specifier: "%.2f") of \(wanted, specifier: "%.1f") hours").font(.value)
                        .lineLimit(1).fixedSize()
                }
                .buttonStyle(.borderless)
                .accessibilityHint("Changes the hour goals")
            } else {
                Text("\(logged, specifier: "%.2f") hours logged").font(.value).foregroundStyle(.secondary).lineLimit(1)
                Spacer(minLength: 0)
            }
        }
        Stepper(value: Binding(get: { entry.hours(on: night, filter: f) },
                               set: { model.logHours($0, plan: plan.id, entry: entry.id, filter: f) }),
                in: 0...14, step: 0.25) {
            Text("\(model.logNightLabel) with \(f.rawValue): \(entry.hours(on: night, filter: f), specifier: "%.2f") hours")
                .font(.value).lineLimit(1).minimumScaleFactor(0.8)
        }
        .frame(minHeight: Self.stepperRow)
    }

    /// "D1 · 9:40 PM to 1:15 AM · 3.5 hours", or why there is no block tonight.
    private func windowText(_ timing: EntryTiming?, filter: ImagingFilter) -> String {
        if timing?.dropped == .standby { return "\(filter.rawValue) · not needed tonight" }
        if let dropped = timing?.dropped { return "\(filter.rawValue) · dropped tonight: \(dropped.label)" }
        if let t = timing, let s = t.start, let e = t.end {
            return "\(filter.rawValue) · " + (t.past ? "done earlier, " : "") + "\(model.time(s)) to \(model.time(e)) · \(Scorer.formatHours(t.hours))"
        }
        return "\(filter.rawValue) · working out tonight's times…"
    }

    /// Copy coordinates (the target page's "Copy both" text) and the hours log (audit F9).
    @ViewBuilder private var records: some View {
        let nights = entry.logsByNight.count
        Group {
            if let t = model.target(entry.targetID) {
                Button {
                    let p = CoordinateFormat.position(of: t, jnow: false)
                    UIPasteboard.general.string = "RA \(CoordinateFormat.ra(p.ra))  Dec \(CoordinateFormat.dec(p.dec))"
                    copied = true
                    Task {
                        try? await Task.sleep(for: .seconds(1.5))
                        copied = false
                    }
                } label: {
                    Label { Text(copied ? "Copied" : "Coordinates") } icon: { CopySymbol(copied: copied) }
                }
                .accessibilityLabel("Copy coordinates, J2000")
            }
            Button { showLog = true } label: {
                Label(nights == 0 ? "Hours log" : "Hours log, \(nights)", systemImage: "list.bullet.rectangle")
            }
            .accessibilityLabel("Hours log: \(nights) \(nights == 1 ? "night" : "nights")")
        }
    }

    /// The goals editor and Details.
    private var editing: some View {
        Group {
            // On every entry, goals or not (Jake, 2026-12-22): a plan kept for a number of nights starts without any.
            Button { showGoals = true } label: { Label("Goals", systemImage: "slider.horizontal.3") }
                .accessibilityLabel("Hour goals")
            Button { showDetails.toggle() } label: {
                Label(showDetails ? "Less" : "Details", systemImage: showDetails ? "chevron.up" : "chevron.down")
            }
        }
    }

    /// Audit F8: what goes into the ASIAIR for this block, and around it.
    @ViewBuilder private func details(_ timing: EntryTiming?) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            if let t = model.target(entry.targetID) {
                let p = CoordinateFormat.position(of: t, jnow: false)
                Text("J2000 \(CoordinateFormat.ra(p.ra)), \(CoordinateFormat.dec(p.dec))").textSelection(.enabled)
            }
            if let t = timing, t.dropped == nil {
                if let a = t.startAltitude, let b = t.endAltitude {
                    Text(String(format: "Altitude %.0f° at the start, %.0f° at the end", a, b)
                         + (t.meanAltitude.map { String(format: ", mean %.0f°", $0) } ?? ""))
                }
                if let flip = t.flip { Text("Meridian flip about \(model.time(flip))") }
                if let sep = t.moonSeparation { Text(String(format: "Moon %.0f° away", sep)) }
            }
            if let h = timing?.horizon { Text(horizonText(h)) }
            if let tomorrow = model.tonightPlan?.planID == plan.id ? model.tonightPlan?.tomorrowTiming(entry.id) : nil {
                Text(tomorrowText(tomorrow))
            }
        }
        .font(.note.monospacedDigit()).foregroundStyle(.secondary)
    }

    /// "Clears your horizon 9:40 PM, leaves 3:15 AM" (audit F8).
    private func horizonText(_ h: HorizonWindow) -> String {
        switch (h.clears, h.leaves) {
        case (nil, nil): "Above your horizon all night"
        case (let c?, nil): "Clears your horizon \(model.time(c)), up until dawn"
        case (nil, let l?): "Up at dark, leaves your horizon \(model.time(l))"
        case (let c?, let l?): "Clears your horizon \(model.time(c)), leaves \(model.time(l))"
        }
    }

    private func tomorrowText(_ t: EntryTiming) -> String {
        if let s = t.start, let e = t.end { return "Tomorrow: \(model.time(s)) to \(model.time(e))" }
        return "Tomorrow: " + (t.dropped?.tomorrowLabel ?? "no block")
    }
}

/// Every filter of an entry's hour goals in one aligned block: the filter, a bar and hours captured of hours wanted.
/// Shown for a mosaic (which logs by panel) and under Details; the editor for the filters and hours opens from the
/// entry's Goals button.
struct FilterGoalsList: View {
    let entry: PlanEntry

    var body: some View {
        Grid(alignment: .leading, horizontalSpacing: Theme.Space.small, verticalSpacing: Theme.Space.tight) {
            ForEach(entry.goals.map { $0.filter }, id: \.self) { f in
                let wanted = entry.hourGoals?[f.rawValue] ?? 0
                let logged = entry.loggedHours(filter: f)
                GridRow {
                    // The filter names and the hours take their own width; the bars share what is left and line up.
                    Text(f.rawValue).font(.label).foregroundStyle(.secondary).lineLimit(1).fixedSize()
                        .accessibilityHidden(true)
                    ProgressView(value: min(logged, wanted), total: max(wanted, 0.01))
                        .tint(logged >= wanted - 1e-9 ? Theme.good : Theme.accent)
                        .frame(minWidth: 24)
                        .accessibilityHidden(true)
                    Text("\(logged, specifier: "%.2f") of \(wanted, specifier: "%.1f") hours").font(.value)
                        .lineLimit(1).fixedSize()
                        .gridColumnAlignment(.trailing)
                        .accessibilityLabel(String(format: "%@: %.2f of %.1f hours", f.rawValue, logged, wanted))
                }
            }
        }
    }
}

/// Choose the project's filters and the hours wanted with each (Jake, 2026-12-16).
struct FilterGoalsSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let planID: UUID
    let entryID: UUID

    var body: some View {
        NavigationStack {
            List {
                if let plan = model.userLog.plans.first(where: { $0.id == planID }),
                   let entry = plan.entries.first(where: { $0.id == entryID }) {
                    Section {
                        ForEach(SNRModel.displayOrder.filter { f in
                            model.settings.filtersInWheel.contains(f) || entry.hourGoals?[f.rawValue] != nil
                                || entry.loggedHours(filter: f) > 0
                        }) { f in
                            let goal = entry.goals.first { $0.filter == f }?.hours
                            let isOnlyGoal = goal != nil && entry.goals.count == 1
                            Toggle(isOn: Binding(get: { goal != nil }, set: { on in
                                change { e in
                                    if on {
                                        e.startGoals(with: f) { model.suggestedGoal(entry, filter: $0, rigID: plan.rigID) }
                                    } else {
                                        e.setGoal(nil, for: f)
                                    }
                                }
                            })) {
                                VStack(alignment: .leading) {
                                    Text(f.rawValue)
                                    Text(String(format: "%.2f hours captured", entry.loggedHours(filter: f)))
                                        .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                                }
                            }
                            .disabled(isOnlyGoal)
                            if let goal {
                                Stepper(value: Binding(get: { goal }, set: { h in change { $0.setGoal(h, for: f) } }),
                                        in: 0.5...300, step: 0.5) {
                                    Text("\(f.rawValue): \(goal, specifier: "%.1f") hours wanted").monospacedDigit()
                                }
                            }
                        }
                    } header: {
                        Text(entry.displayName)
                    } footer: {
                        Text(footer(entry))
                    }
                    // A plan kept until its hours are reached needs a goal.
                    if !entry.goals.isEmpty, !plan.untilGoals {
                        Section {
                            Button("Remove hour goals", systemImage: "xmark.circle") { change { $0.clearGoals() } }
                        } footer: {
                            Text("Logged hours and the filters stay.")
                        }
                    }
                }
            }
            .appBackground()
            .navigationTitle("Hour goals")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
    }

    private func footer(_ entry: PlanEntry) -> String {
        if entry.goals.isEmpty {
            return entry.plannedFilters.count > 1
                ? "No hour goals yet. Switch a filter on to set them; \(entry.plannedFilters.words) each get one."
                : "No hour goals yet. Switch a filter on to set one."
        }
        let start = "Only filters with a goal are shot. A new one starts at 10 hours or what you last set."
        return entry.mosaic == nil ? start : "Hours are totals over all panels. " + start
    }

    private func change(_ edit: (inout PlanEntry) -> Void) {
        model.updatePlan(planID) { p in
            guard let i = p.entries.firstIndex(where: { $0.id == entryID }) else { return }
            edit(&p.entries[i])
        }
    }
}

/// "6.5 of 12 hours wanted", with a bar.
struct ProgressLine: View {
    let logged: Double
    let goal: Double?
    let level: ResultLevel

    var body: some View {
        if let goal, goal > 0 {
            HStack(spacing: Theme.Space.small) {
                ProgressView(value: min(logged, goal), total: goal)
                    .tint(logged >= goal ? Theme.good : Theme.accent)
                Text(String(format: "%.1f of %.1f hours", logged, goal)).font(.value)
            }
            .accessibilityElement(children: .combine)
        } else {
            Text(String(format: "%.2f hours logged", logged)).font(.value).foregroundStyle(.secondary)
        }
    }
}

extension ResultLevel {
    var label: String {
        switch self {
        case .usable: "Usable"
        case .clean: "Clean"
        case .deep: "Deep"
        }
    }
}

/// Spec, Plan view: sunset to sunrise with twilight bands, the Moon's altitude, cloud as a shaded strip,
/// and one coloured block per target.
struct PlanTimeline: View {
    @Environment(AppModel.self) private var model
    let plan: Plan

    /// Numbered neutral tints (aesthetics audit A2): the timeline no longer has a palette of its own.
    static func color(for index: Int) -> Color { Theme.planTint(index) }

    var body: some View {
        let feed = model.feed
        let tonight = model.tonightPlan?.planID == plan.id ? model.tonightPlan : nil
        let timings = tonight?.timings ?? []
        let curves = altitudeCurves(tonight)
        VStack(alignment: .leading, spacing: Theme.Space.small) {
            Chart {
                // The dark window, washed the same way as on Tonight's chart (aesthetics audit E2); the clear ends
                // are twilight.
                if let dark = feed?.darkStart, let dawn = feed?.darkEnd {
                    RectangleMark(xStart: .value("Start", dark), xEnd: .value("End", dawn),
                                  yStart: .value("Bottom", -20), yEnd: .value("Top", 100))
                        .foregroundStyle(Theme.Series.nightWash)
                }
                // Audit F8: each target's altitude through the night, in its block colour.
                ForEach(curves, id: \.id) { c in
                    ForEach(c.points, id: \.date) { p in
                        LineMark(x: .value("Time", p.date), y: .value("Altitude", p.altitude),
                                 series: .value("Target", c.id))
                            .foregroundStyle(Self.color(for: c.index).opacity(0.7))
                            .lineStyle(Theme.Series.thinLine)
                    }
                }
                ForEach(feed?.cloud ?? [], id: \.date) { p in
                    RectangleMark(xStart: .value("Hour", p.date), xEnd: .value("Hour end", p.date.addingTimeInterval(3600)),
                                  yStart: .value("Cloud bottom", 93), yEnd: .value("Cloud top", 100))
                        .foregroundStyle(Theme.Series.cloud.opacity(min(p.value / 100, 1) * 0.9))
                }
                ForEach(Array(plan.entries.enumerated()), id: \.element.id) { i, e in
                    if let t = timings.first(where: { $0.entryID == e.id }), let s = t.start, let end = t.end {
                        RectangleMark(xStart: .value("Start", s), xEnd: .value("End", end),
                                      yStart: .value("Block bottom", -18), yEnd: .value("Block top", -4))
                            .foregroundStyle(t.past ? Theme.Series.done : Self.color(for: i))
                            .annotation(position: .overlay) {
                                // The entry's number always fits; the name joins it when the block is wide enough,
                                // instead of being cut to "L…" (aesthetics audit F1).
                                ViewThatFits(in: .horizontal) {
                                    Text("\(i + 1) \(e.targetName)")
                                    Text("\(i + 1)")
                                }
                                .font(.axis.bold()).foregroundStyle(.black).lineLimit(1)
                            }
                    }
                }
                ForEach(feed?.moonCurve ?? [], id: \.date) { p in
                    LineMark(x: .value("Time", p.date), y: .value("Moon altitude", max(p.value, 0)),
                             series: .value("Target", "Moon"))
                        .foregroundStyle(Theme.Series.moon)
                        .lineStyle(Theme.Series.moonLine)
                }
                if let from = tonight?.from {
                    RuleMark(x: .value("Now", from))
                        .foregroundStyle(Theme.Series.rule)
                        .lineStyle(Theme.Series.ruleLine)
                }
            }
            .chartXScale(domain: (feed?.sunset ?? .now)...(feed?.sunrise ?? .now.addingTimeInterval(12 * 3600)))
            // The cloud strip sits above 90° so it clears the "90" axis label (aesthetics audit F1).
            .chartYScale(domain: -20...100)
            .nightAxes(values: [0, 30, 60, 90], timeZone: model.timeZone)   // site time, not the phone's (audit B19)
            .frame(height: Theme.Chart.full)
            ChartKey(items: [ChartKeyItem(.bar(Theme.planTint(0)), "Plan blocks, numbered"),
                             ChartKeyItem(.bar(Theme.Series.done), "Done"),
                             ChartKeyItem(.line(Theme.planTint(0).opacity(0.7)), "Target altitude"),
                             ChartKeyItem(.dashed(Theme.Series.moon), "Moon"),
                             ChartKeyItem(.bar(Theme.Series.cloud), "Cloud, top strip"),
                             ChartKeyItem(.wash(Theme.Series.nightWash), "Dark window")])
        }
    }
}

extension PlanTimeline {
    struct Curve {
        let id: String
        let index: Int
        let points: [Point]
    }

    struct Point {
        let date: Date
        let altitude: Double
    }

    /// Altitude every 15 minutes for each entry with a track tonight, above the horizon line only.
    func altitudeCurves(_ tonight: AppModel.TonightPlan?) -> [Curve] {
        guard let tonight else { return [] }
        return plan.entries.enumerated().compactMap { i, e in
            guard let track = tonight.tracks.first(where: { $0.targetID == e.targetID }) else { return nil }
            let n = min(track.altitude.count, tonight.steps.count)
            let points = stride(from: 0, to: n, by: 3).map { Point(date: tonight.steps[$0], altitude: max(track.altitude[$0], 0)) }
            return Curve(id: e.id.uuidString, index: i, points: points)
        }
    }
}

/// The morning reminder on the Plan tab (audit F9): last night was usable with blocks planned, and nothing is logged.
struct LogReminderBanner: View {
    @Environment(AppModel.self) private var model
    let record: LogReminder.Record

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label("Nothing logged for last night", systemImage: "bell.badge").font(.callout.bold())
            Text("The forecast was \(record.level.rawValue) and this plan had targets scheduled. "
                 + (model.logNightLabel == "Last night" ? "Log them with the steppers below or each entry's Hours log."
                                                         : "Add them in each entry's Hours log."))
                .font(.caption).foregroundStyle(.secondary)
            Button("Nothing captured", systemImage: "xmark.circle") { model.dismissLogReminder() }
                .buttonStyle(.borderless).font(.callout)
        }
        .padding(.vertical, 4)
    }
}
