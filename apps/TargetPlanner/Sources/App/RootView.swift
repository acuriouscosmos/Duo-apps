import SwiftUI

enum AppTab: Hashable { case tonight, targets, map, plan, logbook }

/// The spec's four tabs plus the sky map and the Logbook (feature audit FS2). On the Duo's outer display the system draws the tab bar on the side.
struct RootView: View {
    @Environment(AppModel.self) private var model
    @State private var tab = AppTab.tonight
    /// -logbookScene watch | mytargets (CI screenshots): which of the two is shown in a sheet.
    @State var projectScene: String?
    /// Launch argument -seasonScene <target id>: shows that target's next 30 nights and season alone (CI screenshots).
    @State private var seasonScene = UserDefaults.standard.string(forKey: "seasonScene")
    /// Audit packages 7 and 8 screenshot scenes: -mosaicScene <target id> (mosaic editor on the active rig),
    /// -rigScene <rig id> (rig editor), -verdictScene 1 (the verdict card on a sample night with every package 8 line).
    /// Sky map Phase F: -framingScene <target id> (the target page's framing preview over real sky).
    /// Audit package 9: -fieldScene <target id>[:framings] (Also in this field and the framings), -dustScene <target id>
    /// (the Brightness section with measured dust).
    /// Target pictures: -pageScene <target id> (the whole target page).
    @State private var packageScene: String? = ["mosaicScene", "rigScene", "verdictScene", "framingScene", "fieldScene",
                                                "dustScene", "pageScene"]
        .first { UserDefaults.standard.string(forKey: $0) != nil }

    var body: some View {
        @Bindable var model = model
        TabView(selection: $tab) {
            Tab("Tonight", systemImage: "moon.stars", value: AppTab.tonight) {
                TonightView()
            }
            Tab("Targets", systemImage: "scope", value: AppTab.targets) {
                TargetsView()
            }
            Tab("Map", systemImage: "map", value: AppTab.map) {
                SkyMapScreen()
            }
            Tab("Plan", systemImage: "calendar.day.timeline.left", value: AppTab.plan) {
                PlanView()
            }
            Tab("Logbook", systemImage: "book.closed", value: AppTab.logbook) {
                LogbookView()
            }
        }
        .onAppear {
            // Launch argument -skymapScene <name>: opens the map on a fixed camera (CI screenshots).
            if let scene = UserDefaults.standard.string(forKey: "skymapScene") {
                model.skyMap.apply(scene: scene)
                tab = .map
            }
            // Launch argument -logbookScene <page>: opens the Logbook on sample hours (CI screenshots, simulator only).
            // -logbookScene watch | mytargets: the same sample with statuses and goals, on Tonight or in My targets.
            // -logbookScene plan: the same sample's plan (four filter goals on its first entry) on the Plan tab.
            // -logbookScene run: a sample run (three targets, 30 nights) on the Plan tab; -lookAhead 1 opens its look ahead.
            if let scene = UserDefaults.standard.string(forKey: "logbookScene") {
                tab = scene == "watch" || scene == "mytargets" ? .tonight : scene == "plan" || scene == "run" ? .plan : .logbook
            }
            // Launch argument -startTab targets | plan | settings: opens on that tab (CI screenshots of its bars).
            switch UserDefaults.standard.string(forKey: "startTab") {
            case "targets": tab = .targets
            case "plan": tab = .plan
            case "settings": model.showSettings = true
            default: break
            }
        }
        // Show on map (target page or the map's search) opens the Map tab.
        .onChange(of: model.skyMap.openMapRequest) { tab = .map }
        .sheet(isPresented: Binding(get: { seasonScene != nil }, set: { if !$0 { seasonScene = nil } })) {
            NavigationStack {
                if model.catalog != nil, let id = seasonScene, let t = model.target(id) {
                    List { SkyHoursSection(target: t, preferred: model.row(for: id)?.filter); SeasonSection(target: t) }.appBackground().navigationTitle(t.displayName)
                } else {
                    ProgressView("Loading the catalog…")
                }
            }
        }
        .sheet(isPresented: Binding(get: { packageScene != nil }, set: { if !$0 { packageScene = nil } })) {
            PackageSceneView(scene: packageScene ?? "", value: UserDefaults.standard.string(forKey: packageScene ?? "") ?? "")
        }
        .task { await applyProjectScene() }
        .sheet(isPresented: Binding(get: { projectScene != nil }, set: { if !$0 { projectScene = nil } })) {
            NavigationStack {
                if projectScene == "mytargets" {
                    MyTargetsView()
                } else {
                    List { ProjectWatchSection() }.appBackground().navigationTitle("Tonight")
                }
            }
        }
        .sheet(isPresented: $model.showSettings) { SettingsView() }
        .safeAreaInset(edge: .top) { StorageBanner() }
        .tint(Theme.accent)
        // Aesthetics audit A1: the app has one look, the dark one, like the sky it shows.
        .preferredColorScheme(.dark)
    }
}

extension RootView {
    /// CI screenshots (simulator only): seeds the sample projects for the watch on Tonight and for My targets.
    func applyProjectScene() async {
        #if targetEnvironment(simulator)
        guard let scene = UserDefaults.standard.string(forKey: "logbookScene"),
              scene == "watch" || ["mytargets", "plan", "run"].contains(scene) else { return }
        for _ in 0..<120 where model.catalog == nil { try? await Task.sleep(for: .milliseconds(250)) }
        if scene == "run" { return model.seedSampleRun() }
        model.seedSampleProjects()
        // The watch is worked out a moment after the statuses change.
        try? await Task.sleep(for: .seconds(3))
        if scene != "plan" { projectScene = scene }
        #endif
    }
}

struct PlaceholderScreen: View {
    let title: String
    let note: String

    var body: some View {
        NavigationStack {
            ContentUnavailableView(title, systemImage: "hammer", description: Text(note))
                .appBackground()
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
        case "pageScene":
            NavigationStack {
                if model.catalog != nil, !model.rows.isEmpty { TargetDetailView(id: value) } else { ProgressView("Loading the catalog…") }
            }
        case "rigScene":
            NavigationStack { RigEditor(rigID: value) }
        case "framingScene":
            NavigationStack {
                if model.catalog != nil, let t = model.target(value) {
                    List { FramingSection(target: t) }.appBackground()
                        .navigationTitle(t.displayName)
                } else {
                    ProgressView("Loading the catalog…")
                }
            }
        case "fieldScene", "dustScene":
            NavigationStack {
                let id = value.split(separator: ":").first.map(String.init) ?? value
                if model.catalog != nil, let t = model.target(id) {
                    List {
                        if scene == "fieldScene" {
                            FramingSection(target: t)
                            FieldNeighboursSection(target: t)
                        } else {
                            BrightnessSection(target: t)
                        }
                    }
                    .appBackground()
                    .navigationTitle(t.displayName)
                    .task { await model.loadFieldGroup(for: t) }
                } else {
                    ProgressView("Loading the catalog…")
                }
            }
        default:
            NavigationStack {
                List { Section { VerdictCardContent(v: .package8Sample(), rigID: model.rig.id) } }.appBackground()
                    .navigationTitle("Sample night")
            }
        }
    }
}
