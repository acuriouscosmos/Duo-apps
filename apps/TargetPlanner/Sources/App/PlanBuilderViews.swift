import PlannerCore
import SwiftUI

/// Builds tonight's best plan and two alternatives with different first targets; pick one to keep.
struct PlanBuilderSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var choices: [PlanChoice]?
    @State private var picked: UUID?
    @State private var name = ""
    @State private var nights = 5
    @State private var untilHours = true

    var body: some View {
        NavigationStack {
            List {
                if let choices {
                    if choices.isEmpty {
                        Text("Nothing in tonight's list can fill an hour. Try another night or a lower horizon.")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(Array(choices.enumerated()), id: \.element.id) { i, c in
                        Section(i == 0 ? "Best plan" : "Alternative \(i)") {
                            Button {
                                picked = c.id
                            } label: {
                                HStack(alignment: .top) {
                                    Image(systemName: picked == c.id ? "checkmark.circle.fill" : "circle")
                                        .foregroundStyle(picked == c.id ? Color.accentColor : Color.secondary)
                                    VStack(alignment: .leading, spacing: 4) {
                                        ForEach(Array(c.entries.enumerated()), id: \.offset) { j, e in
                                            HStack {
                                                Circle().fill(PlanTimeline.color(for: j)).frame(width: 8, height: 8)
                                                Text("\(e.target.displayName) with \(e.filter.rawValue)").font(.callout.bold())
                                                Spacer()
                                                if j < c.blocks.count {
                                                    Text("\(model.time(c.blocks[j].start)) to \(model.time(c.blocks[j].end))")
                                                        .font(.caption.monospacedDigit())
                                                }
                                            }
                                        }
                                        Text(String(format: "Value %.0f (each 5 minutes counts up to 1, less when low, cloudy or moonlit)", c.value))
                                            .font(.caption2).foregroundStyle(.secondary)
                                    }
                                }
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    if picked != nil {
                        Section("Keep it") {
                            TextField(model.defaultPlanName(), text: $name)
                            KeepUntilPicker(untilHours: $untilHours)
                            if untilHours {
                                Text("Each target starts at 10 hours for its filter. Change the filters and hours on the Plan tab.").font(.caption).foregroundStyle(.secondary)
                            } else {
                                Stepper("Keep for \(nights) nights", value: $nights, in: 1...Plan.maxNights)
                            }
                        }
                    }
                } else {
                    HStack {
                        ProgressView()
                        Text("Planning tonight from the top 25 targets…").foregroundStyle(.secondary)
                    }
                }
            }
            .appBackground()
            .navigationTitle("Tonight's best plan")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        if let c = choices?.first(where: { $0.id == picked }) {
                            model.savePlan(name: name, entries: model.entries(from: c), nights: nights, untilGoals: untilHours)
                        }
                        dismiss()
                    }
                    .disabled(picked == nil)
                }
            }
            .task {
                let made = await model.buildPlanChoices()
                choices = made
                picked = made.first?.id
            }
        }
    }
}

/// Pick up to four targets, put them in order, and the app fills in tonight's hand-off times.
struct HandPlanSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var entries: [PlanEntry] = []
    @State private var timings: [EntryTiming] = []
    @State private var search = ""
    @State private var name = ""
    @State private var nights = 5
    @State private var untilHours = true

    var body: some View {
        NavigationStack {
            List {
                Section {
                    if entries.isEmpty {
                        Text("Pick targets below, up to four.").foregroundStyle(.secondary)
                    }
                    ForEach(entries) { e in
                        VStack(alignment: .leading, spacing: 2) {
                            HStack {
                                Text(e.targetName).font(.headline)
                                Picker("Filter", selection: filterBinding(e)) {
                                    ForEach(filters(for: e.targetID)) { Text($0.rawValue).tag($0) }
                                }
                                .labelsHidden()
                            }
                            if let t = timings.first(where: { $0.entryID == e.id }) {
                                if let d = t.dropped {
                                    Text(d.label).font(.caption).foregroundStyle(Theme.warning)
                                } else if let s = t.start, let end = t.end {
                                    Text("\(model.time(s)) to \(model.time(end))").font(.caption.monospacedDigit())
                                }
                            }
                        }
                    }
                    .onMove { entries.move(fromOffsets: $0, toOffset: $1) }
                    .onDelete { entries.remove(atOffsets: $0) }
                } header: {
                    HStack {
                        Text("Order")
                        Spacer()
                        EditButton().font(.caption)
                    }
                } footer: {
                    Text("Drag to reorder. Times are tonight's best hand-offs for this order.")
                }
                if !entries.isEmpty {
                    Section("Keep it") {
                        TextField(model.defaultPlanName(), text: $name)
                        KeepUntilPicker(untilHours: $untilHours)
                        if untilHours {
                            Text("Each target starts at 10 hours for its filter. Change the filters and hours on the Plan tab.").font(.caption).foregroundStyle(.secondary)
                        } else {
                            Stepper("Keep for \(nights) nights", value: $nights, in: 1...Plan.maxNights)
                        }
                    }
                }
                Section(search.isEmpty ? "Tonight's top targets" : "Matches") {
                    ForEach(candidates, id: \.id) { t in
                        Button {
                            add(t)
                        } label: {
                            HStack {
                                KindIcon(kind: t.kind)
                                // Normal text colour: a list of targets, not a column of links (aesthetics audit F1).
                                Text(t.displayName).foregroundStyle(.primary)
                                if let c = t.commonName { Text(c).foregroundStyle(.secondary).lineLimit(1) }
                                Spacer()
                                if entries.contains(where: { $0.targetID == t.id }) { Image(systemName: "checkmark") }
                            }
                        }
                        .disabled(entries.count >= Plan.maxEntries || entries.contains { $0.targetID == t.id })
                    }
                }
            }
            .appBackground()
            .searchable(text: $search, prompt: "Name or alias")
            .navigationTitle("Build by hand")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        model.savePlan(name: name, entries: entries, nights: nights, untilGoals: untilHours)
                        dismiss()
                    }
                    .disabled(entries.isEmpty)
                }
            }
            .task(id: entries) { timings = await model.previewTimings(entries) }
        }
    }

    private var candidates: [Target] {
        search.isEmpty ? model.topTargets(25).map(\.target) : model.searchCatalog(search)
    }

    private func filters(for id: String) -> [ImagingFilter] {
        guard let t = model.target(id) else { return [.uvIRCut] }
        return model.planFilters(for: t)
    }

    private func add(_ t: Target) {
        let f = model.defaultFilter(for: t)
        entries.append(PlanEntry(targetID: t.id, targetName: t.displayName, filter: f))
    }

    private func filterBinding(_ e: PlanEntry) -> Binding<ImagingFilter> {
        Binding(get: { entries.first { $0.id == e.id }?.filter ?? e.filter },
                set: { f in if let i = entries.firstIndex(where: { $0.id == e.id }) { entries[i].filter = f } })
    }
}
