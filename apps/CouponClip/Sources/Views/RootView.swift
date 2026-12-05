import SwiftData
import SwiftUI

/// Branches on size class only (no API tells the Duo's inner display from the outer one).
/// Outer display / book posture → compact → list that pushes the coupon.
/// Inner display → regular → list and coupon side by side, split exactly on the hinge.
struct RootView: View {
    @Environment(\.horizontalSizeClass) private var horizontal
    @Query private var allCoupons: [Coupon]
    @State private var selected: Coupon?
    @State private var scan = ScanController()

    var body: some View {
        GeometryReader { proxy in
            let insets = proxy.safeAreaInsets
            let full = CGSize(width: proxy.size.width + insets.leading + insets.trailing,
                              height: proxy.size.height + insets.top + insets.bottom)
            if horizontal == .regular {
                HingeSplit(full: full, insets: insets) {
                    NavigationStack {
                        CouponListView(selected: $selected, split: true)
                    }
                } second: {
                    NavigationStack {
                        CouponDetailView(coupon: selected, selected: $selected)
                    }
                }
            } else {
                NavigationStack {
                    CouponListView(selected: $selected, split: false)
                        .navigationDestination(item: $selected) { coupon in
                            CouponDetailView(coupon: coupon, selected: $selected)
                        }
                }
            }
        }
        .tint(Color(red: 0.84, green: 0.18, blue: 0.27))
        .environment(scan)
        .fullScreenCover(isPresented: $scan.showCamera) {
            DocumentScanner { pages in
                scan.showCamera = false
                Task { await scan.analyze(pages: pages, existingBarcodes: existingBarcodes) }
            } onCancel: {
                scan.showCamera = false
            }
            .ignoresSafeArea()
        }
        .sheet(isPresented: $scan.showReview) {
            ScanReviewView()
                .environment(scan)
        }
        .onChange(of: scan.pickerItems) { _, items in
            guard !items.isEmpty else { return }
            Task { await scan.loadPicked(existingBarcodes: existingBarcodes) }
        }
        .overlay {
            if scan.isAnalyzing {
                ZStack {
                    Color.black.opacity(0.25).ignoresSafeArea()
                    ProgressView("Reading receipt…")
                        .padding(24)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
                }
            }
        }
    }

    private var existingBarcodes: Set<String> { Set(allCoupons.map(\.barcode)) }
}

/// Two panes split on the Duo's hinge: across the middle in portrait, down the middle in
/// landscape. Computed in full-window coordinates, then shifted by the leading/top inset,
/// because the insets are asymmetric (status band top 82, side bar 84).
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
