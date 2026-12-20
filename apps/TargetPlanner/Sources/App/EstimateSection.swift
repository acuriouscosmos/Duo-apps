import PlannerCore
import SwiftUI

/// Planning settings: meridian flip, moonlight through D1 and D2, and the integration goal.
struct EstimateSection: View {
    @Environment(AppModel.self) private var model

    private func fmt(_ g: IntegrationGoal) -> String { String(format: "%.1f", g.signalToNoise) }

    var body: some View {
        @Bindable var model = model
        Section {
            // Audit F13 (package 7): setup and flip minutes, and the least time a mosaic panel gets in a night.
            Stepper("Setup at each target: \(Int(model.settings.setupMinutes)) minutes", value: $model.settings.setupMinutes,
                    in: 0...30, step: 5)
            Toggle("Meridian flip costs time", isOn: $model.settings.meridianFlipLoss)
            if model.settings.meridianFlipLoss {
                Stepper("Meridian flip: \(Int(model.settings.flipMinutes)) minutes", value: $model.settings.flipMinutes,
                        in: 5...30, step: 5)
            }
            Stepper(String(format: "Mosaic panel: at least %.1f hours a night", model.settings.minimumPanelHours),
                    value: $model.settings.minimumPanelHours, in: 0.5...6, step: 0.5)
            Stepper("Moonlight through D1 and D2: \(Int((model.settings.narrowbandMoonlight * 100).rounded()))%",
                    value: $model.settings.narrowbandMoonlight, in: 0...1, step: 0.05)
            Picker("Integration goal", selection: $model.settings.integrationGoal) {
                ForEach(IntegrationGoal.allCases) { g in
                    Text("As deep as \(g.name) (\(g.strength))").tag(g)
                }
            }
            NavigationLink("Integration results") { AllResultsView() }
        } header: {
            Text("Planning")
        } footer: {
            Text("Setup covers slew, plate solve, focus and guiding settle; times are in 5-minute steps. A mosaic shoots the one or two panels with the fewest hours each night, as many as its block holds at the panel minimum. Built plans favour higher-ranked targets and those with more hours still to go. Moonlight through D1 and D2 scales how much of the Moon's sky brightening counts against D1 and D2, in plans and in the ranked Targets list. Each line then gets its own share: moonlight is bluer than the sky, so oxygen sees about 1.4 times the visual-band moonlight, hydrogen-alpha about half and sulfur a little less. The integration goal sets the hours on target pages: the depth of one of your finished images, as signal-to-noise at each line's typical brightness. NGC 7822 \(fmt(.ngc7822)), V433 Aurigae \(fmt(.v433Aurigae)), 10 Lacertae \(fmt(.lacertae10)).")
        }
    }
}
