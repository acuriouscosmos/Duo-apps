import PlannerCore
import SwiftUI
import UIKit

/// The selected target's card (framework "Selection card"): name, kind, the line summary and tonight's reason,
/// right ascension and declination with copy buttons (J2000 or JNow), Open page and Plan as mosaic.
struct MapSelectionPanel: View {
    @Environment(AppModel.self) private var model
    let id: String
    let close: () -> Void
    @State private var jnow = false
    @State private var copied: String?
    @State private var showMosaic = false

    var body: some View {
        // The catalog is read through the observed property so the card fills in once it has loaded.
        if let t = model.catalog.flatMap({ _ in model.target(id) }) {
            content(t)
        } else if model.catalog == nil {
            ProgressView("Loading the catalog")
        } else {
            ContentUnavailableView("Target not found", systemImage: "scope")
        }
    }

    private func content(_ t: Target) -> some View {
        let row = model.row(for: id)
        let p = CoordinateFormat.position(of: t, jnow: jnow)
        let ra = CoordinateFormat.ra(p.ra), dec = CoordinateFormat.dec(p.dec)
        return List {
            Section {
                HStack(alignment: .firstTextBaseline) {
                    KindIcon(kind: t.kind)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(MapOverlay.label(t)).font(.headline)
                        Text(subtitle(t)).font(.caption).foregroundStyle(.secondary)
                    }
                }
                if let summary = t.lineSummary {
                    Text(summary).font(.callout)
                }
                if let row {
                    Text(row.reason).font(.callout).foregroundStyle(row.hidden == nil ? Color.secondary : Color.orange)
                } else {
                    Text(model.nightOffset == 0 ? "Not in tonight's list: it never clears your horizon from this site."
                                                : "Not in this night's list: it never clears your horizon from this site.")
                        .font(.callout).foregroundStyle(.secondary)
                }
                if model.userLog.activePlan?.entries.contains(where: { $0.targetID == id }) == true {
                    Label("In your active plan", systemImage: "calendar").font(.caption)
                        .foregroundStyle(MapOverlayCanvas.plannedColour)
                }
            }

            Section {
                LabeledContent("Right ascension") { Text(ra).monospacedDigit() }
                LabeledContent("Declination") { Text(dec).monospacedDigit() }
                Picker("Epoch", selection: $jnow) {
                    Text("J2000").tag(false)
                    Text("JNow").tag(true)
                }
                .pickerStyle(.segmented)
                Button {
                    copy(ra, label: "ra")
                } label: {
                    Label(copied == "ra" ? "Copied" : "Copy right ascension", systemImage: "doc.on.doc")
                }
                Button {
                    copy(dec, label: "dec")
                } label: {
                    Label(copied == "dec" ? "Copied" : "Copy declination", systemImage: "doc.on.doc")
                }
            } header: {
                Text("Coordinates for the ASIAIR")
            }

            Section {
                NavigationLink {
                    TargetDetailView(id: id)
                } label: {
                    Label("Open page", systemImage: "doc.text")
                }
                // Phase F: the active rig's frame on the target, on the map.
                Button("Frame", systemImage: "viewfinder") { model.startFraming(id) }
                if row != nil {
                    Button("Plan as mosaic", systemImage: "square.grid.2x2") { showMosaic = true }
                }
            }
        }
        .navigationTitle(MapOverlay.label(t))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Close", action: close)
            }
        }
        .sheet(isPresented: $showMosaic) {
            if let row {
                MosaicEditorSheet(target: t, filter: row.filter, rig: model.rig,
                                  start: model.userLog.activePlan?.entries.first { $0.targetID == id }?.mosaic ?? row.mosaicSpec)
                    .environment(model)
            }
        }
    }

    /// "NGC 7000 · Emission nebula · Cygnus" (the catalog name only when the title is a common name).
    private func subtitle(_ t: Target) -> String {
        var parts: [String] = []
        if t.commonName != nil { parts.append(t.displayName) }
        parts.append(t.kind.label)
        if let c = t.constellation { parts.append(Constellation.name(c)) }
        return parts.joined(separator: " · ")
    }

    private func copy(_ text: String, label: String) {
        UIPasteboard.general.string = text
        copied = label
        Task {
            try? await Task.sleep(for: .seconds(1.5))
            if copied == label { copied = nil }
        }
    }
}

/// Go to a target (framework "Controls on the map": Search). With no search text it lists tonight's best.
struct MapSearchPanel: View {
    @Environment(AppModel.self) private var model
    let done: () -> Void
    @State private var query = ""

    var body: some View {
        List(results, id: \.id) { t in
            Button {
                model.showOnMap(t.id)
                done()
            } label: {
                HStack {
                    KindIcon(kind: t.kind)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(MapOverlay.label(t))
                        Text(t.commonName != nil ? "\(t.displayName) · \(t.kind.label)" : t.kind.label)
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            .buttonStyle(.plain)
        }
        .overlay {
            if results.isEmpty, !query.isEmpty {
                ContentUnavailableView.search(text: query)
            }
        }
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Name or catalog number")
        .navigationTitle(query.isEmpty ? "Tonight's best" : "Search")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Done", action: done)
            }
        }
    }

    /// Tonight's ranked targets first (in list order), then the rest of the catalog's matches, largest first.
    private var results: [Target] {
        let ranked = model.rows.filter { $0.hidden == nil }.map(\.target)
        guard !query.trimmingCharacters(in: .whitespaces).isEmpty else { return Array(ranked.prefix(MapOverlay.bestCount)) }
        guard let catalog = model.catalog else { return [] }
        let hits = catalog.search(query)
        let order = Dictionary(ranked.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { a, _ in a })
        return Array(hits.sorted { a, b in
            let ra = order[a.id] ?? Int.max, rb = order[b.id] ?? Int.max
            return ra != rb ? ra < rb : a.majArcmin > b.majArcmin
        }.prefix(60))
    }
}
