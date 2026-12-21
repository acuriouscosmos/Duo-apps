import PlannerCore
import SwiftUI

/// Kind filter chips.
enum KindGroup: String, CaseIterable, Identifiable {
    case emission = "Emission", clusterNebula = "Clusters with nebula", snr = "Supernova remnants",
         pn = "Planetary nebulae", galaxy = "Galaxies", reflection = "Reflection", dark = "Dark", clusters = "Clusters"

    var id: String { rawValue }

    /// The kind whose icon stands for the group.
    var iconKind: TargetKind {
        switch self {
        case .emission: .emission
        case .clusterNebula: .clusterNebula
        case .snr: .snr
        case .pn: .pn
        case .galaxy: .galaxy
        case .reflection: .reflection
        case .dark: .dark
        case .clusters: .openCluster
        }
    }

    static func of(_ kind: TargetKind) -> KindGroup {
        switch kind {
        case .emission: .emission
        case .clusterNebula: .clusterNebula
        case .snr: .snr
        case .pn: .pn
        case .galaxy: .galaxy
        case .reflection: .reflection
        case .dark: .dark
        case .openCluster, .globular: .clusters
        }
    }
}

/// Feature audit FS3: the list narrowed to the targets marked on their pages.
enum StatusFilter: String, CaseIterable, Identifiable {
    case any = "Any status", mine = "Shortlist or in progress", shortlist = "Shortlist", inProgress = "In progress"
    var id: String { rawValue }

    func allows(_ flag: TargetFlag?) -> Bool {
        switch self {
        case .any: true
        case .mine: flag == .shortlist || flag == .inProgress
        case .shortlist: flag == .shortlist
        case .inProgress: flag == .inProgress
        }
    }
}

enum TargetSort: String, CaseIterable, Identifiable {
    case score = "Score", transit = "Transit", hours = "Hours up"
    case hydrogen = "Hydrogen-alpha", oxygen = "Oxygen III", sulfur = "Sulfur II"
    case seasonEnding = "Season ending"
    var id: String { rawValue }
}

/// Ranked list (spec, Scoring for the ranked list). Inner display: list and target split on the hinge;
/// outer display: the list pushes the target page.
struct TargetsView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.horizontalSizeClass) private var horizontal
    @State private var search = ""
    @State private var kinds = Set(KindGroup.allCases)
    @State private var sort = TargetSort.score
    /// Sulfur II sorts on peak sulfur (brightest tenth) or the outline mean (Jake, 2026-12-20). Kept between launches.
    @AppStorage("sulfurSortPeak") private var sulfurSortPeak = false
    @State private var showHidden = false
    @State private var minSize = 0.0
    @State private var mosaicsOnly = false
    /// Audit F5: only targets with these tags, and a minimum measured hydrogen-alpha (rayleighs, 0 = any).
    @State private var requiredTags: Set<LineTag> = []
    @State private var minHydrogen = 0.0
    @State private var status = StatusFilter.any
    @State private var selection: String?
    /// A row zooms into its page on the outer display (aesthetics audit D1).
    @Namespace private var zoom

    var body: some View {
        GeometryReader { proxy in
            let insets = proxy.safeAreaInsets
            let full = CGSize(width: proxy.size.width + insets.leading + insets.trailing,
                              height: proxy.size.height + insets.top + insets.bottom)
            if horizontal == .regular {
                HingeSplit(full: full, insets: insets) {
                    NavigationStack { list(selectable: true) }
                } second: {
                    NavigationStack {
                        if let selection {
                            TargetDetailView(id: selection)
                        } else {
                            ContentUnavailableView("Pick a target", systemImage: "scope").appBackground()
                        }
                    }
                }
            } else {
                NavigationStack {
                    list(selectable: false)
                        .navigationDestination(for: String.self) { id in
                            TargetDetailView(id: id).navigationTransition(.zoom(sourceID: id, in: zoom))
                        }
                }
            }
        }
    }

    private var filtered: [ScoredTarget] {
        // With a search term, hidden rows show too, dimmed with their reason (audit B5).
        let flags = model.settings.flags
        var rows = TargetList.filter(model.rows, query: search, showHidden: showHidden) { row in
            kinds.contains(KindGroup.of(row.target.kind))
                && status.allows(flags[row.target.id])
                && row.target.majArcmin >= minSize
                && (!mosaicsOnly || row.mosaic || row.mosaicSpec != nil)
                && (requiredTags.isEmpty || requiredTags.isSubset(of: row.target.lineTags))
                && (minHydrogen <= 0 || (row.target.lineIntensities?.countedValue(.hydrogen) ?? 0) >= minHydrogen)
        }
        switch sort {
        case .score: break
        case .transit: rows.sort { ($0.track.transit ?? .distantFuture) < ($1.track.transit ?? .distantFuture) }
        case .hours: rows.sort { $0.track.usableMinutes > $1.track.usableMinutes }
        case .hydrogen: rows = TargetList.sorted(rows, by: .hydrogen)
        case .oxygen: rows = TargetList.sorted(rows, by: .oxygen)
        case .sulfur: rows = TargetList.sorted(rows, by: .sulfur, sulfurPeak: sulfurSortPeak)
        case .seasonEnding:
            // Audit F2: targets leaving their season soonest first; the rest keep their score order.
            let ends = model.seasonEnds
            let order = Dictionary(rows.enumerated().map { ($1.target.id, $0) }, uniquingKeysWith: { a, _ in a })
            rows.sort { a, b in
                let ea = ends[a.target.id] ?? .distantFuture, eb = ends[b.target.id] ?? .distantFuture
                if ea != eb { return ea < eb }
                return (order[a.target.id] ?? 0) < (order[b.target.id] ?? 0)
            }
        }
        return rows
    }

    @ViewBuilder
    private func list(selectable: Bool) -> some View {
        let rows = filtered
        // Aesthetics audit D2: rows in the shape of the real ones while the first ranking runs.
        let loading = model.rows.isEmpty && model.isRanking
        Group {
            if selectable {
                List(selection: $selection) {
                    header.appBackgroundRow()
                    Section {
                        if loading { placeholders.appBackgroundRow() }
                        ForEach(rows) { row in
                            TargetRow(row: row).appBackgroundRow(selected: selection == row.target.id).tag(row.target.id)
                        }
                    }
                }
                .appBackground()
            } else {
                List {
                    header.appBackgroundRow()
                    Section {
                        if loading { placeholders.appBackgroundRow() }
                        ForEach(rows) { row in
                            NavigationLink(value: row.target.id) {
                                TargetRow(row: row).matchedTransitionSource(id: row.target.id, in: zoom)
                            }
                        }
                        .appBackgroundRow()
                    }
                }
                .appBackground()
            }
        }
        .listStyle(.plain)
        // The list slides into its new order when a new ranking arrives, not while a search is typed (audit D1).
        .motion(value: model.rowsVersion)
        .overlay {
            if rows.isEmpty && !model.rows.isEmpty {
                ContentUnavailableView.search(text: search)
            }
        }
        .searchable(text: $search, prompt: "Name or alias")
        .navigationTitle("Targets")
        .rigSubtitle(model, night: true)
        .toolbar {
            ToolbarItem(placement: .topBarLeading) { NightPicker() }
            ToolbarItem(placement: .topBarTrailing) { RigPicker() }
            ToolbarItem(placement: .topBarTrailing) {
                NavigationLink { MyTargetsView() } label: { Label("My targets", systemImage: "bookmark") }
            }
            ToolbarItem(placement: .topBarTrailing) { optionsMenu }
            SettingsToolbarItem(model: model)
        }
    }

    private var placeholders: some View {
        ForEach(0..<8, id: \.self) { _ in TargetRowPlaceholder() }
    }

    private var header: some View {
        Section {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(KindGroup.allCases) { group in
                        let on = kinds.contains(group)
                        Button {
                            if on { kinds.remove(group) } else { kinds.insert(group) }
                        } label: {
                            // The chip shows the same icon as the rows, so the chips double as the key. Filled
                            // when on, outlined when off, so the state shows even with every chip on (audit B3).
                            Label { Text(group.rawValue) } icon: { KindIcon(kind: group.iconKind) }
                                .font(.footnote.weight(.medium))
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .foregroundStyle(on ? Color.black : Color.secondary)
                                .background(on ? Theme.accent : Color.clear, in: Capsule())
                                .overlay(Capsule().strokeBorder(Color.secondary.opacity(on ? 0 : 0.5)))
                                .contentShape(Capsule())
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(on ? .isSelected : [])
                    }
                }
            }
            FromNowNote()
            if !requiredTags.isEmpty || minHydrogen > 0 || status != .any {
                Label(filterNote, systemImage: "line.3.horizontal.decrease.circle")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if !model.forecastCovers(model.nightOffset) {
                Label("No forecast for this night: astronomy only", systemImage: "cloud.slash")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            // The timing readout moved to Settings, Debug (audit B21); a catalog error still shows here.
            if let error = model.catalogError {
                Text(error).font(.note).foregroundStyle(Theme.warning)
            }
        }
    }

    private var filterNote: String {
        var parts = LineTag.allCases.filter(requiredTags.contains).map(\.label)
        if status != .any { parts.insert(status.rawValue.lowercased(), at: 0) }
        if minHydrogen > 0 { parts.append("hydrogen-alpha at least \(Int(minHydrogen)) rayleighs (measured)") }
        return "Showing only: " + parts.joined(separator: ", ")
    }

    private var optionsMenu: some View {
        @Bindable var model = model
        return Menu {
            Toggle("From now: rest of tonight", isOn: $model.fromNow)
                .disabled(model.nightOffset != 0)
            Picker("Sort", selection: $sort) {
                ForEach(TargetSort.allCases) { Text($0.rawValue).tag($0) }
            }
            if sort == .sulfur {
                Picker("Sulfur II by", selection: $sulfurSortPeak) {
                    Text("Outline mean").tag(false)
                    Text("Peak (brightest tenth)").tag(true)
                }
            }
            Picker("Minimum size", selection: $minSize) {
                Text("Any size").tag(0.0)
                Text("5′ or more").tag(5.0)
                Text("15′ or more").tag(15.0)
                Text("30′ or more").tag(30.0)
            }
            Section("Lines") {
                ForEach(LineTag.allCases) { tag in
                    Toggle("\(tag.label) only", isOn: Binding(
                        get: { requiredTags.contains(tag) },
                        set: { if $0 { requiredTags.insert(tag) } else { requiredTags.remove(tag) } }))
                }
                Picker("Minimum hydrogen-alpha", selection: $minHydrogen) {
                    Text("Any hydrogen-alpha").tag(0.0)
                    Text("Faint or brighter (15 rayleighs)").tag(HydrogenStrength.faintFrom)
                    Text("Moderate or brighter (50)").tag(HydrogenStrength.moderateFrom)
                    Text("Strong (200)").tag(HydrogenStrength.strongFrom)
                }
            }
            Picker("Status", selection: $status) {
                ForEach(StatusFilter.allCases) { Text($0.rawValue).tag($0) }
            }
            Toggle("Show hidden", isOn: $showHidden)
            Toggle("Mosaic targets only", isOn: $mosaicsOnly)
        } label: {
            Image(systemName: "line.3.horizontal.decrease.circle")
        }
    }
}
