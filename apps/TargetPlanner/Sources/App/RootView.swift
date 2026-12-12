import SwiftUI

/// Four tabs per the spec. On the Duo's outer display the system draws the tab bar on the side.
struct RootView: View {
    var body: some View {
        TabView {
            Tab("Tonight", systemImage: "moon.stars") {
                TonightView()
            }
            Tab("Targets", systemImage: "scope") {
                PlaceholderScreen(title: "Targets", note: "Ranked list arrives in Phase 2.")
            }
            Tab("Plan", systemImage: "calendar.day.timeline.left") {
                PlaceholderScreen(title: "Plan", note: "Plan my night arrives in Phase 4.")
            }
            Tab("Settings", systemImage: "gearshape") {
                PlaceholderScreen(title: "Settings", note: "API key entry arrives in Phase 1.")
            }
        }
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
