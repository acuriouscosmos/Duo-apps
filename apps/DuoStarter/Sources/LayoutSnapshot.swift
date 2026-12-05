import SwiftUI

/// One reading of the window's layout environment. Recorded every time it changes
/// (open, close, rotate, fold, Split View) so real Duo geometry can be captured on device.
struct LayoutSnapshot: Equatable {
    var size: CGSize
    var insets: EdgeInsets
    var horizontal: UserInterfaceSizeClass?
    var vertical: UserInterfaceSizeClass?

    var fullSize: CGSize {
        CGSize(width: size.width + insets.leading + insets.trailing,
               height: size.height + insets.top + insets.bottom)
    }

    var aspect: Double {
        let w = fullSize.width, h = fullSize.height
        guard min(w, h) > 0 else { return 0 }
        return Double(max(w, h) / min(w, h))
    }

    var summary: String {
        "\(horizontal.label)/\(vertical.label)  \(pt(fullSize.width))×\(pt(fullSize.height)) pt"
            + "  insets \(pt(insets.top))/\(pt(insets.leading))/\(pt(insets.bottom))/\(pt(insets.trailing))"
    }

    func report(scale: CGFloat) -> String {
        """
        Size classes (h/v): \(horizontal.label) / \(vertical.label)
        Window: \(pt(fullSize.width)) × \(pt(fullSize.height)) pt (aspect \(String(format: "%.3f", aspect)))
        Safe content: \(pt(size.width)) × \(pt(size.height)) pt
        Insets t/l/b/r: \(pt(insets.top)) / \(pt(insets.leading)) / \(pt(insets.bottom)) / \(pt(insets.trailing)) pt
        Scale: \(String(format: "%.1f", scale))x → \(pt(fullSize.width * scale)) × \(pt(fullSize.height * scale)) px
        """
    }
}

func pt(_ value: CGFloat) -> String {
    String(format: "%.0f", value)
}

extension Optional where Wrapped == UserInterfaceSizeClass {
    var label: String {
        switch self {
        case .compact?: "compact"
        case .regular?: "regular"
        default: "unknown"
        }
    }
}

struct LogEntry: Identifiable {
    let id = UUID()
    let date: Date
    let snapshot: LayoutSnapshot
}
