import PlannerCore
import SwiftUI

struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @State private var showKeyEntry = false

    var body: some View {
        NavigationStack {
            List {
                Section {
                    LabeledContent("API key", value: model.hasKey ? "Saved in Keychain" : "Not set")
                    if let fingerprint = model.keyFingerprint {
                        LabeledContent("Saved key", value: fingerprint)
                    }
                    Button(model.hasKey ? "Replace key" : "Enter key") { showKeyEntry = true }
                    CreditMeter(ledger: model.ledger)
                    Button {
                        Task { await model.manualRefresh() }
                    } label: {
                        HStack {
                            Text("Refresh forecast now")
                            if model.isRefreshing { Spacer(); ProgressView() }
                        }
                    }
                    .disabled(model.isRefreshing || !model.hasKey)
                    if let message = model.lastMessage {
                        Text(message).font(.footnote).foregroundStyle(.secondary)
                    }
                } header: {
                    Text("Astrospheric")
                } footer: {
                    Text("A fresh forecast costs about 130 credits; a repeat within the same model run costs 15. Manual refresh needs the forecast to be over 1 hour old, and the app stops at \(RefreshPolicy.dailyCreditCeiling.formatted()) credits a day (your allowance is 100,000 a month).")
                }

                Section {
                    LabeledContent("Site", value: "East Providence, RI")
                    LabeledContent("Position", value: "41.81° N, 71.37° W")
                } header: {
                    Text("Site")
                } footer: {
                    Text("Site, horizon and rig settings arrive in Phase 2.")
                }

                Section("Debug") {
                    NavigationLink("Last raw forecast") { RawForecastView() }
                }
            }
            .navigationTitle("Settings")
            .sheet(isPresented: $showKeyEntry) { KeyEntrySheet() }
        }
    }
}

/// Key entry: masked, replace-only. The key is never shown again after saving.
struct KeyEntrySheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var key = ""
    @State private var error: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    SecureField("Astrospheric API key", text: $key)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                } footer: {
                    Text("Stored only in this phone's Keychain. It's sent only to Astrospheric and never shown again.")
                }
                if let error { Text(error).foregroundStyle(.red) }
            }
            .navigationTitle("API key")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        do {
                            try model.saveKey(key)
                            dismiss()
                        } catch {
                            self.error = "Couldn't save the key."
                        }
                    }
                    .disabled(key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
    }
}

/// The last raw response, its metadata, an hourly table, and a share button for the test fixture.
struct RawForecastView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if let entry = model.entry {
            List {
                Section("Response") {
                    LabeledContent("Fetched", value: entry.fetchedAt.formatted(date: .abbreviated, time: .shortened))
                    LabeledContent("First hour (UTC)", value: entry.forecast.utcStart.formatted(.iso8601))
                    LabeledContent("ModelTime", value: entry.forecast.modelTime ?? "—")
                    LabeledContent("Call cost", value: entry.forecast.creditCost.map(String.init) ?? "—")
                    LabeledContent("Credits remaining", value: entry.forecast.creditsRemaining.map(String.init) ?? "—")
                    LabeledContent("Hours", value: "\(entry.forecast.hourCount)")
                    ForEach(ForecastField.allCases, id: \.self) { field in
                        LabeledContent(field.rawValue,
                                       value: "\(entry.forecast.series[field.rawValue]?.compactMap { $0 }.count ?? 0) values")
                            .font(.footnote)
                    }
                    if let url = shareFile(entry) {
                        ShareLink(item: url) { Label("Share raw JSON", systemImage: "square.and.arrow.up") }
                    }
                }
                Section("First 12 hours") {
                    ForEach(0..<min(entry.forecast.hourCount, 12), id: \.self) { hour in
                        HourRow(forecast: entry.forecast, hour: hour, time: model.time(entry.forecast.date(ofHour: hour)))
                    }
                }
                Section("Raw (first 6,000 characters)") {
                    Text(String(String(decoding: entry.raw, as: UTF8.self).prefix(6000)))
                        .font(.caption2.monospaced())
                        .textSelection(.enabled)
                }
            }
            .navigationTitle("Raw forecast")
        } else {
            ContentUnavailableView("No forecast yet", systemImage: "doc.text")
        }
    }

    /// The response body only; the request (and the key) is never stored.
    private func shareFile(_ entry: ForecastCache.Entry) -> URL? {
        let stamp = entry.fetchedAt.formatted(.iso8601.year().month().day().time(includingFractionalSeconds: false))
            .replacingOccurrences(of: ":", with: "")
        let url = URL.temporaryDirectory.appending(path: "astrospheric-raw-\(stamp).json")
        do {
            try entry.raw.write(to: url, options: .atomic)
            return url
        } catch {
            return nil
        }
    }
}
