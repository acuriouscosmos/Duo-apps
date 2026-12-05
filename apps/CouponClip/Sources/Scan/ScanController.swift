import Observation
import PhotosUI
import SwiftUI

/// Scan state lives above the layout branches so it survives the app moving between
/// the outer and inner displays mid-scan.
@Observable
final class ScanController {
    var showCamera = false
    var isAnalyzing = false
    var showReview = false
    var drafts: [CouponDraft] = []
    var pickerItems: [PhotosPickerItem] = []

    func analyze(pages: [Data], existingBarcodes: Set<String>) async {
        guard !pages.isEmpty else { return }
        isAnalyzing = true
        var found = await ReceiptAnalyzer.analyze(pages: pages)
        for i in found.indices where existingBarcodes.contains(found[i].barcode) {
            found[i].duplicate = true
            found[i].include = false
        }
        drafts = found
        isAnalyzing = false
        showReview = true
    }

    func loadPicked(existingBarcodes: Set<String>) async {
        let items = pickerItems
        guard !items.isEmpty else { return }
        pickerItems = []
        isAnalyzing = true
        var pages: [Data] = []
        for item in items {
            if let data = try? await item.loadTransferable(type: Data.self) { pages.append(data) }
        }
        isAnalyzing = false
        await analyze(pages: pages, existingBarcodes: existingBarcodes)
    }
}
