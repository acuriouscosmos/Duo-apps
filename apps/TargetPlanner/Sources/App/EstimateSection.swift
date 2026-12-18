import PlannerCore
import SwiftUI

/// Planning settings: meridian flip and moonlight through D1 and D2.
struct EstimateSection: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        Section {
            Toggle("Meridian flip costs 10 minutes", isOn: $model.settings.meridianFlipLoss)
            Stepper("Moonlight through D1 and D2: \(Int((model.settings.narrowbandMoonlight * 100).rounded()))%",
                    value: $model.settings.narrowbandMoonlight, in: 0...1, step: 0.05)
            NavigationLink("Integration results") { AllResultsView() }
        } header: {
            Text("Planning")
        } footer: {
            Text("Moonlight through D1 and D2 is how much of the Moon's sky brightening counts against D1 and D2, in plans and in the ranked Targets list (100% treats them like broadband).")
        }
    }
}
