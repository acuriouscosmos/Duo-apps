import SwiftData
import SwiftUI

struct CouponDetailView: View {
    let coupon: Coupon?
    @Binding var selected: Coupon?

    var body: some View {
        if let coupon, !coupon.isDeleted {
            CouponDetailContent(coupon: coupon, selected: $selected)
                .id(coupon.id)
        } else {
            ContentUnavailableView("No coupon selected", systemImage: "barcode",
                                   description: Text("Pick a coupon to show its barcode."))
        }
    }
}

private struct CouponDetailContent: View {
    let coupon: Coupon
    @Binding var selected: Coupon?
    @Environment(\.modelContext) private var context
    @State private var showRegister = false
    @State private var editing = false
    @State private var confirmDelete = false
    @State private var shareImage: Image?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Button { showRegister = true } label: { BarcodeCard(coupon: coupon) }
                    .buttonStyle(.plain)

                Button { showRegister = true } label: {
                    Label("Show at register", systemImage: "barcode.viewfinder")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)

                VStack(alignment: .leading, spacing: 6) {
                    Text(coupon.value.isEmpty ? coupon.kind.title : coupon.value)
                        .font(.title2.bold())
                    if !coupon.title.isEmpty {
                        Text(coupon.title).font(.body)
                    }
                    Label(coupon.kind.title, systemImage: coupon.kind.symbol)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    expiryLine
                    if !coupon.printedNumber.isEmpty {
                        LabeledContent("Barcode data") {
                            Text(coupon.barcode).font(.caption.monospaced()).textSelection(.enabled)
                        }
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    }
                }

                if let data = coupon.scanImage, let photo = UIImage(data: data) {
                    DisclosureGroup("Receipt photo") {
                        Image(uiImage: photo)
                            .resizable()
                            .scaledToFit()
                            .clipShape(RoundedRectangle(cornerRadius: 8))
                    }
                }
            }
            .padding()
        }
        .navigationTitle(coupon.displayStore)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if let shareImage {
                ToolbarItem(placement: .primaryAction) {
                    ShareLink(item: shareImage,
                              subject: Text(shareSubject),
                              message: Text(shareMessage),
                              preview: SharePreview(shareSubject, image: shareImage))
                }
            }
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    Button("Edit", systemImage: "pencil") { editing = true }
                    Button(coupon.isUsed ? "Mark not used" : "Mark used",
                           systemImage: coupon.isUsed ? "arrow.uturn.backward" : "checkmark") {
                        coupon.usedAt = coupon.isUsed ? nil : .now
                        Reminders.schedule(coupon)
                    }
                    Divider()
                    Button("Delete", systemImage: "trash", role: .destructive) { confirmDelete = true }
                } label: {
                    Label("More", systemImage: "ellipsis.circle")
                }
            }
        }
        .fullScreenCover(isPresented: $showRegister) { RegisterView(coupon: coupon) }
        .sheet(isPresented: $editing) {
            NavigationStack {
                CouponEditView(draft: coupon.draft, title: "Edit coupon") { draft in
                    coupon.apply(draft)
                    if coupon.expires != nil { Reminders.requestPermission() }
                    Reminders.schedule(coupon)
                }
            }
        }
        .confirmationDialog("Delete this coupon?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete", role: .destructive) {
                Reminders.cancel(coupon)
                selected = nil
                context.delete(coupon)
            }
        }
        .task(id: shareKey) { shareImage = ShareCard.render(coupon) }
    }

    @ViewBuilder private var expiryLine: some View {
        if coupon.isUsed, let usedAt = coupon.usedAt {
            Label("Used \(usedAt.formatted(date: .abbreviated, time: .omitted))", systemImage: "checkmark.circle")
                .font(.subheadline).foregroundStyle(.green)
        } else if let expires = coupon.expires {
            let days = daysUntil(expires)
            Label(days < 0 ? "Expired \(expires.formatted(date: .abbreviated, time: .omitted))"
                           : "Expires \(expires.formatted(date: .abbreviated, time: .omitted))",
                  systemImage: "calendar")
                .font(.subheadline)
                .foregroundStyle(days < 0 ? .secondary : (days <= 3 ? Color.red : Color.primary))
        } else {
            Label("No expiry date", systemImage: "calendar")
                .font(.subheadline).foregroundStyle(.secondary)
        }
    }

    private var shareKey: String {
        [coupon.barcode, coupon.formatRaw, coupon.value, coupon.title, coupon.store,
         coupon.expires?.description ?? ""].joined(separator: "|")
    }

    private var shareSubject: String {
        "\(coupon.displayStore) coupon: \(coupon.value.isEmpty ? coupon.kind.title : coupon.value)"
    }

    private var shareMessage: String {
        var parts = [shareSubject]
        if !coupon.title.isEmpty { parts.append(coupon.title) }
        parts.append("Number \(coupon.displayNumber)")
        if let expires = coupon.expires {
            parts.append("Expires \(expires.formatted(date: .abbreviated, time: .omitted))")
        }
        return parts.joined(separator: "\n")
    }
}
