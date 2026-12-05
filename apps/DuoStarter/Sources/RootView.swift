import SwiftUI
import UIKit

/// Branches on size class only — Apple: don't branch on idiom, and there is
/// intentionally no API to tell the inner display from the outer one.
/// Outer display → compact width → tabs. Inner display → regular width → split view.
struct RootView: View {
    @Environment(\.horizontalSizeClass) private var horizontal
    @Environment(\.verticalSizeClass) private var vertical
    @State private var log: [LogEntry] = []

    var body: some View {
        GeometryReader { proxy in
            let snapshot = LayoutSnapshot(size: proxy.size,
                                          insets: proxy.safeAreaInsets,
                                          horizontal: horizontal,
                                          vertical: vertical)
            Group {
                if horizontal == .regular {
                    RegularLayout(snapshot: snapshot, log: log)
                } else {
                    CompactLayout(snapshot: snapshot, log: log)
                }
            }
            .onChange(of: snapshot, initial: true) { _, new in
                log.insert(LogEntry(date: .now, snapshot: new), at: 0)
                if log.count > 200 { log.removeLast() }
            }
        }
    }
}

struct CompactLayout: View {
    let snapshot: LayoutSnapshot
    let log: [LogEntry]

    var body: some View {
        TabView {
            Tab("Layout", systemImage: "rectangle.split.2x1") {
                NavigationStack {
                    InspectorList(snapshot: snapshot)
                        .navigationTitle("Layout")
                }
            }
            Tab("Log", systemImage: "list.bullet.rectangle") {
                NavigationStack {
                    LogList(log: log)
                        .navigationTitle("Changes")
                }
            }
        }
    }
}

/// Inner display: fixed 50/50 split so the divider sits on the hinge.
/// (NavigationSplitView collapses to one column at 669 pt portrait.)
struct RegularLayout: View {
    let snapshot: LayoutSnapshot
    let log: [LogEntry]

    var body: some View {
        HStack(spacing: 0) {
            NavigationStack {
                InspectorList(snapshot: snapshot)
                    .navigationTitle("Layout")
            }
            .frame(maxWidth: .infinity)
            Divider()
            NavigationStack {
                LogList(log: log)
                    .navigationTitle("Changes")
            }
            .frame(maxWidth: .infinity)
        }
    }
}

struct InspectorList: View {
    let snapshot: LayoutSnapshot
    @Environment(\.displayScale) private var scale
    @State private var copied = false

    var body: some View {
        List {
            Section("Size classes") {
                row("Horizontal", snapshot.horizontal.label)
                row("Vertical", snapshot.vertical.label)
            }
            Section("Window (points)") {
                row("Full", "\(pt(snapshot.fullSize.width)) × \(pt(snapshot.fullSize.height))")
                row("Safe content", "\(pt(snapshot.size.width)) × \(pt(snapshot.size.height))")
                row("Aspect", String(format: "%.3f", snapshot.aspect))
            }
            Section("Safe-area insets") {
                row("Top", pt(snapshot.insets.top))
                row("Leading", pt(snapshot.insets.leading))
                row("Bottom", pt(snapshot.insets.bottom))
                row("Trailing", pt(snapshot.insets.trailing))
            }
            Section("Display") {
                row("Scale", String(format: "%.1fx", scale))
                row("Pixels", "\(pt(snapshot.fullSize.width * scale)) × \(pt(snapshot.fullSize.height * scale))")
            }
            Section {
                Button(copied ? "Copied" : "Copy report") {
                    UIPasteboard.general.string = snapshot.report(scale: scale)
                    copied = true
                }
            } footer: {
                Text("Open, close, rotate and fold the phone; each change is logged.")
            }
        }
        .onChange(of: snapshot) { _, _ in copied = false }
    }

    private func row(_ title: String, _ value: String) -> some View {
        LabeledContent(title) {
            Text(verbatim: value).monospacedDigit()
        }
    }
}

struct LogList: View {
    let log: [LogEntry]

    var body: some View {
        List(log) { entry in
            VStack(alignment: .leading, spacing: 2) {
                Text(entry.date.formatted(date: .omitted, time: .standard))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text(verbatim: entry.snapshot.summary)
                    .font(.body.monospacedDigit())
            }
        }
        .overlay {
            if log.isEmpty {
                ContentUnavailableView("No changes yet", systemImage: "iphone")
            }
        }
    }
}
