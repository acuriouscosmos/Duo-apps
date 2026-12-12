import SwiftUI

/// Two panes split on the Duo's hinge: across the middle in portrait, down the middle in
/// landscape. Computed in full-window coordinates, then shifted by the leading/top inset,
/// because the insets are asymmetric (status band top 82, side bar 84). Same as CouponClip.
struct HingeSplit<First: View, Second: View>: View {
    let full: CGSize
    let insets: EdgeInsets
    @ViewBuilder let first: () -> First
    @ViewBuilder let second: () -> Second

    var body: some View {
        if full.width > full.height {
            HStack(spacing: 0) {
                first().frame(width: max(0, full.width / 2 - insets.leading - 0.5))
                Divider()
                second().frame(maxWidth: .infinity)
            }
        } else {
            VStack(spacing: 0) {
                first().frame(height: max(0, full.height / 2 - insets.top - 0.5))
                Divider()
                second().frame(maxHeight: .infinity)
            }
        }
    }
}
