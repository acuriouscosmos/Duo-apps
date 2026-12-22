import AppIntents

/// "Refresh tonight's forecast" for a Shortcuts automation (weather-aware runs, Phase C). A trial: iOS decides when the
/// app's own background refresh runs, and an automation at a set time may be more regular. Nothing in the app mentions it
/// until it has proved itself on the phone, so there is no App Shortcut for it either. It stays inside `RefreshPolicy`.
nonisolated struct RefreshForecastIntent: AppIntent {
    static let title: LocalizedStringResource = "Refresh tonight's forecast"
    static let description = IntentDescription("Downloads the newest forecast and lays tonight out again, within the app's daily limits.")

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        .result(value: await AppModel.shared.shortcutRefresh())
    }
}
