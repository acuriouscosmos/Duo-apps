import SwiftUI
import UIKit

/// Crisp redrawn barcode; falls back to the barcode cropped from the receipt photo.
struct BarcodeView: View {
    let payload: String
    let format: BarcodeFormat
    var fallback: Data?

    var body: some View {
        if let cg = BarcodeEncoder.cgImage(payload: payload, format: format, scale: 4) {
            Image(decorative: cg, scale: 1)
                .resizable()
                .interpolation(.none)
                .aspectRatio(contentMode: .fit)
                .accessibilityLabel("Barcode \(payload)")
        } else if let fallback, let photo = UIImage(data: fallback) {
            Image(uiImage: photo)
                .resizable()
                .aspectRatio(contentMode: .fit)
                .accessibilityLabel("Barcode photo")
        } else {
            ContentUnavailableView("Can't draw this barcode", systemImage: "barcode",
                                   description: Text("Check the number and barcode type in Edit."))
        }
    }
}

/// White card so the barcode has contrast in dark mode too.
struct BarcodeCard: View {
    let coupon: Coupon

    var body: some View {
        VStack(spacing: 8) {
            BarcodeView(payload: coupon.barcode, format: coupon.format, fallback: coupon.barcodeImage)
                .frame(maxHeight: coupon.format.isTwoDimensional ? 200 : 140)
            Text(coupon.displayNumber)
                .font(.callout.monospaced())
                .foregroundStyle(.black)
                .lineLimit(1)
                .minimumScaleFactor(0.5)
        }
        .padding(16)
        .frame(maxWidth: .infinity)
        .background(.white, in: RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(.black.opacity(0.1)))
    }
}

/// Full-screen barcode for the cashier: white, full brightness, screen stays awake.
struct RegisterView: View {
    let coupon: Coupon
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @State private var savedBrightness: CGFloat?

    var body: some View {
        ZStack {
            Color.white.ignoresSafeArea()
            VStack(spacing: 18) {
                Text(coupon.value.isEmpty ? coupon.kind.title : coupon.value)
                    .font(.title.bold())
                Text(coupon.title)
                    .font(.headline)
                    .opacity(0.7)
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
                BarcodeView(payload: coupon.barcode, format: coupon.format, fallback: coupon.barcodeImage)
                    .frame(maxHeight: 320)
                Text(coupon.displayNumber)
                    .font(.title3.monospaced())
                    .textSelection(.enabled)
                    .lineLimit(1)
                    .minimumScaleFactor(0.5)
                HStack(spacing: 12) {
                    if !coupon.isUsed {
                        Button("Mark used", systemImage: "checkmark") {
                            coupon.usedAt = .now
                            Reminders.schedule(coupon)
                            dismiss()
                        }
                        .buttonStyle(.bordered)
                    }
                    Button("Done") { dismiss() }
                        .buttonStyle(.borderedProminent)
                }
                .controlSize(.large)
            }
            .foregroundStyle(.black)
            .padding(24)
        }
        .environment(\.colorScheme, .light)
        .onAppear(perform: brighten)
        .onDisappear(perform: restore)
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { brighten() } else { restore() }
        }
    }

    private var screen: UIScreen? {
        UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive }?
            .screen
    }

    private func brighten() {
        UIApplication.shared.isIdleTimerDisabled = true
        guard let screen else { return }
        if savedBrightness == nil { savedBrightness = screen.brightness }
        screen.brightness = 1
    }

    private func restore() {
        UIApplication.shared.isIdleTimerDisabled = false
        if let savedBrightness, let screen { screen.brightness = savedBrightness }
        savedBrightness = nil
    }
}

/// Image shared from the coupon screen: value, description, barcode and expiry.
struct ShareCard: View {
    let coupon: Coupon

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(coupon.displayStore).font(.subheadline.weight(.semibold)).opacity(0.6)
            Text(coupon.value.isEmpty ? coupon.kind.title : coupon.value).font(.title.bold())
            if !coupon.title.isEmpty { Text(coupon.title).font(.body) }
            BarcodeView(payload: coupon.barcode, format: coupon.format, fallback: coupon.barcodeImage)
                .frame(height: coupon.format.isTwoDimensional ? 200 : 110)
                .frame(maxWidth: .infinity)
            Text(coupon.displayNumber).font(.callout.monospaced()).frame(maxWidth: .infinity)
            if let expires = coupon.expires {
                Text("Expires \(expires.formatted(date: .abbreviated, time: .omitted))").font(.footnote).opacity(0.7)
            }
        }
        .foregroundStyle(.black)
        .padding(20)
        .frame(width: 360)
        .background(.white)
    }

    static func render(_ coupon: Coupon) -> Image? {
        let renderer = ImageRenderer(content: ShareCard(coupon: coupon).environment(\.colorScheme, .light))
        renderer.scale = 3
        guard let image = renderer.uiImage else { return nil }
        return Image(uiImage: image)
    }
}
