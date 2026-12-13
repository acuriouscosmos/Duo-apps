import PlannerCore
import SwiftUI

struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @State private var showKeyEntry = false
    @State private var showClearFlags = false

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

                SiteSection()
                RigSection()

                Section {
                    LabeledContent("Flagged targets", value: "\(model.settings.flags.count)")
                    Button("Clear all flags", role: .destructive) { showClearFlags = true }
                        .disabled(model.settings.flags.isEmpty)
                } header: {
                    Text("History")
                } footer: {
                    Text("Mark a target in progress, done or skip on its page. Done and skip hide it from the list.")
                }

                Section("Debug") {
                    NavigationLink("Last raw forecast") { RawForecastView() }
                    RankTimeReadout()
                }
            }
            .navigationTitle("Settings")
            .sheet(isPresented: $showKeyEntry) { KeyEntrySheet() }
            .confirmationDialog("Clear every in-progress, done and skip flag?", isPresented: $showClearFlags,
                                titleVisibility: .visible) {
                Button("Clear flags", role: .destructive) { model.settings.flags = [:] }
            }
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

/// Site: position, sky brightness, horizon, darkness limit, minimum window (spec, Settings model).
struct SiteSection: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        Section {
            TextField("Name", text: $model.settings.site.name)
            LabeledContent("Latitude") {
                TextField("Latitude", value: $model.settings.site.observer.latitude, format: .number.precision(.fractionLength(0...4)))
                    .keyboardType(.numbersAndPunctuation)
                    .multilineTextAlignment(.trailing)
            }
            LabeledContent("Longitude (east +)") {
                TextField("Longitude", value: $model.settings.site.observer.longitude, format: .number.precision(.fractionLength(0...4)))
                    .keyboardType(.numbersAndPunctuation)
                    .multilineTextAlignment(.trailing)
            }
            Stepper("Bortle \(model.settings.site.bortle)", value: $model.settings.site.bortle, in: 1...9)
            Toggle("Measured sky brightness", isOn: Binding(
                get: { model.settings.site.sqm != nil },
                set: { model.settings.site.sqm = $0 ? (model.settings.site.sqm ?? SkyBrightness.zenith(bortle: model.settings.site.bortle)) : nil }))
            if model.settings.site.sqm != nil {
                LabeledContent("Sky meter reading (mag/arcsec²)") {
                    TextField("Reading", value: Binding(get: { model.settings.site.sqm ?? 18.7 },
                                                    set: { model.settings.site.sqm = $0 }),
                              format: .number.precision(.fractionLength(0...2)))
                        .keyboardType(.decimalPad)
                        .multilineTextAlignment(.trailing)
                }
            }
            LabeledContent("Zenith sky", value: String(format: "%.2f mag/arcsec²", model.settings.site.zenithSky))
            NavigationLink {
                HorizonEditorView()
            } label: {
                LabeledContent("Horizon", value: String(format: "lowest %.0f°", model.settings.site.horizon.minimum))
            }
            Picker("Darkness", selection: $model.settings.darknessLimit) {
                Text("Astronomical").tag(DarknessLimit.astronomical)
                Text("Nautical").tag(DarknessLimit.nautical)
            }
            Stepper("Minimum window \(Int(model.settings.minimumWindowMinutes)) min",
                    value: $model.settings.minimumWindowMinutes, in: 15...240, step: 15)
            Toggle("Rank guessed brightness lower", isOn: $model.settings.rankGuessesLower)
        } header: {
            Text("Site and ranking")
        } footer: {
            Text("Nautical darkness suits narrowband. Targets above your horizon for less than the minimum window are hidden from the list. Guessed brightness: most dark nebulae, faint LBN and Abell PNe have only a type default; when this is on their brightness factor is halved, so measured targets lead.")
        }
    }
}

/// Rigs with their derived values; the active one ranks the list.
struct RigSection: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        Section("Rigs") {
            Picker("Active rig", selection: $model.settings.activeRigID) {
                ForEach(model.settings.rigs) { Text($0.name).tag($0.id) }
            }
            ForEach(model.settings.rigs) { rig in
                VStack(alignment: .leading, spacing: 2) {
                    Text(rig.name).font(.headline)
                    Text(String(format: "%.0f mm, f/%.1f · %.2f″/px · %.2f° × %.2f°", rig.focalLengthMM,
                                rig.focalLengthMM / rig.apertureMM, rig.pixelScale, rig.fovLongDeg, rig.fovShortDeg))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
        }
    }
}
