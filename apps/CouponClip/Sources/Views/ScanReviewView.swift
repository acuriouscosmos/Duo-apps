import SwiftData
import SwiftUI

/// What the scanner found, before anything is saved. Checked rows get saved.
struct ScanReviewView: View {
    @Environment(ScanController.self) private var scan
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        @Bindable var scan = scan
        NavigationStack {
            List {
                if scan.drafts.isEmpty {
                    ContentUnavailableView {
                        Label("No coupons found", systemImage: "doc.text.magnifyingglass")
                    } description: {
                        Text("Lay the receipt flat in good light and get each coupon's barcode in the shot. Long receipts can be scanned in several pages.")
                    }
                } else {
                    Section {
                        ForEach($scan.drafts) { $draft in
                            HStack(spacing: 12) {
                                Button {
                                    $draft.include.wrappedValue.toggle()
                                } label: {
                                    Image(systemName: draft.include ? "checkmark.circle.fill" : "circle")
                                        .font(.title2)
                                        .foregroundStyle(draft.include ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                                }
                                .buttonStyle(.borderless)
                                .accessibilityLabel(draft.include ? "Will be saved" : "Won't be saved")

                                NavigationLink {
                                    CouponEditView(draft: draft, title: "Check coupon") { edited in
                                        var updated = edited
                                        updated.include = true
                                        $draft.wrappedValue = updated
                                    }
                                } label: {
                                    DraftRow(draft: draft)
                                }
                            }
                        }
                    } footer: {
                        Text("Unchecked rows look like the receipt's own barcode or a coupon you already saved. Tap a row to fix anything that was misread.")
                    }
                }
            }
            .navigationTitle(scan.drafts.count == 1 ? "1 barcode found" : "\(scan.drafts.count) barcodes found")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { close() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(saveTitle) { save() }
                        .disabled(selectedCount == 0)
                }
            }
        }
        .interactiveDismissDisabled(selectedCount > 0)
    }

    private var selectedCount: Int { scan.drafts.filter(\.include).count }
    private var saveTitle: String { selectedCount == 0 ? "Save" : "Save \(selectedCount)" }

    private func save() {
        let chosen = scan.drafts.filter(\.include)
        for draft in chosen {
            let coupon = Coupon(draft: draft)
            context.insert(coupon)
            Reminders.schedule(coupon)
        }
        if chosen.contains(where: { $0.expires != nil }) { Reminders.requestPermission() }
        close()
    }

    private func close() {
        scan.drafts = []
        scan.showReview = false
        dismiss()
    }
}

private struct DraftRow: View {
    let draft: CouponDraft

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline) {
                Text(draft.value.isEmpty ? draft.kind.title : draft.value).font(.headline)
                Spacer()
                if let expires = draft.expires {
                    Text(expires.formatted(.dateTime.month(.abbreviated).day().year(.twoDigits)))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Text(draft.title).font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
            Text(draft.store.isEmpty ? "Unknown store" : draft.store).font(.caption).foregroundStyle(.secondary)
            BarcodeView(payload: draft.barcode, format: draft.format, fallback: draft.barcodeImage)
                .frame(height: 36)
                .frame(maxWidth: 200, alignment: .leading)
                .padding(4)
                .background(.white, in: RoundedRectangle(cornerRadius: 4))
            if draft.duplicate {
                Label("Already saved", systemImage: "doc.on.doc").font(.caption).foregroundStyle(.orange)
            }
            if draft.barcodeFromText {
                Label("Number read from text — check it", systemImage: "exclamationmark.triangle")
                    .font(.caption).foregroundStyle(.orange)
            }
        }
        .padding(.vertical, 2)
    }
}
