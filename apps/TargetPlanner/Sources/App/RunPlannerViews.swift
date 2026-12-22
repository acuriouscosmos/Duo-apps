import PlannerCore
import SwiftUI

/// What the run planner's first page asks (run planner, Phase C).
nonisolated struct RunSetup: Equatable, Sendable {
    var rigID: String
    var nights = 30
    var kinds: Set<RunKind> = []
    /// Filters changed from the kind's own, one or more each.
    var filters: [RunKind: Set<ImagingFilter>] = [:]
    var mineFirst = true

    static let spans = [14, 30, 60]

    /// The kind's filters in display order; empty only with an empty wheel.
    func filters(_ kind: RunKind, wheel: Set<ImagingFilter>) -> [ImagingFilter] {
        let picked = SNRModel.displayOrder.filter { wheel.contains($0) && filters[kind]?.contains($0) == true }
        return picked.isEmpty ? kind.standardFilter(available: wheel).map { [$0] } ?? [] : picked
    }

    /// Adds or removes one filter of a kind; the last one stays.
    mutating func toggle(_ f: ImagingFilter, for kind: RunKind, wheel: Set<ImagingFilter>) {
        var now = Set(filters(kind, wheel: wheel))
        if now.contains(f) { now.remove(f) } else { now.insert(f) }
        if !now.isEmpty { filters[kind] = now }
    }

    /// The ticked kinds with their filters.
    func ticked(wheel: Set<ImagingFilter>) -> [RunKind: [ImagingFilter]] {
        Dictionary(uniqueKeysWithValues: kinds.map { ($0, filters($0, wheel: wheel)) }).filter { !$0.value.isEmpty }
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
    /// target when they cover the run's filters, and the hours already logged; the app proposes no goals. Without goals
    /// an entry's filters even out their hours over the run (`Plan.share`).
    /// `standby`: shot only in hours none of the chosen can use.
    func runPlan(_ setup: RunSetup, chosen: [RunCandidate], standby: RunCandidate? = nil, name: String) -> Plan {
        let rig = rigNamed(setup.rigID)
        let entries = (chosen + [standby].compactMap(\.self)).map { c -> PlanEntry in
            let t = c.target
            let mosaic = settings.mosaicRigIDs.contains(rig.id) && t.majArcmin > rig.fovLongDeg * 60
                ? Mosaic.suggest(for: t, rig: rig).flatMap { $0.panels > 1 ? $0 : nil } : nil
            var e = PlanEntry(targetID: t.id, targetName: t.displayName, filter: c.filters[0], mosaic: mosaic)
            e.chosenFilters = c.filters
            if c.id == standby?.id { e.standby = true }
            if let goals = userLog.rememberedGoals(for: t.id, rigID: rig.id, mosaic: mosaic),
               c.filters.allSatisfy({ goals[$0.rawValue] != nil }) {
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

/// "Plan a run": what kind of run, the targets, then the run itself, saved as an ordinary plan.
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
        // Launch argument -runScene setup | targets | run (CI screenshots): starts on that page with three kinds
        // ticked, or those of -runKinds dark,remnant.
        let scene = UserDefaults.standard.string(forKey: "runScene")
        if scene != nil {
            let named = UserDefaults.standard.string(forKey: "runKinds").map { $0.split(separator: ",").compactMap { RunKind(rawValue: String($0)) } }
            start.kinds = Set(named ?? [.dark, .sulfurRich, .remnant])
            start.filters = [.dark: [.uvIRCut, .irPass], .remnant: [.d1, .d2]]
        }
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
                     : "Tick one or more, each with one filter or several.")
            }
            Section {
                Toggle("Start from My targets", isOn: $setup.mineFirst)
                InfoRow(text: Self.note)
            } footer: {
                Text("Your shortlisted and in progress targets come first.")
            }
        }
        .appBackground()
        .navigationTitle("Plan a run")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func kindRow(_ kind: RunKind, wheel: Set<ImagingFilter>) -> some View {
        let on = setup.kinds.contains(kind), filters = setup.filters(kind, wheel: wheel)
        return Group {
            if on, !filters.isEmpty {
                // Several filters beside a long name don't fit the outer display: they go under it.
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: Theme.Space.small) {
                        tick(kind, on: on)
                        filterMenu(kind, filters: filters, wheel: wheel)
                    }
                    VStack(alignment: .leading, spacing: Theme.Space.small) {
                        tick(kind, on: on)
                        HStack {
                            Spacer(minLength: 0)
                            filterMenu(kind, filters: filters, wheel: wheel)
                        }
                    }
                }
            } else {
                tick(kind, on: on)
            }
        }
        .frame(minHeight: 32)
    }

    private func tick(_ kind: RunKind, on: Bool) -> some View {
        Button {
            if on { setup.kinds.remove(kind) } else { setup.kinds.insert(kind) }
        } label: {
            HStack(spacing: Theme.Space.small) {
                TickMark(on: on)
                KindIcon(kind: kind.iconKind).foregroundStyle(.secondary).accessibilityHidden(true)
                Text(kind.label).lineLimit(1).fixedSize()
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    /// The kind's filters; the menu stays open while they are ticked.
    private func filterMenu(_ kind: RunKind, filters: [ImagingFilter], wheel: Set<ImagingFilter>) -> some View {
        Menu {
            ForEach(SNRModel.displayOrder.filter(wheel.contains)) { f in
                Toggle(f.rawValue, isOn: Binding(get: { filters.contains(f) },
                                                 set: { _ in setup.toggle(f, for: kind, wheel: wheel) }))
                    .disabled(filters == [f])
            }
        } label: {
            HStack(spacing: Theme.Space.tight) {
                Text(filters.words)
                Image(systemName: "chevron.up.chevron.down").imageScale(.small)
            }
            .lineLimit(1).fixedSize()
        }
        .menuActionDismissBehavior(.disabled)
        .accessibilityLabel("Filters for \(kind.label): \(filters.words)")
    }

    private static let note = """
    A run is two targets over the coming nights: ideally one that needs dark sky and one that takes moonlight, which costs \
    the first one nothing. A standby fills clear hours neither can use. Targets are picked by the Moon and your horizon. \
    The run then follows the weather for the next six nights and counts every later one as clear.

    Hydrogen-alpha rich means 50 rayleighs or more, measured or published. Oxygen rich and Sulfur rich are the tags on \
    the target pages. A dark nebula needs 1.2 magnitudes of dust or more. A target of several kinds is listed once.

    A kind can have several filters. Each of its targets then shoots one filter a night, and the hours even out between \
    them over the run. Hour goals you have set for a target and all of its filters count instead; set them with \
    Goals on the saved plan's entries.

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

/// Step 2: the candidates of each kind, up to two ticked.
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
                if let note = RunCandidates.pairNote(chosen) {
                    Section { Label(note, systemImage: "info.circle").font(.label).foregroundStyle(.secondary) }
                }
                ForEach(found.groups) { group in section(group) }
            } else {
                ProgressView("Working out \(setup.nights) nights…")
            }
        }
        .appBackground()
        .navigationTitle("\(chosen.count) of \(Plan.maxRunEntries) targets")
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
            Text("\(group.kind.label) with \(group.filters.words)")
        } footer: {
            Text(group.takesMoonlight ? "Takes moonlight." : "Needs dark sky.")
        }
    }

    private func isChosen(_ c: RunCandidate) -> Bool { chosen.contains { $0.id == c.id } }

    private func row(_ c: RunCandidate) -> some View {
        let on = isChosen(c), full = chosen.count >= Plan.maxRunEntries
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

/// Step 3: the run, its standby, and saving it as a plan. Split on the hinge on the inner display.
struct RunPage: View {
    /// The standby: the best one for the chosen targets, unless the menu was used.
    enum StandbyChoice: Hashable { case best, none, target(String) }

    @Environment(AppModel.self) private var model
    @Environment(\.horizontalSizeClass) private var horizontal
    let setup: RunSetup
    let found: RunCandidates?
    @Binding var chosen: [RunCandidate]
    let onSaved: () -> Void
    @State private var ahead: AppModel.LookAhead?
    /// The run `ahead` was laid out for.
    @State private var laidOut: Plan?
    @State private var standbys: [RunCandidates.Standby] = []
    @State private var choice = StandbyChoice.best
    @State private var night = 0
    @State private var name = ""

    var body: some View {
        GeometryReader { proxy in
            let insets = proxy.safeAreaInsets
            let full = CGSize(width: proxy.size.width + insets.leading + insets.trailing,
                              height: proxy.size.height + insets.top + insets.bottom)
            if horizontal == .regular, let ahead {
                HingeSplit(full: full, insets: insets) {
                    List { RunWeatherSection(run: ahead.run); finish(ahead); RunProjectsSection(ahead: ahead) }.appBackground()
                } second: {
                    List { standbySection; saving; RunCalendarSection(ahead: ahead, selected: $night) }.appBackground()
                }
            } else {
                List {
                    if let ahead {
                        RunWeatherSection(run: ahead.run)
                        finish(ahead)
                        RunProjectsSection(ahead: ahead)
                        standbySection
                        saving
                        RunCalendarSection(ahead: ahead, selected: $night)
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
                    model.saveRun(model.runPlan(setup, chosen: chosen, standby: standby(in: standbys)?.candidate,
                                                name: name.trimmingCharacters(in: .whitespacesAndNewlines)))
                    onSaved()
                }
                .disabled(chosen.isEmpty || ahead == nil)
            }
        }
        .task(id: "\(chosen.map(\.id)) \(choice) \(model.weatherKey)") {
            guard !chosen.isEmpty, let found else { return }
            let picked = chosen, apart = model.rigNamed(setup.rigID).fovShortDeg, mineFirst = setup.mineFirst
            let list = await Task.detached(priority: .userInitiated) {
                found.standbys(for: picked, apart: apart, mineFirst: mineFirst)
            }.value
            let plan = model.runPlan(setup, chosen: picked, standby: standby(in: list)?.candidate, name: "")
            let made = await model.lookAhead(plan, nights: setup.nights)
            guard !Task.isCancelled else { return }
            standbys = list
            ahead = made
            laidOut = plan
        }
    }

    @ViewBuilder private func finish(_ ahead: AppModel.LookAhead) -> some View {
        if let laidOut { RunFinishSection(plan: laidOut, nights: setup.nights, run: ahead.run) }
    }

    private func standby(in list: [RunCandidates.Standby]) -> RunCandidates.Standby? {
        switch choice {
        case .best: list.first
        case .none: nil
        case .target(let id): list.first { $0.id == id } ?? list.first
        }
    }

    private var standbySection: some View {
        let now = standby(in: standbys)
        return Section {
            if standbys.isEmpty {
                Text("No other target of the ticked kinds has hours these leave free.").noteText()
            } else {
                Picker("Standby", selection: Binding(get: { now?.id }, set: { choice = $0.map(StandbyChoice.target) ?? .none })) {
                    ForEach(standbys) { s in
                        Text("\(s.candidate.target.displayName) with \(s.candidate.filters.words)").tag(Optional(s.id))
                    }
                    Text("None").tag(String?.none)
                }
                if let now {
                    Text(String(format: "Up to %.0f hours on %d %@ that the others can't use", now.idleHours, now.nights,
                                now.nights == 1 ? "night" : "nights")).noteText()
                }
            }
        } header: {
            Text("Standby")
        } footer: {
            Text("Shot only in hours the others can't use.")
        }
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
}
