import PlannerCore
import SwiftUI

/// What the run planner's first page asks (run planner, Phase C).
nonisolated struct RunSetup: Equatable, Sendable {
    var rigID: String
    var nights = 30
    var kinds: Set<RunKind> = []
    /// Filters changed from the kind's own.
    var filters: [RunKind: ImagingFilter] = [:]
    var mineFirst = true

    static let spans = [14, 30, 60]

    func filter(_ kind: RunKind, wheel: Set<ImagingFilter>) -> ImagingFilter? {
        filters[kind].flatMap { wheel.contains($0) ? $0 : nil } ?? kind.standardFilter(available: wheel)
    }

    /// The ticked kinds with their filters.
    func ticked(wheel: Set<ImagingFilter>) -> [RunKind: ImagingFilter] {
        Dictionary(uniqueKeysWithValues: kinds.compactMap { k in filter(k, wheel: wheel).map { (k, $0) } })
    }
}

extension AppModel {
    /// Every target of the ticked kinds that frames on the rig, with the hours the sky allows it over the span.
    func runCandidates(_ setup: RunSetup) async -> RunCandidates {
        let sky = await seasonSky(), targets = catalog?.targets ?? []
        let rig = rigNamed(setup.rigID), settings = settings, options = estimateOptions
        return await Task.detached(priority: .userInitiated) {
            RunCandidates(targets: targets, kinds: setup.ticked(wheel: settings.filtersInWheel), sky: sky, nights: setup.nights,
                          rules: settings.moonRules, flags: settings.flags, mineFirst: setup.mineFirst) {
                PlanWeight.standingQuality($0, rig: rig, flag: settings.flags[$0.id], site: settings.site,
                                           estimatePenalty: settings.estimatePenalty, options: options)
            }
        }.value
    }

    /// The run as an ordinary plan that chooses its order each night. An entry takes the hour goals last set for its
    /// target when they include the run's filter, and the hours already logged; the app proposes no goals.
    func runPlan(_ setup: RunSetup, chosen: [RunCandidate], name: String) -> Plan {
        let rig = rigNamed(setup.rigID)
        let entries = chosen.map { c -> PlanEntry in
            let t = c.target
            let mosaic = settings.mosaicRigIDs.contains(rig.id) && t.majArcmin > rig.fovLongDeg * 60
                ? Mosaic.suggest(for: t, rig: rig).flatMap { $0.panels > 1 ? $0 : nil } : nil
            var e = PlanEntry(targetID: t.id, targetName: t.displayName, filter: c.filter, mosaic: mosaic)
            if let goals = userLog.rememberedGoals(for: t.id, rigID: rig.id, mosaic: mosaic), goals[c.filter.rawValue] != nil {
                e.hourGoals = goals
            }
            return e
        }
        let plan = Plan(name: name.isEmpty ? defaultRunName() : name, rigID: rig.id, entries: entries, firstNight: nightDay(0),
                        nights: setup.nights, keepUntilGoals: false, orderEachNight: true)
        // A plan in the log has its entries' hours filled from the targets' records.
        var log = userLog
        log.plans.append(plan)
        return log.plans.first { $0.id == plan.id } ?? plan
    }

    func defaultRunName() -> String { "Run from \(day(nightDay(0)))" }

    /// Saves the run and makes it the active plan.
    func saveRun(_ plan: Plan) {
        var log = userLog
        log.plans.append(plan)
        log.activate(plan.id)
        userLog = log
    }
}

/// "Plan a run by the Moon": what kind of run, the targets, then the run itself, saved as an ordinary plan.
struct RunPlannerView: View {
    enum Step: Hashable { case targets, run }

    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var setup: RunSetup
    @State private var path: [Step] = []
    @State private var found: RunCandidates?
    /// The setup `found` was worked out for: going back and forth without a change keeps the ticks.
    @State private var foundFor: RunSetup?
    @State private var chosen: [RunCandidate] = []

    init(rigID: String) {
        var start = RunSetup(rigID: rigID)
        // Launch argument -runScene setup | targets | run (CI screenshots): starts on that page with three kinds ticked.
        let scene = UserDefaults.standard.string(forKey: "runScene")
        if scene != nil { start.kinds = [.dark, .sulfurRich, .remnant] }
        _setup = State(initialValue: start)
        _path = State(initialValue: scene == "targets" ? [.targets] : scene == "run" ? [.targets, .run] : [])
    }

    var body: some View {
        NavigationStack(path: $path) {
            RunSetupPage(setup: $setup)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Next") { path = [.targets] }.disabled(setup.ticked(wheel: model.settings.filtersInWheel).isEmpty)
                    }
                }
                .navigationDestination(for: Step.self) { step in
                    switch step {
                    case .targets:
                        RunTargetsPage(setup: setup, found: found, chosen: $chosen)
                            .toolbar {
                                ToolbarItem(placement: .confirmationAction) {
                                    Button("Next") { path.append(.run) }.disabled(chosen.isEmpty)
                                }
                            }
                    case .run:
                        RunPage(setup: setup, found: found, chosen: $chosen) { dismiss() }
                    }
                }
        }
        .task(id: searchKey) {
            guard !path.isEmpty, foundFor != setup, model.catalog != nil else { return }
            found = nil
            chosen = []
            let made = await model.runCandidates(setup)
            guard !Task.isCancelled else { return }
            found = made
            foundFor = setup
            chosen = made.suggestion(apart: model.rigNamed(setup.rigID).fovShortDeg, mineFirst: setup.mineFirst)
        }
    }

    /// The search runs when the second page opens, and again if the setup changed since.
    private var searchKey: String { "\(path.isEmpty) \(model.catalog != nil) \(setup) \(model.seasonKey)" }
}

/// Step 1: rig, span, kinds with their filters.
struct RunSetupPage: View {
    @Environment(AppModel.self) private var model
    @Binding var setup: RunSetup

    var body: some View {
        let wheel = model.settings.filtersInWheel
        List {
            Section {
                Picker("Rig", selection: $setup.rigID) {
                    ForEach(model.settings.rigs) { Text($0.name).tag($0.id) }
                }
                Picker("Nights from tonight", selection: $setup.nights) {
                    ForEach(RunSetup.spans, id: \.self) { Text("\($0) nights").tag($0) }
                }
            }
            Section {
                ForEach(RunKind.allCases) { kind in kindRow(kind, wheel: wheel) }
            } header: {
                Text("Kinds of target")
            } footer: {
                Text(wheel.isEmpty ? "No filters in the wheel. Turn them on in Settings, Rigs and filters."
                     : "Tick one or more. Each filter keeps to its Moon rule.")
            }
            Section {
                Toggle("Start from My targets", isOn: $setup.mineFirst)
                InfoRow(text: Self.note)
            } footer: {
                Text("Your shortlisted and in progress targets come first.")
            }
        }
        .appBackground()
        .navigationTitle("Plan a run by the Moon")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func kindRow(_ kind: RunKind, wheel: Set<ImagingFilter>) -> some View {
        let on = setup.kinds.contains(kind)
        return HStack(spacing: Theme.Space.small) {
            Button {
                if on { setup.kinds.remove(kind) } else { setup.kinds.insert(kind) }
            } label: {
                HStack(spacing: Theme.Space.small) {
                    TickMark(on: on)
                    KindIcon(kind: kind.iconKind).foregroundStyle(.secondary).accessibilityHidden(true)
                    Text(kind.label)
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(on ? .isSelected : [])
            if on, let filter = setup.filter(kind, wheel: wheel) {
                Picker("Filter for \(kind.label)", selection: Binding(get: { filter }, set: { setup.filters[kind] = $0 })) {
                    ForEach(SNRModel.displayOrder.filter(wheel.contains)) { Text($0.rawValue).tag($0) }
                }
                .labelsHidden()
                .fixedSize()
            }
        }
        .frame(minHeight: 32)
    }

    private static let note = """
    A run is up to four targets over the coming nights, planned from the Moon and your horizon alone. Weather is left \
    out: every night counts as clear.

    Hydrogen-alpha rich means 50 rayleighs or more, measured or published. Oxygen rich and Sulfur rich are the tags on \
    the target pages. A dark nebula needs 1.2 magnitudes of dust or more. A target of several kinds is listed once.

    When each filter may shoot with the Moon up is set in Settings, Rigs and filters, Moon rules.
    """
}

/// The tick of a row that can be chosen.
struct TickMark: View {
    let on: Bool

    var body: some View {
        Image(systemName: on ? "checkmark.circle.fill" : "circle").foregroundStyle(on ? Theme.accent : .secondary).imageScale(.large)
            .accessibilityHidden(true)
    }
}

/// Step 2: the candidates of each kind, up to four ticked.
struct RunTargetsPage: View {
    @Environment(AppModel.self) private var model
    let setup: RunSetup
    let found: RunCandidates?
    @Binding var chosen: [RunCandidate]
    @State private var expanded: Set<RunKind> = []

    private static let short = 8

    var body: some View {
        List {
            if let found {
                ForEach(found.groups) { group in section(group) }
            } else {
                ProgressView("Working out \(setup.nights) nights…")
            }
        }
        .appBackground()
        .navigationTitle("\(chosen.count) of \(Plan.maxEntries) targets")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func section(_ group: RunCandidates.Group) -> some View {
        // The short list, plus anything ticked further down.
        let all = expanded.contains(group.kind)
        let rows = all ? group.list : group.list.enumerated().filter { i, c in i < Self.short || isChosen(c) || c.isMine }.map(\.element)
        return Section {
            if group.list.isEmpty {
                Text("No target of this kind frames on the \(setup.rigID) and is up in these nights.").noteText()
            }
            ForEach(rows) { row($0) }
            if rows.count < group.list.count {
                Button("Show \(group.list.count - rows.count) more") { expanded.insert(group.kind) }
            }
        } header: {
            Text("\(group.kind.label) with \(group.filter.rawValue)")
        }
    }

    private func isChosen(_ c: RunCandidate) -> Bool { chosen.contains { $0.id == c.id } }

    private func row(_ c: RunCandidate) -> some View {
        let on = isChosen(c), full = chosen.count >= Plan.maxEntries
        return Button {
            if on { chosen.removeAll { $0.id == c.id } } else { chosen.append(c) }
        } label: {
            HStack(alignment: .top, spacing: Theme.Space.small) {
                TickMark(on: on)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: Theme.Space.small) {
                        KindIcon(kind: c.target.kind).foregroundStyle(.secondary)
                        Text(c.target.displayName).font(.rowTitle).lineLimit(1).layoutPriority(1)
                        if let name = c.target.commonName { Text(name).font(.subheadline).foregroundStyle(.secondary).lineLimit(1) }
                    }
                    if let reason = c.impossibleReason {
                        Text(reason).noteText()
                    } else {
                        Text(String(format: "The sky allows at most %.0f hours in %d nights", c.hours.total, c.hours.nightsWithTime))
                            .font(.value).lineLimit(1).minimumScaleFactor(0.8)
                    }
                    if c.isMine || c.seasonEnd != nil {
                        HStack(spacing: Theme.Space.small) {
                            if c.isMine {
                                StateChip(text: model.settings.flags[c.id]?.label ?? "Mine", systemImage: "bookmark")
                            }
                            if let end = c.seasonEnd {
                                Label("Season ends \(model.day(end))", systemImage: "calendar.badge.exclamationmark")
                                    .font(.note.weight(.semibold)).foregroundStyle(Theme.warning).lineLimit(1)
                            }
                        }
                    }
                }
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!on && (full || !c.isPossible))
        .opacity(on || (!full && c.isPossible) ? 1 : 0.55)
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

/// Step 3: the run, with its empty nights flagged, and saving it as a plan. Split on the hinge on the inner display.
struct RunPage: View {
    @Environment(AppModel.self) private var model
    @Environment(\.horizontalSizeClass) private var horizontal
    let setup: RunSetup
    let found: RunCandidates?
    @Binding var chosen: [RunCandidate]
    let onSaved: () -> Void
    @State private var ahead: AppModel.LookAhead?
    @State private var night = 0
    @State private var name = ""

    var body: some View {
        GeometryReader { proxy in
            let insets = proxy.safeAreaInsets
            let full = CGSize(width: proxy.size.width + insets.leading + insets.trailing,
                              height: proxy.size.height + insets.top + insets.bottom)
            if horizontal == .regular, let ahead {
                HingeSplit(full: full, insets: insets) {
                    List { overview(ahead) }.appBackground()
                } second: {
                    List { saving; nights(ahead) }.appBackground()
                }
            } else {
                List {
                    if let ahead {
                        overview(ahead)
                        saving
                        nights(ahead)
                    } else {
                        ProgressView("Laying out \(setup.nights) nights…")
                    }
                }
                .appBackground()
            }
        }
        .navigationTitle("The run")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Save") {
                    model.saveRun(model.runPlan(setup, chosen: chosen, name: name.trimmingCharacters(in: .whitespacesAndNewlines)))
                    onSaved()
                }
                .disabled(chosen.isEmpty)
            }
        }
        .task(id: chosen.map(\.id)) {
            guard !chosen.isEmpty else { return }
            let made = await model.lookAhead(model.runPlan(setup, chosen: chosen, name: ""), nights: setup.nights)
            guard !Task.isCancelled else { return }
            ahead = made
        }
    }

    @ViewBuilder private func overview(_ ahead: AppModel.LookAhead) -> some View {
        let empty = ahead.run.emptyNights.count
        Section {
            RunCalendar(ahead: ahead, selected: $night)
        } header: {
            Text("Next \(ahead.run.nights.count) nights")
        } footer: {
            Text(empty == 0 ? "Something to shoot on every night." : empty == 1 ? "One night has nothing to shoot."
                 : "\(empty) nights have nothing to shoot.")
        }
        RunProjectsSection(ahead: ahead)
    }

    private var saving: some View {
        Section {
            TextField(model.defaultRunName(), text: $name)
        } header: {
            Text("Name")
        } footer: {
            Text("Save makes this the active plan; it chooses its order each night.")
        }
    }

    private func nights(_ ahead: AppModel.LookAhead) -> some View {
        let apart = model.rigNamed(setup.rigID).fovShortDeg
        return RunNightsSection(ahead: ahead, selected: $night, filler: { found?.filler(night: $0, chosen: chosen, apart: apart) },
                                add: chosen.count < Plan.maxEntries ? { chosen.append($0) } : nil)
    }
}
