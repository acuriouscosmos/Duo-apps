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

    var body: some View {
        GeometryReader { proxy in
            let insets = proxy.safeAreaInsets
            let full = CGSize(width: proxy.size.width + insets.leading + insets.trailing,
                              height: proxy.size.height + insets.top + insets.bottom)
            if horizontal == .regular, let plan = model.userLog.activePlan {
                HingeSplit(full: full, insets: insets) {
                    NavigationStack {
                        List { header(plan); timelineSection(plan) }
                            .navigationDestination(for: String.self) { TargetDetailView(id: $0) }
                            .navigationTitle("Plan")
                            .rigSubtitle(model, night: false)
                            .toolbar { toolbar }
                    }
                } second: {
                    NavigationStack {
                        List { entriesSection(plan); otherPlansSection }
                            .navigationDestination(for: String.self) { TargetDetailView(id: $0) }
                            .navigationTitle(plan.name)
                            .navigationBarTitleDisplayMode(.inline)
                    }
                }
            } else {
                NavigationStack {
                    List {
                        if let plan = model.userLog.activePlan {
                            header(plan)
                            timelineSection(plan)
                            entriesSection(plan)
                        } else {
                            emptyState
                        }
                        otherPlansSection
                    }
                    .navigationDestination(for: String.self) { TargetDetailView(id: $0) }
                    .navigationTitle("Plan")
                    .rigSubtitle(model, night: false)
                    .toolbar { toolbar }
                }
            }
        }
        .sheet(isPresented: $showBuilder, onDismiss: finishReplacedPlan) { PlanBuilderSheet() }
        .sheet(isPresented: $showHandBuilt) { HandPlanSheet() }
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .topBarLeading) { RigPicker() }
        ToolbarItem(placement: .topBarTrailing) {
            Menu {
                Button("Build tonight's best plan", systemImage: "wand.and.stars") { showBuilder = true }
                Button("Build by hand", systemImage: "list.number") { showHandBuilt = true }
            } label: {
                Label("New plan", systemImage: "plus")
            }
        }
    }

    private var emptyState: some View {
        Section {
            VStack(alignment: .leading, spacing: 10) {
                Text("No active plan").font(.headline)
                Text("A plan is one to four targets in order, kept until the hours you want are captured (or for a number of nights). Each night the app re-times the hand-offs for the same order.")
                    .font(.callout).foregroundStyle(.secondary)
                Button("Build tonight's best plan", systemImage: "wand.and.stars") { showBuilder = true }
                    .buttonStyle(.borderedProminent)
                Button("Build by hand", systemImage: "list.number") { showHandBuilt = true }
                    .buttonStyle(.bordered)
            }
            .padding(.vertical, 6)
        }
    }

    private func header(_ plan: Plan) -> some View {
        let night = plan.nightNumber(of: model.nightDay(0), timeZone: model.timeZone)
        let done = plan.untilGoals ? plan.entries.allSatisfy(\.goalsMet) : plan.entries.allSatisfy { e in
            model.goalHours(e, rigID: plan.rigID).map { model.userLog.loggedHours(for: e.targetID) >= $0 } ?? false
        }
        let totals = plan.entries.reduce((logged: 0.0, goal: 0.0)) { acc, e in
            let p = e.goalProgress
            return (acc.logged + p.logged, acc.goal + p.goal)
        }
        return Section {
            if let reminder = model.dueLogReminder {
                LogReminderBanner(record: reminder)
            }
            if plan.untilGoals {
                LabeledContent("Night", value: "\(max(night, 1))")
                LabeledContent("Hours", value: String(format: "%.1f of %.1f hours", totals.logged, totals.goal))
                    .monospacedDigit()
            } else {
                LabeledContent("Night", value: night > plan.nights ? "Past its \(plan.nights) nights" : "\(night) of \(plan.nights)")
            }
            LabeledContent("Rig", value: plan.rigID)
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
            PlanControls(plan: plan)
        } header: {
            Text(plan.name)
        }
    }

    private func finishReplacedPlan() {
        defer { model.planBeingReplaced = nil }
        guard let old = model.planBeingReplaced, let active = model.userLog.activePlan, active.id != old else { return }
        model.updatePlan(old) { $0.status = .finished }
    }

    private func timelineSection(_ plan: Plan) -> some View {
        Section("Tonight") {
            PlanTimeline(plan: plan)
            FromNowToggle()
            FromNowNote()
        }
    }

    private func entriesSection(_ plan: Plan) -> some View {
        Section {
            ForEach(plan.entries) { entry in
                PlanEntryRow(plan: plan, entry: entry)
            }
            .onMove { from, to in model.updatePlan(plan.id) { $0.entries.move(fromOffsets: from, toOffset: to) } }
            .onDelete { offsets in model.updatePlan(plan.id) { $0.entries.remove(atOffsets: offsets) } }
        } header: {
            HStack {
                Text("Entries in order")
                Spacer()
                EditButton().font(.caption)
            }
        } footer: {
            Text("Hours logged here count for tonight's night and stay with the target in the Logbook, also after it leaves the plan. Add targets from their pages (Add to plan).")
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
            .confirmationDialog("Delete this plan?", isPresented: Binding(get: { planToDelete != nil },
                                                                          set: { if !$0 { planToDelete = nil } }),
                                titleVisibility: .visible, presenting: planToDelete) { plan in
                Button("Delete \(plan.name)", role: .destructive) { model.deletePlan(plan.id) }
                Button("Cancel", role: .cancel) {}
            } message: { plan in
                Text(DeletePlanText.message(plan))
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

/// Name, how long it's kept, and status of a plan.
struct PlanControls: View {
    @Environment(AppModel.self) private var model
    let plan: Plan
    @State private var renaming = false
    @State private var name = ""
    @State private var confirmingDelete = false
    @State private var copiedForASIAIR = false

    var body: some View {
        // The ASIAIR's Plan → Import box takes this text (Jake, 2026-12-19); mosaics go in as one row per panel.
        Button(copiedForASIAIR ? "Copied: paste into the ASIAIR's Plan, Import" : "Copy plan for the ASIAIR",
               systemImage: copiedForASIAIR ? "checkmark" : "doc.on.clipboard") {
            UIPasteboard.general.string = model.asiairText(plan)
            copiedForASIAIR = true
        }
        KeepUntilPicker(untilHours: Binding(get: { plan.untilGoals },
                                            set: { model.setKeepUntilGoals($0, plan: plan.id) }))
        if !plan.untilGoals {
            Stepper("Keep for \(plan.nights) nights", value: Binding(
                get: { plan.nights }, set: { n in model.updatePlan(plan.id) { $0.nights = n } }), in: 1...30)
        }
        HStack {
            Button("Rename") { name = plan.name; renaming = true }
            Spacer()
            Button("Pause") { model.updatePlan(plan.id) { $0.status = .paused } }
            Spacer()
            Button("Finish") { model.updatePlan(plan.id) { $0.status = .finished } }
            Spacer()
            Button("Delete", role: .destructive) { confirmingDelete = true }
        }
        .buttonStyle(.borderless)
        .confirmationDialog("Delete this plan?", isPresented: $confirmingDelete, titleVisibility: .visible) {
            Button("Delete \(plan.name)", role: .destructive) { model.deletePlan(plan.id) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(DeletePlanText.message(plan))
        }
        .alert("Plan name", isPresented: $renaming) {
            TextField("Name", text: $name)
            Button("Save") { model.updatePlan(plan.id) { $0.name = name } }
            Button("Cancel", role: .cancel) {}
        }
    }
}

/// One entry: times tonight (or why it's dropped), coordinates with copy, block facts, progress and logging.
struct PlanEntryRow: View {
    @Environment(AppModel.self) private var model
    let plan: Plan
    let entry: PlanEntry
    @State private var copied = false
    @State private var showLog = false

    var body: some View {
        let timing = model.tonightPlan?.planID == plan.id ? model.tonightPlan?.timing(entry.id) : nil
        let dropped = timing?.dropped
        let progress = model.progress(entry, rigID: plan.rigID)
        let hasGoals = !entry.goals.isEmpty
        let tonightFilter = model.filterTonight(entry)
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Circle().fill(PlanTimeline.color(for: plan.entries.firstIndex(of: entry) ?? 0)).frame(width: 10, height: 10)
                NavigationLink(value: entry.targetID) {
                    Text(entry.displayName).font(.headline)
                }
                Text("with \(hasGoals ? tonightFilter.rawValue : entry.filter.rawValue)").foregroundStyle(.secondary)
            }
            if let dropped {
                Text("Dropped tonight: \(dropped.label)").font(.callout).foregroundStyle(.secondary)
            } else if let t = timing, let s = t.start, let e = t.end {
                Text((t.past ? "Done earlier: " : "") + "\(model.time(s)) to \(model.time(e)) · \(Scorer.formatHours(t.hours))")
                    .font(.callout.monospacedDigit())
                // Audit F8: what goes into the ASIAIR for this block.
                VStack(alignment: .leading, spacing: 2) {
                    if let a = t.startAltitude, let b = t.endAltitude {
                        Text(String(format: "Altitude %.0f° at the start, %.0f° at the end", a, b)
                             + (t.meanAltitude.map { String(format: ", mean %.0f°", $0) } ?? ""))
                    }
                    if let flip = t.flip { Text("Meridian flip about \(model.time(flip))") }
                    if let sep = t.moonSeparation { Text(String(format: "Moon %.0f° away", sep)) }
                }
                .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            } else {
                Text("Working out tonight's times…").font(.caption).foregroundStyle(.secondary)
            }
            if let h = timing?.horizon {
                Text(horizonText(h)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            }
            if let tomorrow = model.tonightPlan?.planID == plan.id ? model.tonightPlan?.tomorrowTiming(entry.id) : nil {
                Text(tomorrowText(tomorrow)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            }
            if let t = model.target(entry.targetID) {
                let p = CoordinateFormat.position(of: t, jnow: false)
                Button {
                    UIPasteboard.general.string = "RA \(CoordinateFormat.ra(p.ra))  Dec \(CoordinateFormat.dec(p.dec))"
                    copied = true
                } label: {
                    Label("Right ascension \(CoordinateFormat.ra(p.ra)), declination \(CoordinateFormat.dec(p.dec))",
                          systemImage: copied ? "checkmark" : "doc.on.doc")
                        .font(.caption.monospacedDigit())
                }
                .buttonStyle(.borderless)
            }
            if hasGoals {
                FilterGoalsList(plan: plan, entry: entry)
            } else {
                ProgressLine(logged: progress.logged, goal: progress.goal, level: entry.goal)
            }
            if entry.mosaic != nil {
                Text("\(model.logNightLabel): \(entry.hours(on: model.logNight()), specifier: "%.2f") hours captured over all panels")
                    .font(.callout.monospacedDigit())
                MosaicPanelsList(plan: plan, entry: entry, timing: timing)
            } else if !hasGoals {
                // Code audit C5: the stepper sets the entry's own filter only; a night's hours with another filter
                // (added in the hours log) are left alone.
                Stepper(value: Binding(get: { entry.hours(on: model.logNight(), filter: entry.filter) },
                                       set: { model.logHours($0, plan: plan.id, entry: entry.id, filter: entry.filter) }),
                        in: 0...14, step: 0.25) {
                    Text("\(model.logNightLabel) with \(entry.filter.rawValue): \(entry.hours(on: model.logNight(), filter: entry.filter), specifier: "%.2f") hours")
                        .font(.callout.monospacedDigit())
                }
            }
            // Audit F9: every night's hours, editable, with subs × seconds and panel totals.
            Button("Hours log: \(entry.logsByNight.count) \(entry.logsByNight.count == 1 ? "night" : "nights")",
                   systemImage: "list.bullet.rectangle") { showLog = true }
                .buttonStyle(.borderless).font(.callout)
        }
        .opacity(dropped == nil && timing?.past != true ? 1 : 0.55)
        .padding(.vertical, 4)
        .sheet(isPresented: $showLog) { HourLogSheet(planID: plan.id, entryID: entry.id) }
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

/// An entry's hour goals: per filter, hours captured of hours wanted with a bar, tonight's hours with that filter
/// (single targets; mosaics log by panel), and the editor for the project's filters and hours.
struct FilterGoalsList: View {
    @Environment(AppModel.self) private var model
    let plan: Plan
    let entry: PlanEntry
    @State private var editing = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(entry.goals.map { $0.filter }, id: \.self) { f in
                let wanted = entry.hourGoals?[f.rawValue] ?? 0
                let logged = entry.loggedHours(filter: f)
                VStack(alignment: .leading, spacing: 3) {
                    ProgressView(value: min(logged, wanted), total: max(wanted, 0.01))
                        .tint(logged >= wanted - 1e-9 ? Theme.good : Theme.accent)
                    Text("\(f.rawValue): \(logged, specifier: "%.2f") of \(wanted, specifier: "%.1f") hours")
                        .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    if entry.mosaic == nil {
                        let night = model.logNight()
                        Stepper(value: Binding(get: { entry.hours(on: night, filter: f) },
                                               set: { model.logHours($0, plan: plan.id, entry: entry.id, filter: f) }),
                                in: 0...14, step: 0.25) {
                            Text("\(model.logNightLabel) with \(f.rawValue): \(entry.hours(on: night, filter: f), specifier: "%.2f") hours")
                                .font(.callout.monospacedDigit())
                        }
                    }
                }
            }
            Button("Filters and hours", systemImage: "slider.horizontal.3") { editing = true }
                .buttonStyle(.borderless).font(.callout)
        }
        .sheet(isPresented: $editing) { FilterGoalsSheet(planID: plan.id, entryID: entry.id) }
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
                            let goal = entry.hourGoals?[f.rawValue]
                            let isOnlyGoal = goal != nil && entry.goals.count == 1
                            Toggle(isOn: Binding(get: { goal != nil }, set: { on in
                                let hours = on ? model.suggestedGoal(entry, filter: f, rigID: plan.rigID) : nil
                                change { $0.setGoal(hours, for: f) }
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
                        Text(entry.mosaic == nil ? "New filters start at 10 hours; set what you want."
                             : "Hours are totals over all panels. New filters start at 10 hours; set what you want.")
                    }
                }
            }
            .navigationTitle("Filters and hours")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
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
        VStack(alignment: .leading, spacing: 3) {
            if let goal, goal > 0 {
                ProgressView(value: min(logged, goal), total: goal)
                    .tint(logged >= goal ? Theme.good : Theme.accent)
                Text(String(format: "%.1f of %.1f hours wanted", logged, goal))
                    .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            } else {
                Text(String(format: "%.2f hours logged", logged)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            }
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
        VStack(alignment: .leading, spacing: 6) {
            Chart {
                // Audit F8: each target's altitude through the night, in its block colour.
                ForEach(curves, id: \.id) { c in
                    ForEach(c.points, id: \.date) { p in
                        LineMark(x: .value("Time", p.date), y: .value("Altitude", p.altitude),
                                 series: .value("Target", c.id))
                            .foregroundStyle(Self.color(for: c.index).opacity(0.7))
                            .lineStyle(StrokeStyle(lineWidth: 1.2))
                    }
                }
                if let sunset = feed?.sunset, let dark = feed?.darkStart {
                    RectangleMark(xStart: .value("Start", sunset), xEnd: .value("End", dark),
                                  yStart: .value("Bottom", -20), yEnd: .value("Top", 100))
                        .foregroundStyle(.blue.opacity(0.15))
                }
                if let dawn = feed?.darkEnd, let sunrise = feed?.sunrise {
                    RectangleMark(xStart: .value("Start", dawn), xEnd: .value("End", sunrise),
                                  yStart: .value("Bottom", -20), yEnd: .value("Top", 100))
                        .foregroundStyle(.blue.opacity(0.15))
                }
                ForEach(feed?.cloud ?? [], id: \.date) { p in
                    RectangleMark(xStart: .value("Hour", p.date), xEnd: .value("Hour end", p.date.addingTimeInterval(3600)),
                                  yStart: .value("Cloud bottom", 93), yEnd: .value("Cloud top", 100))
                        .foregroundStyle(.gray.opacity(min(p.value / 100, 1) * 0.9))
                }
                ForEach(Array(plan.entries.enumerated()), id: \.element.id) { i, e in
                    if let t = timings.first(where: { $0.entryID == e.id }), let s = t.start, let end = t.end {
                        RectangleMark(xStart: .value("Start", s), xEnd: .value("End", end),
                                      yStart: .value("Block bottom", -18), yEnd: .value("Block top", -4))
                            .foregroundStyle(t.past ? Color.gray.opacity(0.5) : Self.color(for: i))
                            .annotation(position: .overlay) {
                                // The entry's number always fits; the name joins it when the block is wide enough,
                                // instead of being cut to "L…" (aesthetics audit F1).
                                ViewThatFits(in: .horizontal) {
                                    Text("\(i + 1) \(e.targetName)")
                                    Text("\(i + 1)")
                                }
                                .font(.caption2.bold()).foregroundStyle(.black).lineLimit(1)
                            }
                    }
                }
                ForEach(feed?.moonCurve ?? [], id: \.date) { p in
                    LineMark(x: .value("Time", p.date), y: .value("Moon altitude", max(p.value, 0)),
                             series: .value("Target", "Moon"))
                        .foregroundStyle(.gray)
                        .lineStyle(StrokeStyle(lineWidth: 1.5, dash: [4, 3]))
                }
                if let from = tonight?.from {
                    RuleMark(x: .value("Now", from))
                        .foregroundStyle(.white.opacity(0.7))
                        .lineStyle(StrokeStyle(lineWidth: 1, dash: [2, 2]))
                }
            }
            .chartXScale(domain: (feed?.sunset ?? .now)...(feed?.sunrise ?? .now.addingTimeInterval(12 * 3600)))
            // The cloud strip sits above 90° so it clears the "90" axis label (aesthetics audit F1).
            .chartYScale(domain: -20...100)
            .chartYAxis { AxisMarks(values: [0, 30, 60, 90]) { AxisGridLine(); AxisValueLabel() } }
            .chartXAxis {
                AxisMarks(values: .stride(by: .hour, count: 2)) { _ in
                    AxisGridLine()
                    AxisValueLabel(format: .dateTime.hour(), centered: false)
                }
            }
            .chartLegend(.hidden)
            .frame(height: Theme.Chart.full)
            .environment(\.timeZone, model.timeZone)   // site time, not the phone's (audit B19)
            Text("Blocks: numbered in plan order, grey once done (From now). Thin lines: each target's altitude in degrees. Dashed line: Moon altitude. Top strip: cloud, darker is cloudier. Shaded ends: twilight.")
                .font(.caption2).foregroundStyle(.secondary)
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
