import PlannerCore
import SwiftUI

/// Integration-estimate settings: share of frames kept, meridian flip, moonlight through D1 and D2.
struct EstimateSection: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        Section {
            Stepper("Frames kept: \(Int((model.settings.framesKept * 100).rounded()))%",
                    value: $model.settings.framesKept, in: 0.5...1, step: 0.01)
            Button("Back to the spec's 77%") { model.settings.framesKept = SNRModel.defaultFramesKept }
                .disabled(abs(model.settings.framesKept - SNRModel.defaultFramesKept) < 0.001)
            Toggle("Meridian flip costs 10 minutes", isOn: $model.settings.meridianFlipLoss)
            Stepper("Moonlight through D1 and D2: \(Int((model.settings.narrowbandMoonlight * 100).rounded()))%",
                    value: $model.settings.narrowbandMoonlight, in: 0...1, step: 0.05)
        } header: {
            Text("Integration estimates")
        } footer: {
            Text("Frames kept is the share of time on target that ends up in the stack after dithering, downloads and rejected subs. The spec assumes 85% × 90% = 77%; raise it if you rarely lose frames. Moonlight through D1 and D2 is how much of the Moon's sky brightening counts against a narrowband block when planning (100% treats them like broadband).")
        }
    }
}
