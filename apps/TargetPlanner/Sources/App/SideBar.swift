import SwiftUI

/// On the Duo's outer display the system stacks a screen's toolbar buttons above the tabs in one side bar, and on the
/// phone the six tabs then did not all show (Jake, 2026-12-21: Logbook and Settings needed a scroll or the overflow
/// button). The side bar cannot be made longer, so the app's own buttons stay in the bar across the top, beside the
/// title, and the side bar holds the tabs (and the system's Back button on a pushed page).
/// Apple, "Adjusting bar behavior on iPhone Duo": `axisBehavior(.horizontalOnly)`, iOS 27.1.
extension ToolbarContent {
    @ToolbarContentBuilder
    func topBarOnly() -> some ToolbarContent {
        if #available(iOS 27.1, *) {
            axisBehavior(.horizontalOnly)
        } else {
            self
        }
    }
}
