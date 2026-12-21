import PlannerCore
import SwiftUI

/// Feature audit FS3 and FS4: My targets (every target with a status, with a way back from Done and Skip) and the
/// project watch on Tonight (hours against goals, what is left of the season, the darkest week). The arithmetic is
/// `ProjectWatch` in PlannerCore; nothing here feeds the ranking.
extension AppModel {
    /// Rebuilds the watch a moment after the last change (statuses, hours, goals, rig, site, the night moving on).
    /// Seasons are worked out once per target for a site and night, off the main thread.
    func refreshProjectWatch() {
        watchTask?.cancel()
        let ids = settings.flags.filter { $0.value == .inProgress || $0.value == .shortlist }.map(\.key)
        guard !ids.isEmpty else {
            setProjectWatch([])
            return
        }
        watchTask = Task {
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled else { return }
            let key = seasonKey
            var seasons = watchSeasons?.key == key ? (watchSeasons?.seasons ?? [:]) : [:]
            let missing = ids.filter { seasons[$0] == nil }.compactMap { target($0) }
            if !missing.isEmpty {
                let sky = await seasonSky()
                let made = await Task.detached(priority: .utility) {
                    missing.map { ($0.id, Season(target: $0, sky: sky)) }
                }.value
                guard !Task.isCancelled else { return }
                for (id, season) in made { seasons[id] = season }
                watchSeasons = (key, seasons)
            }
            let items = ProjectWatch.items(flags: settings.flags, log: userLog, activeRigID: settings.activeRigID,
                                           names: { self.target($0)?.displayName }, seasons: seasons)
            setProjectWatch(items)
            await sendSeasonAlerts(items)
        }
    }

    /// One alert per target and season when a target in progress has under three weeks left and hours to go.
    private func sendSeasonAlerts(_ items: [ProjectWatch.Item]) async {
        guard settings.seasonAlertOn, settings.notificationsOn else { return }
        var sent = UserDefaults.standard.dictionary(forKey: "watch.alerted") as? [String: Double] ?? [:]
        let alerts = ProjectWatch.alerts(items, sent: sent.mapValues { Date(timeIntervalSince1970: $0) }, timeZone: timeZone)
        guard !alerts.isEmpty else { return }
        for alert in alerts {
            await Notifier.post(id: "season-\(alert.targetID)", title: alert.title, body: alert.body)
            sent[alert.targetID] = alert.ends.timeIntervalSince1970
        }
        UserDefaults.standard.set(sent, forKey: "watch.alerted")
    }
}

extension TargetFlag {
    var symbol: String {
        switch self {
        case .shortlist: "bookmark.fill"
        case .inProgress: "hourglass"
        case .done: "checkmark.circle"
        case .skip: "xmark.circle"
        }
    }

    var tint: Color {
        switch self {
        case .shortlist: .secondary
        case .inProgress: .secondary
        case .done: Theme.good
        case .skip: .secondary
        }
    }
}

/// Tonight: the targets in progress and shortlisted.
struct ProjectWatchSection: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let items = model.projectWatch
        if !items.isEmpty {
            Section {
                ForEach(items) { item in
                    NavigationLink {
                        TargetDetailView(id: item.targetID)
                    } label: {
                        ProjectWatchRow(item: item)
                    }
                }
                NavigationLink("All my targets") { MyTargetsView() }
            } header: {
                Text("My projects")
            } footer: {
                Text("Targets in progress and on your shortlist. Seasons count nights with two or more dark hours above your horizon; clouds are not part of it.")
            }
        }
    }
}

struct ProjectWatchRow: View {
    @Environment(AppModel.self) private var model
    let item: ProjectWatch.Item

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Image(systemName: item.flag.symbol).foregroundStyle(item.flag.tint).accessibilityLabel(item.flag.label)
                Text(item.name).font(.headline)
                Spacer()
                Text(hours).font(.callout.monospacedDigit()).foregroundStyle(.secondary)
            }
            if let goal = item.goal, goal > 0 {
                ProgressView(value: min(item.logged, goal), total: goal)
                    .tint(item.goalsMet ? Theme.good : Theme.accent)
                if item.filters.count > 1 {
                    Text(item.filters.map { "\($0.filter.rawValue) " + String(format: "%.2f of %.1f", $0.logged, $0.goal) }
                        .joined(separator: " · "))
                        .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }
            }
            if let season = seasonText {
                Text(season).font(.caption).foregroundStyle(item.endingSoon ? Theme.warning : Color.secondary)
            }
            if let week = weekText {
                Text(week).font(.caption).foregroundStyle(.secondary)
            }
            if item.goalsMet, item.flag == .inProgress {
                Button("Hour goals met. Mark done", systemImage: "checkmark.circle") { model.setFlag(.done, for: item.targetID) }
                    .buttonStyle(.borderless).font(.callout)
            }
        }
        .padding(.vertical, 2)
    }

    /// "6.50 of 14.0 hours" toward the goals, else every hour on the target.
    private var hours: String {
        if let goal = item.goal {
            return String(format: "%.2f of %.1f hours", item.logged, goal) + (item.rigID.map { " · \($0)" } ?? "")
        }
        return item.totalHours > 0 ? String(format: "%.2f hours", item.totalHours) : "No hours yet"
    }

    private var seasonText: String? {
        guard let s = item.season else { return nil }
        switch s.kind {
        case .allYear: return "In season all year"
        case .never: return "Never two dark hours above your horizon"
        case .inSeason:
            guard let left = s.nightsLeft, let ends = s.ends else { return nil }
            return "Season: \(left) \(left == 1 ? "night" : "nights") left, to \(model.day(ends))"
        case .later:
            guard let starts = s.starts else { return nil }
            return "Out of season. Back on \(model.day(starts))"
        }
    }

    private var weekText: String? {
        guard let start = item.season?.weekStart, let hours = item.season?.weekMoonlessHours, hours > 0 else { return nil }
        return "Darkest week starts \(model.day(start)): " + String(format: "%.0f hours with the Moon down", hours)
    }
}

/// Every target with a status, by status. Done and Skip hide a target from the Targets list; here is the way back.
struct MyTargetsView: View {
    @Environment(AppModel.self) private var model
    @State private var confirmingClear = false

    var body: some View {
        let flags = model.settings.flags
        List {
            if flags.isEmpty {
                ContentUnavailableView("No targets marked yet", systemImage: "bookmark",
                                       description: Text("Set Shortlist, In progress, Done or Skip on a target's page, under Status."))
            }
            ForEach(TargetFlag.allCases, id: \.self) { flag in
                let ids = flags.filter { $0.value == flag }.keys
                    .map { (id: $0, name: model.recordDisplayName($0)) }.sorted { $0.name < $1.name }
                if !ids.isEmpty {
                    Section {
                        ForEach(ids, id: \.id) { item in
                            NavigationLink {
                                TargetDetailView(id: item.id)
                            } label: {
                                row(item.id, name: item.name, flag: flag)
                            }
                            .swipeActions(edge: .trailing) {
                                Button(flag == .done || flag == .skip ? "Bring back" : "Clear") { model.setFlag(nil, for: item.id) }
                                    .tint(.gray)
                            }
                            .contextMenu {
                                ForEach(TargetFlag.allCases.filter { $0 != flag }, id: \.self) { other in
                                    Button(other.label, systemImage: other.symbol) { model.setFlag(other, for: item.id) }
                                }
                                Button("No status", systemImage: "circle.slash") { model.setFlag(nil, for: item.id) }
                            }
                        }
                    } header: {
                        Label("\(flag.label) (\(ids.count))", systemImage: flag.symbol)
                    } footer: {
                        if flag == .done || flag == .skip {
                            Text("Hidden from the Targets list. Swipe a row to bring it back, or hold it to change its status.")
                        }
                    }
                }
            }
        }
        .navigationTitle("My targets")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if !flags.isEmpty {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button("Clear every status", systemImage: "trash", role: .destructive) { confirmingClear = true }
                    } label: {
                        Label("More", systemImage: "ellipsis.circle")
                    }
                }
                .topBarOnly()
            }
        }
        .confirmationDialog("Clear every shortlist, in-progress, done and skip status?", isPresented: $confirmingClear,
                            titleVisibility: .visible) {
            Button("Clear \(flags.count) \(flags.count == 1 ? "status" : "statuses")", role: .destructive) { model.settings.flags = [:] }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Logged hours, goals and notes are not touched.")
        }
    }

    private func row(_ id: String, name: String, flag: TargetFlag) -> some View {
        let hours = model.userLog.loggedHours(for: id)
        return HStack {
            Image(systemName: flag.symbol).foregroundStyle(flag.tint)
            Text(name)
            Spacer()
            if hours > 0 {
                Text(String(format: "%.2f hours", hours)).font(.callout.monospacedDigit()).foregroundStyle(.secondary)
            }
        }
    }
}
