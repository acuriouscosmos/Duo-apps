import PlannerCore
import SwiftUI

struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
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
                FilterWheelSection()
                NotificationSection()
                ThresholdsSection()
                EstimateSection()
                BackupSection()

                Section {
                    NavigationLink {
                        MyTargetsView()
                    } label: {
                        LabeledContent("My targets", value: "\(model.settings.flags.count)")
                    }
                    Button("Clear every status", role: .destructive) { showClearFlags = true }
                        .disabled(model.settings.flags.isEmpty)
                } header: {
                    Text("History")
                } footer: {
                    Text("Mark a target shortlist, in progress, done or skip on its page. Done and skip hide it from the list; My targets brings one back.")
                }

                Section("About") {
                    // Moved from Tonight (aesthetics audit E1): the forecast's bookkeeping.
                    LabeledContent("Forecast age", value: model.forecastAge)
                    if let run = model.forecastEntry?.forecast.modelRunDate {
                        LabeledContent("Forecast from", value: model.day(run, format: "EEE h a"))
                    }
                    CreditMeter(ledger: model.ledger)
                    NavigationLink("Sky map storage") { SkyStorageView(map: model.skyMap) }
                    NavigationLink("Sky map credits") { SkyCreditsView() }
                    // The Debug readout has its own page (aesthetics audit F1).
                    NavigationLink("Debug") {
                        List {
                            NavigationLink("Last raw forecast") { RawForecastView() }
                            RankTimeReadout()
                            Toggle("Map alignment diagnostic", isOn: Binding(
                                get: { model.skyMap.settings.alignmentDiagnostics },
                                set: { model.skyMap.settings.alignmentDiagnostics = $0 }))
                        }
                        .navigationTitle("Debug")
                    }
                }
            }
            .navigationTitle("Settings")
            // Settings is a sheet opened by the gear button on each tab.
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .sheet(isPresented: $showKeyEntry) { KeyEntrySheet() }
            .confirmationDialog("Clear every shortlist, in-progress, done and skip status?", isPresented: $showClearFlags,
                                titleVisibility: .visible) {
                Button("Clear \(model.settings.flags.count) of them", role: .destructive) { model.settings.flags = [:] }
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
                if let error { Text(error).foregroundStyle(Theme.warning) }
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
            Text("Nautical darkness suits narrowband. Targets above your horizon for less than the minimum window are hidden from the list. Guessed brightness: most dark nebulae, faint LBN and Abell PNe have only a type default, and some nebulae the survey didn't detect have only an upper limit; when this is on their brightness factor is halved, so measured targets lead.")
        }
    }
}

/// Rigs with their derived values; the active one ranks the list. Each rig opens an editor (audit F14).
struct RigSection: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        Section {
            Picker("Active rig", selection: $model.settings.activeRigID) {
                ForEach(model.settings.rigs) { Text($0.name).tag($0.id) }
            }
            ForEach(model.settings.rigs) { rig in
                NavigationLink {
                    RigEditor(rigID: rig.id)
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(rig.name).font(.headline)
                        Text(String(format: "%.0f mm, f/%.1f · %.2f″/px · %.2f° × %.2f°", rig.focalLengthMM,
                                    rig.focalLengthMM / rig.apertureMM, rig.pixelScale, rig.fovLongDeg, rig.fovShortDeg))
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                        Text(String(format: "Rotation %.0f°%@ · %.0f second subs%@", rig.rotationDeg,
                                    rig.canRotate ? ", can rotate" : ", fixed",
                                    rig.subSeconds, model.settings.mosaicRigIDs.contains(rig.id) ? " · mosaics on" : ""))
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }
            }
        } header: {
            Text("Rigs")
        } footer: {
            Text("Tap a rig to change its camera rotation, sub length, read noise or optics, or to add a second configuration of it (for example the FRA400 at 400 mm without the reducer).")
        }
    }
}

/// One rig's settings (audit F14, package 7). Changes save as you make them; the ranking follows.
struct RigEditor: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let rigID: String
    @State private var copyName = ""
    @State private var naming = false
    @State private var confirmingDelete = false

    private var index: Int? { model.settings.rigs.firstIndex { $0.id == rigID } }

    var body: some View {
        @Bindable var model = model
        if let i = index {
            let rig = $model.settings.rigs[i]
            let r = rig.wrappedValue
            List {
                Section {
                    TextField("Name", text: rig.name)
                    LabeledContent("Field", value: String(format: "%.2f° × %.2f° at %.2f″/px", r.fovLongDeg, r.fovShortDeg, r.pixelScale))
                        .font(.callout.monospacedDigit())
                } header: {
                    Text(r.id)
                }
                Section {
                    Stepper(String(format: "Camera rotation %.0f°", r.rotationDeg), value: rig.rotationDeg, in: 0...359, step: 1)
                    Toggle("Camera can rotate", isOn: rig.canRotate)
                } header: {
                    Text("Camera")
                } footer: {
                    Text("Rotation as the ASIAIR shows it after a plate solve: 90° puts the frame's long side north to south, 0° east to west. Framing and mosaics use it. Turn on Camera can rotate when a rotator can turn the camera between targets; mosaic suggestions may then turn the grid to the target.")
                }
                Section {
                    Stepper("Sub length \(Int(r.subSeconds)) seconds", value: rig.subSeconds, in: 30...1800, step: 30)
                    Stepper(String(format: "Read noise %.1f electrons", r.readNoise), value: rig.readNoise, in: 0.5...5, step: 0.1)
                } header: {
                    Text("Exposure")
                } footer: {
                    Text("Sub length sets the read noise share in the ranking and the default in the hours log.")
                }
                Section {
                    Stepper("Focal length \(Int(r.focalLengthMM)) mm", value: rig.focalLengthMM, in: 100...3000, step: 1)
                    Stepper("Aperture \(Int(r.apertureMM)) mm", value: rig.apertureMM, in: 30...400, step: 1)
                    Stepper("Central obstruction \(Int((r.obstruction * 100).rounded()))%", value: rig.obstruction, in: 0...0.7, step: 0.01)
                } header: {
                    Text("Optics")
                } footer: {
                    Text("The camera is the ASI2600MC Duo (3.76 micron pixels, 6248 × 4176).")
                }
                Section {
                    Toggle("Plan mosaics on this rig", isOn: Binding(
                        get: { model.settings.mosaicRigIDs.contains(rigID) },
                        set: { on in
                            if on { model.settings.mosaicRigIDs.insert(rigID) } else { model.settings.mosaicRigIDs.remove(rigID) }
                        }))
                    Button("Add a copy of this rig", systemImage: "plus.square.on.square") {
                        copyName = r.name + " copy"
                        naming = true
                    }
                    if !r.isBuiltIn {
                        Button("Delete this rig", role: .destructive) { confirmingDelete = true }
                            .disabled(model.settings.rigs.count <= 1)
                    }
                }
            }
            .navigationTitle(r.name)
            .navigationBarTitleDisplayMode(.inline)
            .alert("Name of the copy", isPresented: $naming) {
                TextField("Name", text: $copyName)
                Button("Add") { model.settings.rigs.append(r.copy(named: copyName, existing: model.settings.rigs)) }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("The copy starts with this rig's settings; change its focal length and aperture after.")
            }
            .confirmationDialog("Delete \(r.name)?", isPresented: $confirmingDelete, titleVisibility: .visible) {
                Button("Delete", role: .destructive) {
                    if model.settings.activeRigID == rigID {
                        model.settings.activeRigID = model.settings.rigs.first { $0.id != rigID }?.id ?? Rig.fra400.id
                    }
                    model.settings.mosaicRigIDs.remove(rigID)
                    model.settings.rigs.removeAll { $0.id == rigID }
                    dismiss()
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Plans made on this rig use the active rig instead. Logged hours stay.")
            }
        } else {
            Text("This rig was deleted.").foregroundStyle(.secondary)
        }
    }
}

/// Filters in the wheel: the ranking and estimates use only these (Jake, 2026-12-16).
struct FilterWheelSection: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        Section {
            ForEach(SNRModel.displayOrder) { f in
                Toggle(f.rawValue, isOn: Binding(
                    get: { model.settings.filtersInWheel.contains(f) },
                    set: { on in
                        if on { model.settings.filtersInWheel.insert(f) } else { model.settings.filtersInWheel.remove(f) }
                    }))
            }
        } header: {
            Text("Filters in the wheel")
        } footer: {
            Text("Rankings and filter suggestions use only these filters. The IR pass is for plans and logging only.")
        }
    }
}

/// The daily verdict notification and the change alert.
struct NotificationSection: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        Section {
            Toggle("Verdict notifications", isOn: $model.settings.notificationsOn)
            if model.settings.notificationsOn {
                DatePicker("Daily at", selection: Binding(
                    get: {
                        var cal = Calendar(identifier: .gregorian)
                        cal.timeZone = model.timeZone
                        return cal.date(bySettingHour: model.settings.notifyHour, minute: model.settings.notifyMinute,
                                        second: 0, of: .now) ?? .now
                    },
                    set: { date in
                        var cal = Calendar(identifier: .gregorian)
                        cal.timeZone = model.timeZone
                        model.settings.notifyHour = cal.component(.hour, from: date)
                        model.settings.notifyMinute = cal.component(.minute, from: date)
                    }), displayedComponents: .hourAndMinute)
                    .environment(\.timeZone, model.timeZone)
            }
            Toggle("Morning reminder to log hours", isOn: $model.settings.logReminderOn)
            Toggle("Season ending alert", isOn: $model.settings.seasonAlertOn)
        } header: {
            Text("Notifications")
        } footer: {
            Text("One notification a day with the verdict, best window, clear and rain times, and your plan. If a forecast update before dusk moves tonight's verdict a whole level (for example MARGINAL to GO), moves the best window by two hours or more, or makes rain likely, you get an alert straight away. The morning reminder comes at 9 AM after a GO or MARGINAL night when your plan had targets scheduled and nothing is logged; the Plan tab shows it too. The season ending alert comes once per target and season, when a target in progress has under three weeks of season left and hours still to go.")
        }
    }
}

/// Go or no-go thresholds (spec, Verdict). Defaults are the spec's values.
struct ThresholdsSection: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        let t = $model.settings.thresholds
        Section {
            Stepper("Good: cloud up to \(Int(t.wrappedValue.goodCloud))%", value: t.goodCloud, in: 0...t.wrappedValue.fairCloud, step: 5)
            Stepper("Fair: cloud up to \(Int(t.wrappedValue.fairCloud))%", value: t.fairCloud, in: t.wrappedValue.goodCloud...90, step: 5)
            Stepper("Good: transparency up to \(Int(t.wrappedValue.goodTransparency))", value: t.goodTransparency,
                    in: 0...t.wrappedValue.fairTransparency)
            Stepper("Fair: transparency up to \(Int(t.wrappedValue.fairTransparency))", value: t.fairTransparency,
                    in: t.wrappedValue.goodTransparency...26)
            Stepper("GO: \(Int(t.wrappedValue.goRunMinutes)) minutes of Good", value: t.goRunMinutes, in: 30...360, step: 15)
            Stepper("MARGINAL: \(Int(t.wrappedValue.marginalRunMinutes)) minutes of Good or Fair", value: t.marginalRunMinutes,
                    in: 15...240, step: 15)
            Toggle("Dew warnings", isOn: t.dewWarnings)
            if t.wrappedValue.dewWarnings {
                Stepper("Dew possible within \(Int(t.wrappedValue.dewWatch)) degrees", value: t.dewWatch, in: t.wrappedValue.dewWarning...10)
                Stepper("Dew likely within \(Int(t.wrappedValue.dewWarning)) degrees", value: t.dewWarning, in: 1...t.wrappedValue.dewWatch)
            }
            windRow("FRA400 windy from", value: t.wideWindCaution, upTo: t.wrappedValue.wideWindNoGo)
            windRow("FRA400 too windy from", value: t.wideWindNoGo, from: t.wrappedValue.wideWindCaution)
            windRow("RC6 windy from", value: t.longWindCaution, upTo: t.wrappedValue.longWindNoGo)
            windRow("RC6 too windy from", value: t.longWindNoGo, from: t.wrappedValue.longWindCaution)
            Button("Reset to defaults") { model.settings.thresholds = Thresholds() }
                .disabled(model.settings.thresholds == Thresholds())
        } header: {
            Text("Go or no-go thresholds")
        } footer: {
            Text("Each hour takes the worst class its cloud, transparency and wind give. Transparency is Astrospheric's index: lower is better, 27 or more counts as cloud. Dew compares temperature with dew point. The RC6 limits apply to any rig finer than 1.5 arcseconds per pixel.")
        }
    }

    /// Wind steps of about 1 mile per hour, shown in miles per hour; stored in metres per second.
    private func windRow(_ title: String, value: Binding<Double>, from low: Double = 1, upTo high: Double = 20) -> some View {
        Stepper("\(title) \(VerdictText.mph(value.wrappedValue)) miles per hour", value: value, in: low...high, step: 0.447)
    }
}
