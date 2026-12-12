import PlannerCore
import SwiftUI
import WidgetKit

@main
struct TargetPlannerWidgets: WidgetBundle {
    var body: some Widget {
        HeartbeatWidget()
    }
}

/// Phase 0 placeholder: shows what the app last wrote to the shared keychain item.
struct HeartbeatWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "Heartbeat", provider: HeartbeatProvider()) { entry in
            HeartbeatView(entry: entry)
                .containerBackground(.black, for: .widget)
        }
        .configurationDisplayName("Target Planner check")
        .description("Shows the last time the app wrote its shared data.")
        .supportedFamilies([.systemSmall, .accessoryRectangular])
    }
}

struct HeartbeatEntry: TimelineEntry {
    let date: Date
    let beat: Heartbeat?
    let groupFound: Bool
}

struct HeartbeatProvider: TimelineProvider {
    func placeholder(in context: Context) -> HeartbeatEntry {
        HeartbeatEntry(date: .now, beat: Heartbeat(writtenAt: .now, count: 1), groupFound: true)
    }

    func getSnapshot(in context: Context, completion: @escaping (HeartbeatEntry) -> Void) {
        completion(current())
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<HeartbeatEntry>) -> Void) {
        // The app reloads timelines after each write; nothing to schedule here.
        completion(Timeline(entries: [current()], policy: .never))
    }

    private func current() -> HeartbeatEntry {
        guard let store = SharedFeedStore.sharedKeychain() else {
            return HeartbeatEntry(date: .now, beat: nil, groupFound: false)
        }
        let beat = try? store.read(Heartbeat.self, from: Heartbeat.key)
        return HeartbeatEntry(date: .now, beat: beat, groupFound: true)
    }
}

struct HeartbeatView: View {
    @Environment(\.widgetFamily) private var family
    let entry: HeartbeatEntry

    var body: some View {
        switch family {
        case .accessoryRectangular:
            VStack(alignment: .leading) {
                Text("Target Planner").font(.headline)
                Text(line)
            }
        default:
            VStack(alignment: .leading, spacing: 6) {
                Image(systemName: "scope").foregroundStyle(.yellow)
                Text("Shared data").font(.caption).foregroundStyle(.secondary)
                Text(line).font(.headline).foregroundStyle(.white)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var line: String {
        guard entry.groupFound else { return "No shared keychain" }
        guard let beat = entry.beat else { return "Open the app once" }
        return "#\(beat.count) at \(beat.writtenAt.formatted(date: .omitted, time: .shortened))"
    }
}
