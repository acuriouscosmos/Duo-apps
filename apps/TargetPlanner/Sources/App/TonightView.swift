import PlannerCore
import SwiftUI
import WidgetKit

/// Phase 0: proves the App Group round trip the widgets depend on.
/// Regular width (inner display) splits on the hinge; compact width is one column.
struct TonightView: View {
    @Environment(\.horizontalSizeClass) private var horizontal
    @State private var status = AppGroupStatus()

    var body: some View {
        GeometryReader { proxy in
            let insets = proxy.safeAreaInsets
            let full = CGSize(width: proxy.size.width + insets.leading + insets.trailing,
                              height: proxy.size.height + insets.top + insets.bottom)
            if horizontal == .regular {
                HingeSplit(full: full, insets: insets) {
                    NavigationStack { checkList.navigationTitle("Tonight") }
                } second: {
                    ContentUnavailableView("Conditions", systemImage: "cloud.moon",
                                           description: Text("Forecast and verdict arrive in Phases 1 to 3."))
                }
            } else {
                NavigationStack { checkList.navigationTitle("Tonight") }
            }
        }
        .task { status.writeHeartbeat() }
    }

    private var checkList: some View {
        List {
            Section("Phase 0 check") {
                LabeledContent("App Group", value: status.groupFound ? "found" : "missing")
                LabeledContent("Last write", value: status.lastWrite?.formatted(date: .omitted, time: .standard) ?? "none")
                LabeledContent("Read back", value: status.readBackOK ? "matches" : "no")
                LabeledContent("Writes", value: "\(status.count)")
                if let error = status.error {
                    Text(error).foregroundStyle(.red).font(.footnote)
                }
                Button("Write again and refresh widgets") { status.writeHeartbeat() }
            }
            Section {
                Text("Add the Target Planner widget: it should show the same time and count as \"Last write\" above.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
    }
}

@Observable
final class AppGroupStatus {
    var groupFound = false
    var lastWrite: Date?
    var readBackOK = false
    var count = 0
    var error: String?

    func writeHeartbeat() {
        guard let store = SharedStore.appGroup() else {
            groupFound = false
            error = "No App Group container. Check the entitlement and the AppGroupID key."
            return
        }
        groupFound = true
        do {
            let previous = try store.read(Heartbeat.self, from: Heartbeat.fileName)
            let beat = Heartbeat(writtenAt: .now, count: (previous?.count ?? 0) + 1)
            try store.write(beat, as: Heartbeat.fileName)
            let back = try store.read(Heartbeat.self, from: Heartbeat.fileName)
            readBackOK = back?.count == beat.count
            lastWrite = beat.writtenAt
            count = beat.count
            error = nil
            WidgetCenter.shared.reloadAllTimelines()
        } catch {
            self.error = "App Group write failed: \(error.localizedDescription)"
        }
    }
}
