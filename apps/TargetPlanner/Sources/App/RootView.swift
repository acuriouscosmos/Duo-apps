import PlannerCore
import SwiftUI
import UIKit

enum AppTab: Hashable { case tonight, targets, map, plan, settings }

/// The spec's four tabs plus the sky map. On the Duo's outer display the system draws the tab bar on the side.
struct RootView: View {
    @Environment(AppModel.self) private var model
    @State private var tab = AppTab.tonight
    /// Launch argument -seasonScene <target id>: shows that target's season section alone (CI screenshots).
    @State private var seasonScene = UserDefaults.standard.string(forKey: "seasonScene")
    /// Audit packages 7 and 8 screenshot scenes: -mosaicScene <target id> (mosaic editor on the active rig),
    /// -rigScene <rig id> (rig editor), -verdictScene 1 (the verdict card on a sample night with every package 8 line).
    /// Sky map Phase F: -framingScene <target id> (the target page's framing preview over real sky).
    /// Audit package 9: -fieldScene <target id>[:framings] (Also in this field and the framings), -dustScene <target id>
    /// (the Brightness section with measured dust).
    @State private var packageScene: String? = ["mosaicScene", "rigScene", "verdictScene", "framingScene", "fieldScene",
                                                "dustScene"]
        .first { UserDefaults.standard.string(forKey: $0) != nil }

    @State private var auditSheet = UserDefaults.standard.string(forKey: "sheetScene")

    var body: some View {
        TabView(selection: $tab) {
            Tab("Tonight", systemImage: "moon.stars", value: AppTab.tonight) {
                TonightView()
            }
            Tab("Targets", systemImage: "scope", value: AppTab.targets) {
                if let id = UserDefaults.standard.string(forKey: "detailScene") {
                    // The page reads the ranked rows through an index that isn't observed, so wait for them.
                    NavigationStack { if model.rows.isEmpty { ProgressView() } else { TargetDetailView(id: id) } }
                } else {
                    TargetsView()
                }
            }
            Tab("Map", systemImage: "map", value: AppTab.map) {
                SkyMapScreen()
            }
            Tab("Plan", systemImage: "calendar.day.timeline.left", value: AppTab.plan) {
                PlanView()
            }
            Tab("Settings", systemImage: "gearshape", value: AppTab.settings) {
                SettingsView()
            }
        }
        .onAppear {
            // Launch argument -skymapScene <name>: opens the map on a fixed camera (CI screenshots).
            if let scene = UserDefaults.standard.string(forKey: "skymapScene") {
                model.skyMap.apply(scene: scene)
                tab = .map
            }
        }
        .onAppear {
            switch UserDefaults.standard.string(forKey: "tabScene") {
            case "targets": tab = .targets
            case "map": tab = .map
            case "plan": tab = .plan
            case "settings": tab = .settings
            default: break
            }
            if UserDefaults.standard.string(forKey: "detailScene") != nil { tab = .targets }
        }
        .task { await AuditScenes.run(model) }
        .sheet(isPresented: Binding(get: { auditSheet != nil }, set: { if !$0 { auditSheet = nil } })) {
            switch auditSheet {
            case "builder": PlanBuilderSheet()
            case "hand": HandPlanSheet()
            case "hourly": NavigationStack { HourlyConditionsList().navigationTitle("Hourly") }
            case "key": KeyEntrySheet()
            case "result":
                if !model.rows.isEmpty, let t = model.target("M42") { AddResultSheet(target: t) } else { ProgressView() }
            case "hourlog":
                if let plan = model.userLog.activePlan, let e = plan.entries.first {
                    HourLogSheet(planID: plan.id, entryID: e.id)
                } else { ProgressView() }
            default: EmptyView()
            }
        }
        // Show on map (target page or the map's search) opens the Map tab.
        .onChange(of: model.skyMap.openMapRequest) { tab = .map }
        .sheet(isPresented: Binding(get: { seasonScene != nil }, set: { if !$0 { seasonScene = nil } })) {
            NavigationStack {
                if model.catalog != nil, let id = seasonScene, let t = model.target(id) {
                    List { SeasonSection(target: t) }.navigationTitle(t.displayName)
                } else {
                    ProgressView("Loading the catalog…")
                }
            }
        }
        .sheet(isPresented: Binding(get: { packageScene != nil }, set: { if !$0 { packageScene = nil } })) {
            PackageSceneView(scene: packageScene ?? "", value: UserDefaults.standard.string(forKey: packageScene ?? "") ?? "")
        }
        .safeAreaInset(edge: .top) { StorageBanner() }
        .tint(Color(red: 1.0, green: 0.84, blue: 0.47))
    }
}

struct PlaceholderScreen: View {
    let title: String
    let note: String

    var body: some View {
        NavigationStack {
            ContentUnavailableView(title, systemImage: "hammer", description: Text(note))
                .navigationTitle(title)
        }
    }
}

/// CI screenshot scenes for audit packages 7 and 8.
struct PackageSceneView: View {
    @Environment(AppModel.self) private var model
    let scene: String
    let value: String

    var body: some View {
        switch scene {
        case "mosaicScene":
            if model.catalog != nil, let t = model.target(value) {
                MosaicEditorSheet(target: t, filter: nil, rig: model.rig)
            } else {
                ProgressView("Loading the catalog…")
            }
        case "rigScene":
            NavigationStack { RigEditor(rigID: value) }
        case "framingScene":
            NavigationStack {
                if model.catalog != nil, let t = model.target(value) {
                    List { Section("Framing on \(model.rig.name)") { FramingPreview(rig: model.rig, target: t) } }
                        .navigationTitle(t.displayName)
                } else {
                    ProgressView("Loading the catalog…")
                }
            }
        case "fieldScene", "dustScene":
            NavigationStack {
                // "-fieldScene M42:framings" skips the list so both framings fit one screenshot.
                let id = value.split(separator: ":").first.map(String.init) ?? value
                if model.catalog != nil, let t = model.target(id) {
                    List {
                        if scene == "fieldScene" {
                            FieldNeighboursSection(target: t, showsList: !value.hasSuffix(":framings"))
                        } else {
                            BrightnessSection(target: t)
                        }
                    }
                    .navigationTitle(t.displayName)
                    .task { await model.loadFieldGroup(for: t) }
                } else {
                    ProgressView("Loading the catalog…")
                }
            }
        default:
            NavigationStack {
                List { Section { VerdictCardContent(v: .package8Sample(), rigID: model.rig.id) } }
                    .navigationTitle("Sample night")
            }
        }
    }
}

/// AUDIT SCREENSHOTS ONLY (throwaway branch, never merge): demo data and a scroll offset for the CI scenes.
@MainActor
enum AuditScenes {
    /// The bundled real forecast (2026-12-13) moved forward by whole days so it covers tonight.
    nonisolated static func seedForecast(_ cache: ForecastCache) {
        guard cache.load() == nil, let url = Bundle.main.url(forResource: "demo-forecast", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              var root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              var hours = root["HourlyForecast"] as? [[String: Any]] else { return }
        let iso = ISO8601DateFormatter()
        guard let first = (hours.first?["UTCForecastHour"] as? String).flatMap({ iso.date(from: $0) }) else { return }
        let days = ((Date.now.timeIntervalSince(first)) / 86400).rounded(.down)
        for i in hours.indices {
            if let d = (hours[i]["UTCForecastHour"] as? String).flatMap({ iso.date(from: $0) }) {
                hours[i]["UTCForecastHour"] = iso.string(from: d.addingTimeInterval(days * 86400))
            }
        }
        root["HourlyForecast"] = hours
        guard let out = try? JSONSerialization.data(withJSONObject: root) else { return }
        _ = try? cache.store(raw: out, fetchedAt: Date.now.addingTimeInterval(-1500))
    }

    static func run(_ model: AppModel) async {
        let d = UserDefaults.standard
        if d.string(forKey: "demoScene") != nil, model.userLog.plans.isEmpty {
            for _ in 0..<60 where model.rows.isEmpty { try? await Task.sleep(for: .seconds(0.5)) }
            try? await Task.sleep(for: .seconds(1))
            if let choice = await model.buildPlanChoices().first, model.userLog.plans.isEmpty {
                model.savePlan(name: "", entries: model.entries(from: choice), nights: 5)
                if let plan = model.userLog.activePlan, let e = plan.entries.first {
                    model.logHours(2.5, plan: plan.id, entry: e.id, filter: e.goals.first?.filter)
                }
                model.rebuildTracks(debounce: false)
            }
        }
        let y = d.double(forKey: "scrollY")
        guard y > 0 else { return }
        for _ in 0..<40 {
            try? await Task.sleep(for: .seconds(0.75))
            scroll(to: y)
        }
    }

    /// Moves the largest scroll view of the frontmost screen (a sheet's, when one is up) to `y` points down.
    private static func scroll(to y: Double) {
        guard let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first,
              let window = scene.windows.first(where: \.isKeyWindow) ?? scene.windows.first,
              var top = window.rootViewController else { return }
        while let next = top.presentedViewController { top = next }
        var best: UIScrollView?
        func walk(_ v: UIView) {
            if let s = v as? UIScrollView, s.bounds.height > 200, s.contentSize.height > s.bounds.height + 1,
               s.bounds.width * s.bounds.height > (best.map { $0.bounds.width * $0.bounds.height } ?? 0) {
                best = s
            }
            v.subviews.forEach(walk)
        }
        walk(top.view)
        guard let s = best else { return }
        let top0 = -s.adjustedContentInset.top
        let maxY = max(top0, s.contentSize.height - s.bounds.height + s.adjustedContentInset.bottom)
        s.setContentOffset(CGPoint(x: s.contentOffset.x, y: min(top0 + y, maxY)), animated: false)
    }
}
