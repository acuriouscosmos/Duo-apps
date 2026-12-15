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
                    .toolbar { toolbar }
                }
            }
        }
        .sheet(isPresented: $showBuilder) { PlanBuilderSheet() }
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
                Text("A plan is one to four targets in order, kept for several nights. Each night the app re-times the hand-offs for the same order.")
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
        let done = plan.entries.allSatisfy { e in
            model.goalHours(e, rigID: plan.rigID).map { model.userLog.loggedHours(for: e.targetID) >= $0 } ?? false
        }
        return Section {
            LabeledContent("Night", value: night > plan.nights ? "Past its \(plan.nights) nights" : "\(night) of \(plan.nights)")
            LabeledContent("Rig", value: plan.rigID)
            if plan.rigID != model.rig.id {
                Text("Built for the \(plan.rigID); the list is ranked for the \(model.rig.id).")
                    .font(.footnote).foregroundStyle(.orange)
            }
            if plan.isOver(at: model.nightDay(0), timeZone: model.timeZone) || done {
                VStack(alignment: .leading, spacing: 6) {
                    Text(done ? "Every entry has reached its goal." : "This plan has run its nights.")
                        .font(.callout.bold())
                    Button("Build the next plan", systemImage: "wand.and.stars") {
                        model.updatePlan(plan.id) { $0.status = .finished }
                        showBuilder = true
                    }
                }
            }
            PlanControls(plan: plan)
        } header: {
            Text(plan.name)
        }
    }

    private func timelineSection(_ plan: Plan) -> some View {
        Section("Tonight") {
            PlanTimeline(plan: plan)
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
            Text("Hours logged here count for tonight's night. Add targets from their pages (Add to plan).")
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
                }
            }
        }
    }
}

/// Name, nights and status of a plan.
struct PlanControls: View {
    @Environment(AppModel.self) private var model
    let plan: Plan
    @State private var renaming = false
    @State private var name = ""

    var body: some View {
        Stepper("Keep for \(plan.nights) nights", value: Binding(
            get: { plan.nights }, set: { n in model.updatePlan(plan.id) { $0.nights = n } }), in: 1...30)
        HStack {
            Button("Rename") { name = plan.name; renaming = true }
            Spacer()
            Button("Pause") { model.updatePlan(plan.id) { $0.status = .paused } }
            Spacer()
            Button("Finish") { model.updatePlan(plan.id) { $0.status = .finished } }
        }
        .buttonStyle(.borderless)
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

    var body: some View {
        let timing = model.tonightPlan?.planID == plan.id ? model.tonightPlan?.timing(entry.id) : nil
        let dropped = timing?.dropped
        let logged = model.userLog.loggedHours(for: entry.targetID)
        let goal = model.goalHours(entry, rigID: plan.rigID)
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Circle().fill(PlanTimeline.color(for: plan.entries.firstIndex(of: entry) ?? 0)).frame(width: 10, height: 10)
                NavigationLink(value: entry.targetID) {
                    Text(entry.displayName).font(.headline)
                }
                Text("with \(entry.filter.rawValue)").foregroundStyle(.secondary)
            }
            if let dropped {
                Text("Dropped tonight: \(dropped.label)").font(.callout).foregroundStyle(.secondary)
            } else if let t = timing, let s = t.start, let e = t.end {
                Text("\(model.time(s)) to \(model.time(e)) · \(Scorer.formatHours(t.hours))")
                    .font(.callout.monospacedDigit())
                HStack(spacing: 12) {
                    if let alt = t.meanAltitude { Text(String(format: "Mean altitude %.0f°", alt)) }
                    if let sep = t.moonSeparation { Text(String(format: "Moon %.0f° away", sep)) }
                }
                .font(.caption).foregroundStyle(.secondary)
            } else {
                Text("Working out tonight's times…").font(.caption).foregroundStyle(.secondary)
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
            ProgressLine(logged: logged, goal: goal, level: entry.goal)
            if entry.mosaic != nil {
                Text("\(model.logNightLabel): \(entry.hours(on: model.logNight()), specifier: "%.2f") hours captured over all panels")
                    .font(.callout.monospacedDigit())
                MosaicPanelsList(plan: plan, entry: entry, timing: timing)
            } else {
                Stepper(value: Binding(get: { entry.hours(on: model.logNight()) },
                                       set: { model.logHours($0, plan: plan.id, entry: entry.id) }),
                        in: 0...14, step: 0.25) {
                    Text("\(model.logNightLabel): \(entry.hours(on: model.logNight()), specifier: "%.2f") hours captured")
                        .font(.callout.monospacedDigit())
                }
            }
        }
        .opacity(dropped == nil ? 1 : 0.55)
        .padding(.vertical, 4)
    }
}

/// "6.5 of about 12 hours for Clean", with a bar.
struct ProgressLine: View {
    let logged: Double
    let goal: Double?
    let level: ResultLevel

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            if let goal, goal > 0 {
                ProgressView(value: min(logged, goal), total: goal)
                    .tint(logged >= goal ? .green : .accentColor)
                Text(String(format: "%.1f", logged) + " of about \(Scorer.formatHours(goal)) for \(level.label)")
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

    static let palette: [Color] = [.orange, .cyan, .pink, .mint]
    static func color(for index: Int) -> Color { palette[index % palette.count] }

    var body: some View {
        let feed = model.feed
        let timings = model.tonightPlan?.planID == plan.id ? model.tonightPlan?.timings ?? [] : []
        VStack(alignment: .leading, spacing: 6) {
            Chart {
                if let sunset = feed?.sunset, let dark = feed?.darkStart {
                    RectangleMark(xStart: .value("Start", sunset), xEnd: .value("End", dark),
                                  yStart: .value("Bottom", -20), yEnd: .value("Top", 90))
                        .foregroundStyle(.blue.opacity(0.15))
                }
                if let dawn = feed?.darkEnd, let sunrise = feed?.sunrise {
                    RectangleMark(xStart: .value("Start", dawn), xEnd: .value("End", sunrise),
                                  yStart: .value("Bottom", -20), yEnd: .value("Top", 90))
                        .foregroundStyle(.blue.opacity(0.15))
                }
                ForEach(feed?.cloud ?? [], id: \.date) { p in
                    RectangleMark(xStart: .value("Hour", p.date), xEnd: .value("Hour end", p.date.addingTimeInterval(3600)),
                                  yStart: .value("Cloud bottom", 80), yEnd: .value("Cloud top", 90))
                        .foregroundStyle(.gray.opacity(min(p.value / 100, 1) * 0.9))
                }
                ForEach(Array(plan.entries.enumerated()), id: \.element.id) { i, e in
                    if let t = timings.first(where: { $0.entryID == e.id }), let s = t.start, let end = t.end {
                        RectangleMark(xStart: .value("Start", s), xEnd: .value("End", end),
                                      yStart: .value("Block bottom", -18), yEnd: .value("Block top", -4))
                            .foregroundStyle(Self.color(for: i))
                            .annotation(position: .overlay) {
                                Text(e.targetName).font(.caption2.bold()).foregroundStyle(.black).lineLimit(1)
                            }
                    }
                }
                ForEach(feed?.moonCurve ?? [], id: \.date) { p in
                    LineMark(x: .value("Time", p.date), y: .value("Moon altitude", max(p.value, 0)))
                        .foregroundStyle(.gray)
                        .lineStyle(StrokeStyle(lineWidth: 1.5, dash: [4, 3]))
                }
            }
            .chartXScale(domain: (feed?.sunset ?? .now)...(feed?.sunrise ?? .now.addingTimeInterval(12 * 3600)))
            .chartYScale(domain: -20...90)
            .chartYAxis { AxisMarks(values: [0, 30, 60, 90]) { AxisGridLine(); AxisValueLabel() } }
            .chartXAxis {
                AxisMarks(values: .stride(by: .hour, count: 2)) { _ in
                    AxisGridLine()
                    AxisValueLabel(format: .dateTime.hour(), centered: false)
                }
            }
            .frame(height: 200)
            Text("Blocks: one colour per target. Dashed line: Moon altitude in degrees. Top strip: cloud, darker is cloudier. Shaded ends: twilight.")
                .font(.caption2).foregroundStyle(.secondary)
        }
    }
}
