import PlannerCore
import SwiftUI

/// Target page, under Season (run planner, Phase A): the most the sky allows this target with each filter over the
/// next 30 nights, and a calendar of when. Time the sky makes available, never hours the target needs.
struct SkyHoursSection: View {
    @Environment(AppModel.self) private var model
    let target: Target
    /// The filter the ranking would shoot it with: picked first when it is in the wheel.
    let preferred: ImagingFilter?
    @State private var track: SkyTrack?
    @State private var picked: ImagingFilter?
    @State private var night = 0

    static let span = 30

    private var filters: [ImagingFilter] { SNRModel.displayOrder.filter { model.settings.filtersInWheel.contains($0) } }

    var body: some View {
        let filter = picked ?? preferred.flatMap { filters.contains($0) ? $0 : nil } ?? filters.first
        Section {
            if filters.isEmpty {
                Text("No filters in the wheel. Turn them on in Settings, Rigs and filters.").labelText()
            } else if let track, let filter {
                let all = filters.map { ($0, SkyHours(track: track, rule: model.settings.moonRules[$0])) }
                ForEach(all, id: \.0) { f, hours in row(f, hours, isPicked: f == filter) }
                if let shown = all.first(where: { $0.0 == filter })?.1 { calendar(track, shown) }
                InfoRow(text: Self.note)
            } else {
                ProgressView("Working out the next \(Self.span) nights…")
            }
        } header: {
            Text("Next \(Self.span) nights")
        } footer: {
            Text("The most a clear sky allows with this target alone, not what it needs.")
        }
        .task(id: target.id + " " + model.seasonKey) {
            track = nil
            night = 0
            track = await model.skyTrack(for: target, nights: Self.span)
        }
    }

    private func row(_ f: ImagingFilter, _ hours: SkyHours, isPicked: Bool) -> some View {
        Button { picked = f } label: {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(f.rawValue)
                    Text(hours.rule.words).font(.note).foregroundStyle(.secondary)
                }
                Spacer(minLength: Theme.Space.small)
                Text(hours.total > 0 ? String(format: "At most %.0f hours", hours.total) : "None allowed").font(.value)
                    .foregroundStyle(hours.total > 0 ? .primary : .secondary)
                Image(systemName: "checkmark").foregroundStyle(Theme.accent).opacity(isPicked ? 1 : 0)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isPicked ? [.isButton, .isSelected] : .isButton)
    }

    @ViewBuilder
    private func calendar(_ track: SkyTrack, _ hours: SkyHours) -> some View {
        let nights = hours.nights.enumerated().map { k, n in
            let sky = track.sky.nights[k]
            let forbidden = zip(n.up, n.allowed).map { $0 && !$1 }
            return CalendarNight(id: k, night: sky,
                                 blocks: CalendarNight.blocks(forbidden, night: sky, color: Theme.Series.night.opacity(0.4))
                                     + CalendarNight.blocks(n.allowed, night: sky, color: Theme.Series.night))
        }
        VStack(alignment: .leading, spacing: Theme.Space.small) {
            NightCalendar(nights: nights, selected: $night)
            ChartKey(items: [ChartKeyItem(.bar(Theme.Series.night), "Allowed"),
                             ChartKeyItem(.bar(Theme.Series.night.opacity(0.4)), "Up, too much Moon"),
                             ChartKeyItem(.bar(Theme.Series.moonUp), "Moon up"),
                             ChartKeyItem(.bar(Theme.Series.cloud.opacity(0.3)), "Dark")])
            if hours.nights.indices.contains(night) {
                CalendarNightPicker(nights: nights,
                                    detail: String(format: "Moon %.0f%% lit", track.sky.nights[night].moonIllumination * 100),
                                    selected: $night)
                Text(nightText(track, hours, night)).font(.label).frame(maxWidth: .infinity)
                    .multilineTextAlignment(.center)
            }
        }
        .padding(.vertical, Theme.Space.tight)
    }

    /// "4.3 hours, 6:10 PM to 10:30 PM" or why there are none.
    private func nightText(_ track: SkyTrack, _ hours: SkyHours, _ k: Int) -> String {
        if let limit = track.limit(hours.rule, night: k) { return limit.words }
        let n = hours.nights[k], sky = track.sky.nights[k]
        let times = n.runs.map { "\(model.time(sky.time(step: $0.lowerBound))) to \(model.time(sky.time(step: $0.upperBound)))" }
        return String(format: "%.1f hours, ", n.hours) + times.joined(separator: " and ")
    }

    private static let note = """
    Each filter's hours are dark time with the target above your horizon profile and the filter's Moon rule met, added \
    up over the next \(span) nights. They assume every night is clear and the mount shoots nothing else, so they are a ceiling.

    The rules are your limits, set in Settings, Rigs and filters, Moon rules: how lit the Moon may be while it is up, \
    and how far from it the target must be. With the Moon below the horizon every filter may shoot.

    Nothing here says how many hours a target needs.
    """
}

/// Settings, Rigs and filters: when each filter in the wheel may shoot while the Moon is up.
struct MoonRulesPage: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        List {
            ForEach(SNRModel.displayOrder.filter { model.settings.filtersInWheel.contains($0) }) { f in
                let rule = model.settings.moonRules[f]
                Section {
                    ValueStepper(title: "Moon up", text: Self.phaseText(rule), value: $model.settings.moonRules[f].maxLitPercent,
                                 range: 0...100, step: 5)
                    if !rule.moonDownOnly {
                        ValueStepper(title: "Distance", text: String(format: "%.0f degrees or more", rule.minSeparation),
                                     value: $model.settings.moonRules[f].minSeparation, range: 0...120, step: 5)
                    }
                } header: {
                    Text(f.rawValue)
                } footer: {
                    Text(rule.words + ".")
                }
            }
            Section {
                Button("Back to the starting rules") { model.settings.moonRules = MoonRules() }
                    .disabled(model.settings.moonRules.isStandard)
                InfoRow(text: "A filter may shoot whenever the Moon is below your horizon. With the Moon up, it may shoot only while the Moon is less lit than the first number and the target is at least the second number of degrees from it. At 0% the Moon must be down; at 100% any phase will do.\n\nThe numbers are your limits, not a sky brightness model. Every plan keeps each filter inside its rule, and so do the target page's next 30 nights. The list of targets is ranked without them.")
            }
        }
        .appBackground()
        .navigationTitle("Moon rules")
        .navigationBarTitleDisplayMode(.inline)
    }

    private static func phaseText(_ rule: MoonRule) -> String {
        if rule.moonDownOnly { return "Never" }
        return rule.anyPhase ? "Any phase" : String(format: "Under %.0f%% lit", rule.maxLit * 100)
    }
}
