import SwiftData
import SwiftUI

/// Edits a draft; `onSave` gets the result. Used for new, existing and just-scanned coupons.
struct CouponEditView: View {
    @State private var draft: CouponDraft
    let title: String
    let onSave: (CouponDraft) -> Void

    @Environment(\.dismiss) private var dismiss
    @Query private var coupons: [Coupon]

    init(draft: CouponDraft, title: String, onSave: @escaping (CouponDraft) -> Void) {
        _draft = State(initialValue: draft)
        self.title = title
        self.onSave = onSave
    }

    var body: some View {
        Form {
            Section("Coupon") {
                TextField("Value, e.g. $3 off $15", text: $draft.value)
                TextField("Description", text: $draft.title, axis: .vertical)
                    .lineLimit(1...4)
                Picker("Type", selection: $draft.kind) {
                    ForEach(CouponKind.allCases) { kind in
                        Label(kind.title, systemImage: kind.symbol).tag(kind)
                    }
                }
            }

            Section("Store") {
                TextField("Store", text: $draft.store)
                if !storeSuggestions.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack {
                            ForEach(storeSuggestions, id: \.self) { name in
                                Button(name) { draft.store = name }
                                    .buttonStyle(.bordered)
                                    .controlSize(.small)
                            }
                        }
                    }
                }
            }

            Section("Expiry") {
                Toggle("Has an expiry date", isOn: hasExpiry)
                if let expires = draft.expires {
                    DatePicker("Expires", selection: Binding(get: { expires }, set: { draft.expires = $0 }),
                               displayedComponents: .date)
                }
            }

            Section {
                TextField("Barcode number", text: $draft.barcode)
                    .font(.body.monospaced())
                    .keyboardType(.asciiCapable)
                    .textInputAutocapitalization(.characters)
                    .autocorrectionDisabled()
                TextField("Number printed on receipt (optional)", text: $draft.printedNumber)
                    .font(.body.monospaced())
                    .keyboardType(.numbersAndPunctuation)
                    .autocorrectionDisabled()
                Picker("Barcode type", selection: $draft.format) {
                    ForEach(BarcodeFormat.allCases) { Text($0.title).tag($0) }
                }
                if !draft.barcode.isEmpty {
                    BarcodeView(payload: draft.barcode, format: draft.format, fallback: draft.barcodeImage)
                        .frame(height: draft.format.isTwoDimensional ? 140 : 90)
                        .frame(maxWidth: .infinity)
                        .padding(8)
                        .background(.white, in: RoundedRectangle(cornerRadius: 8))
                }
            } header: {
                Text("Barcode")
            } footer: {
                if !draft.printedNumber.isEmpty && !draft.barcodeFromText {
                    Text("The barcode holds more than the number printed under it; the register scans the barcode. The printed number is what a cashier would key in.")
                } else if draft.barcodeFromText {
                    Text("No barcode could be decoded, so this number was read from the printed text. Check it against the receipt.")
                } else if !draft.barcode.isEmpty && !BarcodeEncoder.canRender(payload: draft.barcode, format: draft.format) {
                    Text("This barcode type can't be redrawn, so the photo of the barcode is shown at the register.")
                }
            }

            if !draft.details.isEmpty {
                Section("Text read from the receipt") {
                    Text(draft.details)
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }
            }
        }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden()
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Cancel") { dismiss() }
            }
            ToolbarItem(placement: .confirmationAction) {
                Button("Save") {
                    onSave(draft)
                    dismiss()
                }
                .disabled(draft.barcode.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
    }

    private var hasExpiry: Binding<Bool> {
        Binding(
            get: { draft.expires != nil },
            set: { on in
                draft.expires = on
                    ? (draft.expires ?? Calendar.current.date(byAdding: .day, value: 14, to: Calendar.current.startOfDay(for: .now)))
                    : nil
            }
        )
    }

    private var storeSuggestions: [String] {
        let names = Set(coupons.map(\.store).filter { !$0.isEmpty })
            .union(["CVS", "Walgreens", "Target"])
        return names.sorted().filter { $0 != draft.store }
    }
}
