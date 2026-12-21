import SwiftUI

/// Settings is a button, not a tab. Whenever the system draws the bars on the side (the Duo's outer display, and the
/// inner display in landscape) the phone gives the tab bar five places: a sixth tab turned the bar into four tabs and
/// a More button, and Logbook and Settings hid behind it (Jake's screenshots, 2026-12-21; the simulator shows six,
/// so CI cannot see this). With five tabs they all show, and this button sits in the same side bar just above
/// them on every tab's first screen that has a bar (the map has none). It has a title and an icon so the system can
/// place it on the side.
struct SettingsToolbarItem: ToolbarContent {
    let model: AppModel

    var body: some ToolbarContent {
        ToolbarItem(placement: .topBarTrailing) {
            Button("Settings", systemImage: "gearshape") { model.showSettings = true }
        }
    }
}
