import PlannerCore
import SwiftUI

/// Tonight: verdict, conditions timeline, warnings, top targets, darkness and forecast status.
/// Regular width (inner display) splits on the hinge: verdict and timeline first, top targets second
/// (build plan, Phase 3). Compact width is one column.
struct TonightView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.horizontalSizeClass) private var horizontal
    /// A top target's row zooms into its page (aesthetics audit D1).
    @Namespace private var zoom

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
                        .appBackground()
                        .refreshable { await model.manualRefresh() }
                        .navigationTitle("Tonight")
                        .rigSubtitle(model, night: false)
                        .toolbar {
                            ToolbarItem(placement: .topBarTrailing) { RigPicker() }
                            SettingsToolbarItem(model: model)
                        }
                    }
                } second: {
                    NavigationStack {
                        List { planSection; ProjectWatchSection(); topSection }.appBackground()
                            .motion(value: model.rowsVersion)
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
                    .appBackground()
                    // Top targets slide into their new order when the ranking changes (aesthetics audit D1).
                    .motion(value: model.rowsVersion)
                    .refreshable { await model.manualRefresh() }
                    .navigationTitle("Tonight")
                    .rigSubtitle(model, night: false)
                    .toolbar {
                        ToolbarItem(placement: .topBarLeading) { RigPicker() }
                        ToolbarItem(placement: .topBarTrailing) {
                            NavigationLink("Hourly") { HourlyConditionsList().navigationTitle("Hourly") }
                        }
                        SettingsToolbarItem(model: model)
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
            let top = model.topTargets(5)
            if top.isEmpty {
                if model.isRanking {
                    // Aesthetics audit D2: the rows' shape while the ranking runs.
                    ForEach(0..<3, id: \.self) { _ in TargetRowPlaceholder() }
                } else if let error = model.catalogError {
                    Text(error).font(.note).foregroundStyle(Theme.warning)
                } else {
                    Text("Nothing clears your horizon long enough on this night.").font(.note).foregroundStyle(.secondary)
                }
            }
            ForEach(top) { row in
                NavigationLink {
                    TargetDetailView(id: row.target.id).navigationTransition(.zoom(sourceID: row.target.id, in: zoom))
                } label: {
                    TargetRow(row: row).matchedTransitionSource(id: row.target.id, in: zoom)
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
                            Text(Self.droppedWords(d)).foregroundStyle(.secondary)
                        } else if let s = t?.start, let end = t?.end {
                            Text("\(model.time(s)) to \(model.time(end))").monospacedDigit()
                        }
                    }
                    .font(.callout)
                }
                // The way from "Too much Moon" to the nights that suit the target.
                if plan.entries.contains(where: { model.tonightPlan?.planID == plan.id && model.tonightPlan?.timing($0.id)?.dropped == .moon }) {
                    LookAheadRow(plan: plan)
                }
            } header: {
                Text("Plan: \(plan.name)")
            }
        }
    }

    private static func droppedWords(_ d: DropReason) -> String {
        switch d {
        case .notUp, .othersFirst, .pickStands: "Not tonight"
        case .goalMet: "Hours reached"
        case .moon: "Too much Moon"
        case .tooShort: "Dropped"
        case .standby: "Standby"
        }
    }

    private var darknessSection: some View {
        Section("Darkness") {
            DarknessStrip()
            // Audit F4: moonrise, moonset and the dark hours without the Moon, in clock times.
            if let moon = model.moonNight {
                LabeledContent("Moon", value: moon.summary(time: model.formatter.time))
                // Audit F16: moonlight is bluer than the sky, so oxygen feels it most through D1 and D2.
                if let lines = model.moonLines {
                    LabeledContent("Through D1 and D2", value: lines.words)
                }
                LabeledContent("Moonless dark", value: moon.moonlessSummary(time: model.formatter.time))
            }
        }
    }

    /// Only what needs action stays on Tonight; the forecast's age is on the verdict card, and its run time and the
    /// credits meter are in Settings, About (aesthetics audit E1).
    @ViewBuilder private var forecastSection: some View {
        if !model.hasKey || model.lastMessage != nil {
            Section("Forecast") {
                if !model.hasKey {
                    // Aesthetics audit D2: the system's empty state, with the one thing to do.
                    ContentUnavailableView {
                        Label("No forecast key", systemImage: "key")
                    } description: {
                        Text("Add your Astrospheric key to get the verdict. Times and targets work without it.")
                    } actions: {
                        Button("Open Settings") { model.requestOpenSettings() }
                    }
                }
                if let message = model.lastMessage {
                    Text(message).font(.footnote).foregroundStyle(.secondary)
                }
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
        // The last download alone: the hours kept from before it are for tonight's verdict and chart.
        if let f = model.forecastEntry?.latest {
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
            .appBackground()
        } else {
            ContentUnavailableView {
                Label("No forecast yet", systemImage: "cloud.moon")
            } description: {
                Text(model.hasKey ? "The forecast has not been fetched for this site." : "Add your Astrospheric key in Settings, Forecast and verdict.")
            } actions: {
                if model.hasKey {
                    Button("Refresh now") { Task { await model.manualRefresh() } }
                } else {
                    Button("Open Settings") { model.requestOpenSettings() }
                }
            }
            .appBackground()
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
