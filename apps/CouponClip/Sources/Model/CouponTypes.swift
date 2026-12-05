import Foundation

/// What a coupon does. Used for the "by type" grouping.
nonisolated enum CouponKind: String, CaseIterable, Codable, Sendable, Identifiable {
    case offPurchase, offItem, percentOff, rewards, freeItem, other

    var id: String { rawValue }

    var title: String {
        switch self {
        case .offPurchase: "$ off purchase"
        case .offItem: "$ off item"
        case .percentOff: "% off"
        case .rewards: "Rewards / ExtraBucks"
        case .freeItem: "Free / BOGO"
        case .other: "Other"
        }
    }

    var symbol: String {
        switch self {
        case .offPurchase: "cart"
        case .offItem: "tag"
        case .percentOff: "percent"
        case .rewards: "star.circle"
        case .freeItem: "gift"
        case .other: "ticket"
        }
    }
}

/// Barcode symbologies the app knows. The ones without an encoder fall back to the
/// barcode cropped from the receipt photo.
nonisolated enum BarcodeFormat: String, CaseIterable, Codable, Sendable, Identifiable {
    case code128, ean13, ean8, upcE, itf, code39, pdf417, qr, aztec, dataMatrix, other

    var id: String { rawValue }

    var title: String {
        switch self {
        case .code128: "Code 128"
        case .ean13: "EAN-13 / UPC-A"
        case .ean8: "EAN-8"
        case .upcE: "UPC-E"
        case .itf: "Interleaved 2 of 5"
        case .code39: "Code 39"
        case .pdf417: "PDF417"
        case .qr: "QR code"
        case .aztec: "Aztec"
        case .dataMatrix: "Data Matrix"
        case .other: "Other"
        }
    }

    var isTwoDimensional: Bool {
        switch self {
        case .pdf417, .qr, .aztec, .dataMatrix: true
        default: false
        }
    }
}

/// An editable, Sendable copy of a coupon: what the scanner produces and the edit form works on.
nonisolated struct CouponDraft: Sendable, Identifiable, Equatable {
    var id = UUID()
    var store = ""
    var kind = CouponKind.other
    var title = ""
    var value = ""
    var details = ""
    var barcode = ""
    var format = BarcodeFormat.code128
    var expires: Date?
    var scanImage: Data?
    var barcodeImage: Data?
    /// Digits printed under the barcode, when they differ from what the barcode encodes
    /// (CVS prints a short code; the barcode holds a longer one). Cashiers can key this in.
    var printedNumber = ""
    /// Number came from OCR of printed digits, not from decoding a barcode.
    var barcodeFromText = false
    /// Checked in the review list.
    var include = true
    /// Barcode already saved in the app.
    var duplicate = false
}
