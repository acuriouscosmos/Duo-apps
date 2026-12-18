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

enum TargetSort: String, CaseIterable, Identifiable {
    case score = "Score", transit = "Transit", hours = "Hours up"
    case hydrogen = "Hydrogen-alpha", oxygen = "Oxygen III", sulfur = "Sulfur II"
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
    @State private var showHidden = false
    @State private var minSize = 0.0
    @State private var mosaicsOnly = false
    @State private var selection: String?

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
                            ContentUnavailableView("Pick a target", systemImage: "scope")
                        }
                    }
                }
            } else {
                NavigationStack {
                    list(selectable: false)
                        .navigationDestination(for: String.self) { id in TargetDetailView(id: id) }
                }
            }
        }
    }

    private var filtered: [ScoredTarget] {
        let query = search.trimmingCharacters(in: .whitespaces)
        var rows = model.rows.filter { row in
            (showHidden || row.hidden == nil)
                && kinds.contains(KindGroup.of(row.target.kind))
                && row.target.majArcmin >= minSize
                && (!mosaicsOnly || row.mosaic || row.mosaicSpec != nil)
        }
        if !query.isEmpty {
            let q = Catalog.fold(query)
            rows = rows.filter { row in row.target.searchNames.contains { Catalog.fold($0).contains(q) } }
        }
        switch sort {
        case .score: break
        case .transit: rows.sort { ($0.track.transit ?? .distantFuture) < ($1.track.transit ?? .distantFuture) }
        case .hours: rows.sort { $0.track.usableMinutes > $1.track.usableMinutes }
        case .hydrogen: rows.sort { ($0.target.lineIntensities?.haR ?? -1) > ($1.target.lineIntensities?.haR ?? -1) }
        case .oxygen: rows.sort { ($0.target.lineIntensities?.oiiiR ?? -1) > ($1.target.lineIntensities?.oiiiR ?? -1) }
        case .sulfur: rows.sort { ($0.target.lineIntensities?.siiR ?? -1) > ($1.target.lineIntensities?.siiR ?? -1) }
        }
        return rows
    }

    @ViewBuilder
    private func list(selectable: Bool) -> some View {
        let rows = filtered
        Group {
            if selectable {
                List(selection: $selection) {
                    header
                    Section {
                        ForEach(rows) { row in TargetRow(row: row).tag(row.target.id) }
                    }
                }
            } else {
                List {
                    header
                    Section {
                        ForEach(rows) { row in
                            NavigationLink(value: row.target.id) { TargetRow(row: row) }
                        }
                    }
                }
            }
        }
        .listStyle(.plain)
        .overlay {
            if model.rows.isEmpty && model.isRanking {
                ProgressView("Ranking targets…")
            } else if rows.isEmpty && !model.rows.isEmpty {
                ContentUnavailableView.search(text: search)
            }
        }
        .searchable(text: $search, prompt: "Name or alias")
        .navigationTitle("Targets")
        .toolbar {
            ToolbarItem(placement: .topBarLeading) { NightPicker() }
            ToolbarItem(placement: .topBarTrailing) { RigPicker() }
            ToolbarItem(placement: .topBarTrailing) { optionsMenu }
        }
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
                            // The chip shows the same icon as the rows, so the chips double as the key.
                            Label { Text(group.rawValue) } icon: { KindIcon(kind: group.iconKind) }
                        }
                        .buttonStyle(.bordered)
                        .tint(on ? .accentColor : .gray)
                        .font(.caption)
                    }
                }
            }
            if !model.forecastCovers(model.nightOffset) {
                Label("No forecast for this night: astronomy only", systemImage: "cloud.slash")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
            RankTimeReadout()
        }
    }

    private var optionsMenu: some View {
        Menu {
            Picker("Sort", selection: $sort) {
                ForEach(TargetSort.allCases) { Text($0.rawValue).tag($0) }
            }
            Picker("Minimum size", selection: $minSize) {
                Text("Any size").tag(0.0)
                Text("5′ or more").tag(5.0)
                Text("15′ or more").tag(15.0)
                Text("30′ or more").tag(30.0)
            }
            Toggle("Show hidden", isOn: $showHidden)
            Toggle("Mosaic targets only", isOn: $mosaicsOnly)
        } label: {
            Image(systemName: "line.3.horizontal.decrease.circle")
        }
    }
}
