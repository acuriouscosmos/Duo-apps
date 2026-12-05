import Foundation
import SwiftData

@Model
final class Coupon {
    var id: UUID = UUID()
    var store: String = ""
    var kindRaw: String = CouponKind.other.rawValue
    var title: String = ""
    var value: String = ""
    /// All text read from the receipt for this coupon.
    var details: String = ""
    var barcode: String = ""
    var formatRaw: String = BarcodeFormat.code128.rawValue
    /// Start of the last day the coupon is valid.
    var expires: Date?
    var addedAt: Date = Date.now
    var usedAt: Date?
    /// Crop of the coupon from the receipt photo.
    @Attribute(.externalStorage) var scanImage: Data?
    /// Crop of just the barcode; shown when the barcode type can't be redrawn.
    @Attribute(.externalStorage) var barcodeImage: Data?

    init(draft: CouponDraft) {
        id = draft.id
        store = draft.store.trimmingCharacters(in: .whitespacesAndNewlines)
        kindRaw = draft.kind.rawValue
        title = draft.title.trimmingCharacters(in: .whitespacesAndNewlines)
        value = draft.value.trimmingCharacters(in: .whitespacesAndNewlines)
        details = draft.details
        barcode = draft.barcode.trimmingCharacters(in: .whitespacesAndNewlines)
        formatRaw = draft.format.rawValue
        expires = draft.expires.map { Calendar.current.startOfDay(for: $0) }
        addedAt = .now
        scanImage = draft.scanImage
        barcodeImage = draft.barcodeImage
    }

    var kind: CouponKind {
        get { CouponKind(rawValue: kindRaw) ?? .other }
        set { kindRaw = newValue.rawValue }
    }

    var format: BarcodeFormat {
        get { BarcodeFormat(rawValue: formatRaw) ?? .other }
        set { formatRaw = newValue.rawValue }
    }

    var isUsed: Bool { usedAt != nil }

    func isExpired(now: Date = .now) -> Bool {
        guard let expires else { return false }
        return expires < Calendar.current.startOfDay(for: now)
    }

    var isActive: Bool { !isUsed && !isExpired() }

    var displayStore: String { store.isEmpty ? "Unknown store" : store }

    var draft: CouponDraft {
        CouponDraft(id: id, store: store, kind: kind, title: title, value: value, details: details,
                    barcode: barcode, format: format, expires: expires,
                    scanImage: scanImage, barcodeImage: barcodeImage)
    }

    func apply(_ d: CouponDraft) {
        store = d.store.trimmingCharacters(in: .whitespacesAndNewlines)
        kind = d.kind
        title = d.title.trimmingCharacters(in: .whitespacesAndNewlines)
        value = d.value.trimmingCharacters(in: .whitespacesAndNewlines)
        barcode = d.barcode.trimmingCharacters(in: .whitespacesAndNewlines)
        format = d.format
        expires = d.expires.map { Calendar.current.startOfDay(for: $0) }
    }
}
