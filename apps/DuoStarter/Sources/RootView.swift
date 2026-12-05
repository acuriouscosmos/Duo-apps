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

/// Inner display: two panes split exactly on the hinge.
/// Hinge runs across the middle in portrait and down the middle in landscape.
/// The split is computed in full-window coordinates, then converted to the safe area,
/// so status band (top 82) and side bar (84) don't shift it off the hinge.
struct RegularLayout: View {
    let snapshot: LayoutSnapshot
    let log: [LogEntry]

    var body: some View {
        let full = snapshot.fullSize
        let insets = snapshot.insets
        if full.width > full.height {
            // Landscape: vertical hinge at full.width / 2.
            let firstWidth = max(0, full.width / 2 - insets.leading - 0.5)
            HStack(spacing: 0) {
                inspectorPane.frame(width: firstWidth)
                Divider()
                logPane.frame(maxWidth: .infinity)
            }
        } else {
            // Portrait: horizontal hinge at full.height / 2.
            let firstHeight = max(0, full.height / 2 - insets.top - 0.5)
            VStack(spacing: 0) {
                inspectorPane.frame(height: firstHeight)
                Divider()
                logPane.frame(maxHeight: .infinity)
            }
        }
    }

    private var inspectorPane: some View {
        NavigationStack {
            InspectorList(snapshot: snapshot)
                .navigationTitle("Layout")
                .navigationBarTitleDisplayMode(.inline)
        }
    }

    private var logPane: some View {
        NavigationStack {
            LogList(log: log)
                .navigationTitle("Changes")
                .navigationBarTitleDisplayMode(.inline)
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
