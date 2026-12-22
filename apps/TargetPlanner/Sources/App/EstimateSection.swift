import PlannerCore
import SwiftUI

/// Planning settings: setup and meridian flip time, and the least a mosaic panel gets in a night. Moonlight through
/// D1 and D2 is on the Ranking page.
struct EstimateSection: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        Section {
            // Audit F13 (package 7): setup and flip minutes, and the least time a mosaic panel gets in a night.
            ValueStepper(title: "Setup at each target", text: "\(Int(model.settings.setupMinutes)) minutes",
                         value: $model.settings.setupMinutes, range: 0...30, step: 5)
            Toggle("Meridian flip costs time", isOn: $model.settings.meridianFlipLoss)
            if model.settings.meridianFlipLoss {
                ValueStepper(title: "Meridian flip", text: "\(Int(model.settings.flipMinutes)) minutes",
                             value: $model.settings.flipMinutes, range: 5...30, step: 5)
            }
            ValueStepper(title: "Mosaic panel, at least", text: String(format: "%.1f hours a night", model.settings.minimumPanelHours),
                         value: $model.settings.minimumPanelHours, range: 0.5...6, step: 0.5)
            InfoRow(text: "Setup covers slew, plate solve, focus and guiding settle; times are in 5-minute steps. A mosaic shoots the one or two panels with the fewest hours each night, as many as its block holds at the panel minimum. Built plans favour higher-ranked targets and those with more hours still to go.")
        } header: {
            Text("Planning")
        }
        Section {
            Picker("Clear nights you shoot", selection: $model.settings.clearNightsShot) {
                Text("A quarter").tag(0.25)
                Text("Half").tag(0.5)
                Text("Three quarters").tag(0.75)
                Text("All").tag(1.0)
            }
        } header: {
            Text("Likely finish")
        } footer: {
            Text("How many clear nights a run's finish range counts on.")
        }
    }
}
