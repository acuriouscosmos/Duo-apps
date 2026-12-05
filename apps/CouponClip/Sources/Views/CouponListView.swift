import PhotosUI
import SwiftData
import SwiftUI

enum Grouping: String, CaseIterable, Identifiable {
    case store, type
    var id: String { rawValue }
    var title: String { self == .store ? "Store" : "Type" }
}

enum ListFilter: String, CaseIterable, Identifiable {
    case active, archive
    var id: String { rawValue }
    var title: String { self == .active ? "Active" : "Used & expired" }
}

struct CouponListView: View {
    @Binding var selected: Coupon?
    let split: Bool

    @Query(sort: \Coupon.addedAt, order: .reverse) private var coupons: [Coupon]
    @Environment(\.modelContext) private var context
    @Environment(ScanController.self) private var scan
    @AppStorage("grouping") private var grouping: Grouping = .store
    @State private var filter: ListFilter = .active
    @State private var search = ""
    @State private var showSettings = false
    @State private var addingManually = false

    var body: some View {
        @Bindable var scan = scan
        List {
            ForEach(sections, id: \.title) { section in
                Section(section.title) {
                    ForEach(section.items) { coupon in
                        row(coupon)
                    }
                }
            }
        }
        .overlay { emptyState }
        .searchable(text: $search, prompt: "Search coupons")
        .safeAreaInset(edge: .top, spacing: 0) {
            Picker("Show", selection: $filter) {
                ForEach(ListFilter.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            .padding(.horizontal)
            .padding(.vertical, 6)
            .background(.bar)
        }
        .navigationTitle("Coupons")
        .navigationBarTitleDisplayMode(split ? .inline : .automatic)
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Menu {
                    Picker("Group by", selection: $grouping) {
                        ForEach(Grouping.allCases) { Text("By \($0.title.lowercased())").tag($0) }
                    }
                    Divider()
                    Button("Settings", systemImage: "gear") { showSettings = true }
                } label: {
                    Label("Options", systemImage: "line.3.horizontal.decrease.circle")
                }
            }
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    if DocumentScanner.isSupported {
                        Button("Scan receipt", systemImage: "doc.viewfinder") { scan.showCamera = true }
                    }
                    PhotosPicker(selection: $scan.pickerItems, matching: .images) {
                        Label("Choose photos", systemImage: "photo.on.rectangle")
                    }
                    Button("Add manually", systemImage: "square.and.pencil") { addingManually = true }
                } label: {
                    Label("Add", systemImage: "plus")
                }
            }
        }
        .sheet(isPresented: $showSettings) { SettingsView() }
        .sheet(isPresented: $addingManually) {
            NavigationStack {
                CouponEditView(draft: CouponDraft(format: .code128), title: "New coupon") { draft in
                    let coupon = Coupon(draft: draft)
                    context.insert(coupon)
                    if coupon.expires != nil { Reminders.requestPermission() }
                    Reminders.schedule(coupon)
                    selected = coupon
                }
            }
        }
    }

    // MARK: Rows

    private func row(_ coupon: Coupon) -> some View {
        Button {
            selected = coupon
        } label: {
            CouponRow(coupon: coupon)
        }
        .buttonStyle(.plain)   // a default button in a List tints the whole row with the accent colour
        .listRowBackground(split && selected?.id == coupon.id ? Color.accentColor.opacity(0.14) : nil)
        .swipeActions(edge: .leading) {
            Button(coupon.isUsed ? "Restore" : "Used", systemImage: coupon.isUsed ? "arrow.uturn.backward" : "checkmark") {
                coupon.usedAt = coupon.isUsed ? nil : .now
                Reminders.schedule(coupon)
            }
            .tint(.green)
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            Button("Delete", systemImage: "trash", role: .destructive) {
                if selected?.id == coupon.id { selected = nil }
                Reminders.cancel(coupon)
                context.delete(coupon)
            }
        }
    }

    @ViewBuilder private var emptyState: some View {
        if sections.isEmpty {
            if !search.isEmpty {
                ContentUnavailableView.search(text: search)
            } else if filter == .archive {
                ContentUnavailableView("Nothing here yet", systemImage: "archivebox",
                                       description: Text("Coupons you mark used, and ones that expire, end up here."))
            } else {
                ContentUnavailableView {
                    Label("No coupons yet", systemImage: "ticket")
                } description: {
                    Text("Scan a receipt or choose a photo of one. Each coupon with a barcode becomes its own card.")
                } actions: {
                    if DocumentScanner.isSupported {
                        Button("Scan receipt") { scan.showCamera = true }
                            .buttonStyle(.borderedProminent)
                    }
                }
            }
        }
    }

    // MARK: Grouping

    private var visible: [Coupon] {
        let query = search.trimmingCharacters(in: .whitespaces)
        return coupons.filter { coupon in
            guard (filter == .active) == coupon.isActive else { return false }
            guard !query.isEmpty else { return true }
            return [coupon.title, coupon.store, coupon.value, coupon.barcode, coupon.details]
                .contains { $0.localizedCaseInsensitiveContains(query) }
        }
    }

    private var sections: [(title: String, items: [Coupon])] {
        let items = visible
        switch grouping {
        case .store:
            let groups = Dictionary(grouping: items, by: \.displayStore)
            return groups.keys.sorted().map { (title: $0, items: groups[$0]!.sorted(by: Self.order)) }
        case .type:
            let groups = Dictionary(grouping: items, by: \.kind)
            return CouponKind.allCases.compactMap { kind in
                guard let list = groups[kind] else { return nil }
                return (title: kind.title, items: list.sorted(by: Self.order))
            }
        }
    }

    /// Soonest expiry first; undated after dated; then newest.
    static func order(_ a: Coupon, _ b: Coupon) -> Bool {
        switch (a.expires, b.expires) {
        case let (x?, y?) where x != y: x < y
        case (.some, nil): true
        case (nil, .some): false
        default: a.addedAt > b.addedAt
        }
    }
}

struct CouponRow: View {
    let coupon: Coupon

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: coupon.kind.symbol)
                .font(.title3)
                .foregroundStyle(.tint)
                .frame(width: 30)
            VStack(alignment: .leading, spacing: 2) {
                Text(coupon.value.isEmpty ? coupon.kind.title : coupon.value)
                    .font(.headline)
                    .foregroundStyle(.primary)
                if !coupon.title.isEmpty {
                    Text(coupon.title)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
                Text(coupon.displayStore)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            ExpiryBadge(coupon: coupon)
        }
        .contentShape(Rectangle())
    }
}

struct ExpiryBadge: View {
    let coupon: Coupon

    var body: some View {
        if coupon.isUsed {
            badge("Used", .secondary)
        } else if let expires = coupon.expires {
            let days = daysUntil(expires)
            badge(label(days, expires), color(days))
        }
    }

    private func badge(_ text: String, _ color: Color) -> some View {
        Text(text)
            .font(.caption.weight(.semibold))
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(color.opacity(0.15), in: Capsule())
            .foregroundStyle(color)
    }

    private func label(_ days: Int, _ date: Date) -> String {
        switch days {
        case ..<0: "Expired"
        case 0: "Today"
        case 1: "Tomorrow"
        case 2..<7: "\(days) days"
        default: date.formatted(.dateTime.month(.abbreviated).day())
        }
    }

    private func color(_ days: Int) -> Color {
        switch days {
        case ..<0: .secondary
        case 0...3: .red
        case 4...7: .orange
        default: .secondary
        }
    }
}

func daysUntil(_ date: Date, from now: Date = .now) -> Int {
    let cal = Calendar.current
    return cal.dateComponents([.day], from: cal.startOfDay(for: now), to: cal.startOfDay(for: date)).day ?? 0
}
