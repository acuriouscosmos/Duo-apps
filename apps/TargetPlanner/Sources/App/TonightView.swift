import PlannerCore
import SwiftUI

/// Tonight: verdict, conditions timeline, warnings, top targets, darkness and forecast status.
/// Regular width (inner display) splits on the hinge: verdict and timeline first, top targets second
/// (build plan, Phase 3). Compact width is one column.
struct TonightView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.horizontalSizeClass) private var horizontal

    var body: some View {
        GeometryReader { proxy in
            let insets = proxy.safeAreaInsets
            let full = CGSize(width: proxy.size.width + insets.leading + insets.trailing,
                              height: proxy.size.height + insets.top + insets.bottom)
            if horizontal == .regular {
                HingeSplit(full: full, insets: insets) {
                    NavigationStack {
                        List {
                            verdictSection
                            darknessSection
                            forecastSection
                        }
                        .refreshable { await model.manualRefresh() }
                        .navigationTitle("Tonight")
                        .toolbar { ToolbarItem(placement: .topBarTrailing) { RigPicker() } }
                    }
                } second: {
                    NavigationStack {
                        List { planSection; topSection }
                            .navigationTitle("Top targets")
                            .toolbar {
                                ToolbarItem(placement: .topBarTrailing) {
                                    NavigationLink("Hourly") { HourlyConditionsList().navigationTitle("Hourly") }
                                }
                            }
                    }
                }
            } else {
                NavigationStack {
                    List {
                        verdictSection
                        planSection
                        topSection
                        darknessSection
                        forecastSection
                    }
                    .refreshable { await model.manualRefresh() }
                    .navigationTitle("Tonight")
                    .toolbar {
                        ToolbarItem(placement: .topBarLeading) { RigPicker() }
                        ToolbarItem(placement: .topBarTrailing) {
                            NavigationLink("Hourly") { HourlyConditionsList().navigationTitle("Hourly") }
                        }
                    }
                }
            }
        }
    }

    private var verdictSection: some View {
        Section {
            VerdictCard()
            ConditionsTimeline()
        }
    }

    private var topSection: some View {
        Section {
            if model.topTargets(5).isEmpty {
                RankTimeReadout()
            }
            ForEach(model.topTargets(5)) { row in
                NavigationLink {
                    TargetDetailView(id: row.target.id)
                } label: {
                    TargetRow(row: row)
                }
            }
        } header: {
            Text(model.nightOffset == 0 ? "Top targets on \(model.rig.id)"
                                        : "Top targets on \(model.rig.id), \(model.nightLabel(model.nightOffset))")
        }
    }

    @ViewBuilder private var planSection: some View {
        if let plan = model.userLog.activePlan {
            Section {
                ForEach(plan.entries) { e in
                    let t = model.tonightPlan?.planID == plan.id ? model.tonightPlan?.timing(e.id) : nil
                    HStack {
                        Circle().fill(PlanTimeline.color(for: plan.entries.firstIndex(of: e) ?? 0)).frame(width: 8, height: 8)
                        Text("\(e.targetName) with \(model.filterTonight(e).rawValue)")
                        Spacer()
                        if let d = t?.dropped {
                            Text(d == .notUp ? "Not tonight" : d == .goalMet ? "Hours reached" : "Dropped").foregroundStyle(.secondary)
                        } else if let s = t?.start, let end = t?.end {
                            Text("\(model.time(s)) to \(model.time(end))").monospacedDigit()
                        }
                    }
                    .font(.callout)
                }
            } header: {
                Text("Plan: \(plan.name)")
            }
        }
    }

    private var darknessSection: some View {
        Section("Darkness") {
            LabeledContent("Sunset", value: model.time(model.night?.sunset))
            LabeledContent("Astronomical dusk", value: model.time(model.night?.astronomicalDusk))
            LabeledContent("Astronomical dawn", value: model.time(model.night?.astronomicalDawn))
            LabeledContent("Sunrise", value: model.time(model.night?.sunrise))
            LabeledContent("Moon", value: model.moonIllumination.map { "\(Int(($0 * 100).rounded()))% lit" } ?? "—")
        }
    }

    private var forecastSection: some View {
        Section("Forecast") {
            LabeledContent("Age", value: model.forecastAge)
            if let run = model.entry?.forecast.modelTime { LabeledContent("Forecast run", value: run) }
            CreditMeter(ledger: model.ledger)
            if !model.hasKey {
                Text("Add your Astrospheric API key in Settings.").foregroundStyle(.orange)
            }
            if let message = model.lastMessage {
                Text(message).font(.footnote).foregroundStyle(.secondary)
            }
        }
    }
}

/// Today's credits against the app's own daily limit, plus Astrospheric's reported balance.
struct CreditMeter: View {
    let ledger: CreditLedger

    var body: some View {
        let limit = RefreshPolicy.dailyCreditCeiling
        VStack(alignment: .leading, spacing: 4) {
            LabeledContent("Credits today (UTC)", value: "\(ledger.creditsUsed) / \(limit.formatted())")
            ProgressView(value: Double(min(ledger.creditsUsed, limit)), total: Double(limit))
                .tint(ledger.creditsUsed + RefreshPolicy.estimatedCreditsPerCall > limit ? .red : .accentColor)
            if let remaining = ledger.creditsRemaining {
                LabeledContent("Astrospheric balance", value: remaining.formatted())
                    .font(.footnote)
            }
        }
    }
}

/// Hourly forecast values in local time, for the night and for the seeing-direction check.
struct HourlyConditionsList: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if let f = model.entry?.forecast {
            List {
                Section {
                    HourColumns()
                    ForEach(0..<min(f.hourCount, 81), id: \.self) { hour in
                        HourRow(forecast: f, hour: hour, time: model.time(f.date(ofHour: hour)))
                    }
                } header: {
                    Text("Cloud in percent, transparency (lower is better), seeing 1 to 5 (higher is better; the dot is Astrospheric's colour), wind in metres per second")
                }
            }
        } else {
            ContentUnavailableView("No forecast yet", systemImage: "cloud.moon",
                                   description: Text("Add your API key in Settings, then pull to refresh on Tonight."))
        }
    }
}

/// Column titles for the hourly rows, in full words.
struct HourColumns: View {
    static let time: CGFloat = 70
    static let cloud: CGFloat = 44
    static let transparency: CGFloat = 80
    static let seeing: CGFloat = 52

    var body: some View {
        HStack {
            Text("Time").frame(width: Self.time, alignment: .leading)
            Text("Cloud").frame(width: Self.cloud, alignment: .trailing)
            Text("Transparency").frame(width: Self.transparency, alignment: .trailing)
            Text("Seeing").frame(width: Self.seeing, alignment: .trailing)
            Text("Wind").frame(maxWidth: .infinity, alignment: .trailing)
        }
        .font(.caption2.bold())
        .foregroundStyle(.secondary)
        .lineLimit(1)
        .minimumScaleFactor(0.8)
    }
}

struct HourRow: View {
    let forecast: Forecast
    let hour: Int
    let time: String

    var body: some View {
        HStack {
            Text(time).monospacedDigit().frame(width: HourColumns.time, alignment: .leading)
            Text(fmt(forecast.value(.cloudCover, hour: hour), "%.0f%%")).frame(width: HourColumns.cloud, alignment: .trailing)
            Text(fmt(forecast.value(.transparency, hour: hour), "%.0f")).frame(width: HourColumns.transparency, alignment: .trailing)
            HStack(spacing: 4) {
                Circle().fill(Color(hex: forecast.color(.seeing, hour: hour)) ?? .clear).frame(width: 8, height: 8)
                Text(fmt(forecast.seeing(hour: hour), "%.0f"))
            }
            .frame(width: HourColumns.seeing, alignment: .trailing)
            Text(fmt(forecast.value(.windSpeed, hour: hour), "%.1f")).frame(maxWidth: .infinity, alignment: .trailing)
        }
        .font(.footnote.monospacedDigit())
    }

    private func fmt(_ v: Double?, _ format: String) -> String { v.map { String(format: format, $0) } ?? "—" }
}

extension Color {
    /// "#rrggbb" → Color.
    init?(hex: String?) {
        guard var s = hex?.trimmingCharacters(in: .whitespaces), !s.isEmpty else { return nil }
        if s.hasPrefix("#") { s.removeFirst() }
        guard s.count == 6, let v = UInt32(s, radix: 16) else { return nil }
        self.init(red: Double((v >> 16) & 0xFF) / 255, green: Double((v >> 8) & 0xFF) / 255, blue: Double(v & 0xFF) / 255)
    }
}
