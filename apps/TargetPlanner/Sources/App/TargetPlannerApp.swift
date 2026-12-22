import SwiftUI

@main
struct TargetPlannerApp: App {
    @State private var model = AppModel.shared
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(model)
                .task(id: scenePhase) {
                    if scenePhase == .active { await model.appBecameActive() }
                }
        }
        // Spec: background refresh keeps the widgets and the 4 PM notification current.
        .backgroundTask(.appRefresh(AppModel.refreshTaskID)) { [model] in
            await model.backgroundRefresh()
        }
    }
}
