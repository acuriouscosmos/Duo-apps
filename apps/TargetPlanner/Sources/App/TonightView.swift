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
                            outlookSection
                            darknessSection
                            forecastSection
                        }
                        .refreshable { await model.manualRefresh() }
                        .navigationTitle("Tonight")
                        .toolbar { ToolbarItem(placement: .topBarTrailing) { RigPicker() } }
                    }
                } second: {
                    NavigationStack {
                        List { planSection; ProjectWatchSection(); topSection }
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
                        outlookSection
                        planSection
                        ProjectWatchSection()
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

    /// Tonight and the next two nights the forecast reaches, for the active rig (audit F3).
    @ViewBuilder private var outlookSection: some View {
        let nights = model.feed?.outlook(rigID: model.settings.activeRigID, time: model.formatter.time) ?? []
        if nights.count > 1 {
            Section("Next nights on \(model.rig.id)") {
                ForEach(Array(nights.enumerated()), id: \.element.id) { i, n in
                    OutlookRow(title: i == 0 ? "Tonight" : dayName(n.night), night: n)
                }
            }
        }
    }

    private func dayName(_ date: Date) -> String {
        DateLabels.string(date, format: "EEEE", timeZone: model.timeZone)
    }

    private var topSection: some View {
        Section {
            if model.nightOffset == 0 {
                FromNowToggle()
                FromNowNote()
            }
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
                        if t?.past == true, let s = t?.start, let end = t?.end {
                            Text("Done \(model.time(s)) to \(model.time(end))").monospacedDigit().foregroundStyle(.secondary)
                        } else if let d = t?.dropped {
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
            // The darkness limit in use (audit B19: always listed astronomical times, also when the limit was nautical).
            if model.settings.darknessLimit == .nautical {
                LabeledContent("Nautical dusk", value: model.time(model.night?.nauticalDusk))
                LabeledContent("Nautical dawn", value: model.time(model.night?.nauticalDawn))
            } else {
                LabeledContent("Astronomical dusk", value: model.time(model.night?.astronomicalDusk))
                LabeledContent("Astronomical dawn", value: model.time(model.night?.astronomicalDawn))
            }
            LabeledContent("Sunrise", value: model.time(model.night?.sunrise))
            LabeledContent("Moon", value: model.moonIllumination.map { "\(Int(($0 * 100).rounded()))% lit" } ?? "—")
            // Audit F4: moonrise, moonset and the dark hours without the Moon, in clock times.
            if let moon = model.moonNight {
                LabeledContent("Moon tonight", value: moon.summary(time: model.formatter.time))
                // Audit F16: moonlight is bluer than the sky, so oxygen feels it most through D1 and D2.
                if let lines = model.moonLines {
                    LabeledContent("Through D1 and D2", value: lines.words)
                }
                LabeledContent("Moonless dark", value: moon.moonlessSummary(time: model.formatter.time))
            }
        }
    }

    private var forecastSection: some View {
        Section("Forecast") {
            LabeledContent("Age", value: model.forecastAge)
            // The model run as a time at the site, not the raw "2026121312" (aesthetics audit F1).
            if let run = model.forecastEntry?.forecast.modelRunDate {
                LabeledContent("Forecast from", value: model.day(run, format: "EEE h a"))
            }
            CreditMeter(ledger: model.ledger)
            if !model.hasKey {
                Text("Add your Astrospheric API key in Settings.").foregroundStyle(Theme.warning)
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
                .tint(ledger.creditsUsed + RefreshPolicy.estimatedCreditsPerCall > limit ? Theme.warning : Theme.accent)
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
        if let f = model.forecastEntry?.forecast {
            List {
                Section {
                    Text("Cloud in percent, transparency (lower is better), seeing 1 to 5 (higher is better; the dot is Astrospheric's colour), wind in miles per hour")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                // One section per local day (audit B19: 81 hours with no day breaks).
                ForEach(f.hoursByDay(timeZone: model.timeZone, limit: 81)) { group in
                    Section(dayTitle(group.day)) {
                        HourColumns()
                        ForEach(group.hours, id: \.self) { hour in
                            HourRow(forecast: f, hour: hour, time: model.time(f.date(ofHour: hour)))
                        }
                    }
                }
            }
        } else {
            ContentUnavailableView("No forecast yet", systemImage: "cloud.moon",
                                   description: Text("Add your API key in Settings, then pull to refresh on Tonight."))
        }
    }
}

extension HourlyConditionsList {
    /// "Thursday 18 December".
    func dayTitle(_ day: Date) -> String {
        DateLabels.string(day, format: "EEEE d MMMM", timeZone: model.timeZone)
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
            // Miles per hour, like the wind alerts and Settings (audit B19; the forecast is in metres per second).
            Text(forecast.value(.windSpeed, hour: hour).map { "\(VerdictText.mph($0))" } ?? "—")
                .frame(maxWidth: .infinity, alignment: .trailing)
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

/// One night of the outlook: level, clear spell, good hours, rain and the Moon (audit F3).
struct OutlookRow: View {
    let title: String
    let night: OutlookNight

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline) {
                Text(title).font(.headline)
                Spacer()
                Text(night.level?.rawValue ?? "No forecast")
                    .font(.headline)
                    .foregroundStyle(night.level?.color ?? .secondary)
            }
            if let clear = night.clear {
                Text(clear + (night.level != nil ? " · " + Scorer.formatHours(night.goodHours) + " good" : ""))
                    .font(.callout)
            }
            if let rain = night.rain {
                Label(rain, systemImage: "cloud.rain").font(.caption).foregroundStyle(Theme.warning)
            }
            Text("Moon \(Int((night.moonIllumination * 100).rounded()))% lit").font(.caption).foregroundStyle(.secondary)
        }
        .padding(.vertical, 2)
    }
}
