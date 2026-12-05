import SwiftData
import SwiftUI

@main
struct CouponClipApp: App {
    var body: some Scene {
        WindowGroup {
            RootView()
        }
        .modelContainer(for: Coupon.self)
    }
}
