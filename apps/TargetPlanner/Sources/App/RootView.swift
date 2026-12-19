import SwiftUI

enum AppTab: Hashable { case tonight, targets, map, plan, settings }

/// The spec's four tabs plus the sky map. On the Duo's outer display the system draws the tab bar on the side.
struct RootView: View {
    @Environment(AppModel.self) private var model
    @State private var tab = AppTab.tonight
    /// Launch argument -seasonScene <target id>: shows that target's season section alone (CI screenshots).
    @State private var seasonScene = UserDefaults.standard.string(forKey: "seasonScene")

    var body: some View {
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
