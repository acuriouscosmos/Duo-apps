import SwiftUI

/// Motion and touch feedback in one place (aesthetics audit D1): a short, restrained set, and every animation here
/// is off with Reduce Motion. Use `motion(value:)` instead of `animation(_:value:)` or `withAnimation`.
private struct MotionModifier<V: Equatable>: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let animation: Animation
    let value: V

    func body(content: Content) -> some View {
        content.animation(reduceMotion ? nil : animation, value: value)
    }
}

/// Content that fades in once when it first appears (the verdict when it is ready).
private struct FadeInModifier: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var shown = false

    func body(content: Content) -> some View {
        content
            .opacity(shown ? 1 : 0)
            .onAppear {
                if reduceMotion {
                    shown = true
                } else {
                    withAnimation(.easeIn(duration: 0.35)) { shown = true }
                }
            }
    }
}

extension View {
    /// Animates changes of `value` unless Reduce Motion is on.
    func motion<V: Equatable>(_ animation: Animation = .snappy, value: V) -> some View {
        modifier(MotionModifier(animation: animation, value: value))
    }

    func fadeIn() -> some View { modifier(FadeInModifier()) }

    /// A success tap when `copied` turns true (not when it resets).
    func copyFeedback(_ copied: Bool) -> some View {
        sensoryFeedback(.success, trigger: copied) { _, now in now }
    }
}

/// The copy symbol: a document that turns into a tick, with a success tap.
struct CopySymbol: View {
    let copied: Bool

    var body: some View {
        Image(systemName: copied ? "checkmark" : "doc.on.doc")
            .contentTransition(.symbolEffect(.replace))
            .copyFeedback(copied)
    }
}

/// A target row's shape while the ranking runs (aesthetics audit D2).
struct TargetRowPlaceholder: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    @AppStorage(TargetImageModel.key) private var picturesOn = true

    var body: some View {
        HStack(spacing: Theme.Space.medium) {
            if picturesOn, !typeSize.isAccessibilitySize {
                Color(.tertiarySystemFill).frame(width: TargetThumbnail.size, height: TargetThumbnail.size)
                    .clipShape(RoundedRectangle(cornerRadius: TargetThumbnail.corner, style: .continuous))
            }
            VStack(alignment: .leading, spacing: Theme.Space.tight) {
                HStack(spacing: Theme.Space.small) {
                    Text("NGC 0000 placeholder").font(.rowTitle).lineLimit(1)
                    Spacer(minLength: Theme.Space.small)
                    Circle().stroke(Color(.tertiarySystemFill), lineWidth: 4).frame(width: 34, height: 34).padding(2)
                }
                Text("0.0 hours · peak 00° · transit 00:00 PM").font(.value).lineLimit(1)
                Text("Placeholder for the notable line").font(.note)
            }
        }
        .redacted(reason: .placeholder)
        .accessibilityHidden(true)
    }
}

/// The verdict card's shape while the verdict is worked out (aesthetics audit D2).
struct VerdictCardPlaceholder: View {
    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.medium) {
            Text("MARGINAL").font(.largeTitle.bold())
            Text("Clear from 00:00 PM to 00:00 AM").font(.headline)
            HStack(spacing: Theme.Space.small) {
                FactTile(label: "Cloud", value: "00%", symbol: "cloud")
                FactTile(label: "Seeing", value: "0 of 5", symbol: "sparkles")
                FactTile(label: "Wind", value: "00 mph", symbol: "wind")
            }
        }
        .redacted(reason: .placeholder)
        .padding(.vertical, Theme.Space.tight)
        .accessibilityElement()
        .accessibilityLabel("Working out tonight's verdict")
    }
}
