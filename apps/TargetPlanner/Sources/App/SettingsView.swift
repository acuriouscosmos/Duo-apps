import PlannerCore
import SwiftUI

/// Settings (aesthetics audit B6): ten rows, each with a symbol and a line that says what is set, each opening its
/// own page. Before this the screen was one page about 4,000 points long. Appearance (the background behind the
/// lists) joined the nine on 2026-12-21.
struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @AppStorage(AppBackgroundStyle.key) private var backgroundStyle = AppBackgroundStyle.standard
    /// Launch argument -settingsPage appearance (CI screenshots): Settings opens on that page.
    @State private var showAppearance = UserDefaults.standard.string(forKey: "settingsPage") == "appearance"
    /// -settingsPage moon: Settings opens on the Moon rules.
    @State private var showMoonRules = UserDefaults.standard.string(forKey: "settingsPage") == "moon"
    /// -settingsPage plans: Settings opens on Plans and logging.
    @State private var showPlans = UserDefaults.standard.string(forKey: "settingsPage") == "plans"

    var body: some View {
        NavigationStack {
            List {
                page("Forecast and verdict", "cloud.sun", forecastSummary) { ForecastSettingsPage() }
                page("Site and sky", "mappin.and.ellipse", siteSummary) { SiteSettingsPage() }
                page("Rigs and filters", "camera.aperture", rigSummary) { RigSettingsPage() }
                page("Ranking", "list.number", rankingSummary) { RankingSettingsPage() }
                page("Plans and logging", "calendar", planSummary) { PlanSettingsPage() }
                page("Notifications", "bell", notificationSummary) { NotificationSettingsPage() }
                page("Sky map and storage", "map", mapSummary) { SkyMapSettingsPage() }
                page("Appearance", "paintpalette", "\(backgroundStyle.title) background") { AppearanceSettingsPage() }
                page("Backup", "externaldrive", "Export, import and the daily copies") { BackupSettingsPage() }
                page("About", "info.circle", aboutSummary) { AboutSettingsPage() }
            }
            .appBackground()
            .navigationDestination(isPresented: $showAppearance) { AppearanceSettingsPage() }
            .navigationDestination(isPresented: $showMoonRules) { MoonRulesPage() }
            .navigationDestination(isPresented: $showPlans) { PlanSettingsPage() }
            .navigationTitle("Settings")
            // Settings is a sheet opened by the gear button on each tab.
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
    }

    private func page<Destination: View>(_ title: String, _ symbol: String, _ summary: String,
                                         @ViewBuilder destination: () -> Destination) -> some View {
        NavigationLink {
            destination()
        } label: {
            Label {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                    Text(summary).font(.note).foregroundStyle(.secondary).lineLimit(1)
                }
            } icon: {
                Image(systemName: symbol)
            }
        }
    }

    private var forecastSummary: String {
        model.hasKey ? "Astrospheric key saved" : "No Astrospheric key yet"
    }

    private var siteSummary: String {
        // One line on the outer display: the summaries stay under about 40 characters.
        let site = model.settings.site
        return "\(site.name) · Bortle \(site.bortle)"
    }

    private var rigSummary: String {
        let n = model.settings.filtersInWheel.count
        return "\(model.rig.name) active · \(n) \(n == 1 ? "filter" : "filters")"
    }

    private var rankingSummary: String {
        "Windows from \(Int(model.settings.minimumWindowMinutes)) minutes"
    }

    private var planSummary: String {
        let n = model.settings.flags.count
        return "Setup \(Int(model.settings.setupMinutes)) minutes · \(n) \(n == 1 ? "target" : "targets") with a status"
    }

    private var notificationSummary: String {
        guard model.settings.notificationsOn else { return "Off" }
        return String(format: "Daily at %d:%02d %@", (model.settings.notifyHour + 11) % 12 + 1, model.settings.notifyMinute,
                      model.settings.notifyHour < 12 ? "AM" : "PM")
    }

    /// "Forecast 40 minutes old", or "No forecast yet" as it stands.
    private var aboutSummary: String {
        let age = model.forecastAge
        return age.hasPrefix("No forecast") ? age : "Forecast \(age)"
    }

    private var mapSummary: String {
        ByteCountFormatter.string(fromByteCount: model.skyMap.packBytesOnDisk, countStyle: .file) + " on this phone"
    }
}

/// A long explanation one tap away instead of a paragraph under the section (aesthetics audit B1).
struct InfoRow: View {
    var title = "How this works"
    let text: String

    var body: some View {
        NavigationLink {
            MethodNoteView(title: title, text: text)
        } label: {
            Label(title, systemImage: "info.circle")
        }
    }
}

/// A stepper with its name on the left and its value on the right (aesthetics audit B6).
struct ValueStepper<V: Strideable>: View {
    let title: String
    let text: String
    @Binding var value: V
    let range: ClosedRange<V>
    var step: V.Stride = 1

    var body: some View {
        Stepper(value: $value, in: range, step: step) {
            LabeledContent(title, value: text)
        }
    }
}

/// The Astrospheric key, refreshing, and the go or no-go thresholds.
struct ForecastSettingsPage: View {
    @Environment(AppModel.self) private var model
    @State private var showKeyEntry = false

    var body: some View {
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
                InfoRow(title: "Credits and refreshing",
                        text: "A fresh forecast costs about 130 credits; a repeat within the same model run costs 15. Manual refresh needs the forecast to be over 1 hour old. The app stops at \(RefreshPolicy.dailyCreditCeiling.formatted()) credits a day. Your allowance is 100,000 a month.")
            } header: {
                Text("Astrospheric")
            }
            ThresholdsSection()
        }
        .appBackground()
        .navigationTitle("Forecast and verdict")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $showKeyEntry) { KeyEntrySheet() }
    }
}

struct SiteSettingsPage: View {
    var body: some View {
        List { SiteSection() }.appBackground()
            .navigationTitle("Site and sky")
            .navigationBarTitleDisplayMode(.inline)
    }
}

struct RigSettingsPage: View {
    var body: some View {
        List {
            RigSection()
            FilterWheelSection()
        }
        .appBackground()
        .navigationTitle("Rigs and filters")
        .navigationBarTitleDisplayMode(.inline)
    }
}

struct RankingSettingsPage: View {
    var body: some View {
        List { RankingSection() }.appBackground()
            .navigationTitle("Ranking")
            .navigationBarTitleDisplayMode(.inline)
    }
}

/// Planning times, My targets and clearing statuses.
struct PlanSettingsPage: View {
    @Environment(AppModel.self) private var model
    @State private var showClearFlags = false

    var body: some View {
        List {
            EstimateSection()
            Section {
                NavigationLink {
                    MyTargetsView()
                } label: {
                    LabeledContent("My targets", value: "\(model.settings.flags.count)")
                }
                Button("Clear every status", role: .destructive) { showClearFlags = true }
                    .disabled(model.settings.flags.isEmpty)
            } header: {
                Text("Statuses")
            } footer: {
                Text("Shortlist, In progress, Done and Skip are set on a target's page.")
            }
        }
        .appBackground()
        .navigationTitle("Plans and logging")
        .navigationBarTitleDisplayMode(.inline)
        .confirmationDialog("Clear every shortlist, in-progress, done and skip status?", isPresented: $showClearFlags,
                            titleVisibility: .visible) {
            Button("Clear \(model.settings.flags.count) of them", role: .destructive) { model.settings.flags = [:] }
        }
    }
}

struct NotificationSettingsPage: View {
    var body: some View {
        List { NotificationSection() }.appBackground()
            .navigationTitle("Notifications")
            .navigationBarTitleDisplayMode(.inline)
    }
}

struct SkyMapSettingsPage: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        List {
            Section {
                LabeledContent("On this phone", value: ByteCountFormatter.string(fromByteCount: model.skyMap.packBytesOnDisk,
                                                                                    countStyle: .file))
                NavigationLink("Storage and downloads") { SkyStorageView(map: model.skyMap) }
                NavigationLink("Sky map credits") { SkyCreditsView() }
            } footer: {
                Text("What the map shows is set on the map, under Layers.")
            }
        }
        .appBackground()
        .navigationTitle("Sky map and storage")
        .navigationBarTitleDisplayMode(.inline)
    }
}

struct BackupSettingsPage: View {
    var body: some View {
        List { BackupSection() }.appBackground()
            .navigationTitle("Backup")
            .navigationBarTitleDisplayMode(.inline)
    }
}

/// The forecast's bookkeeping (moved from Tonight, aesthetics audit E1) and Debug (F1).
struct AboutSettingsPage: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        List {
            Section("Forecast") {
                LabeledContent("Forecast age", value: model.forecastAge)
                if let run = model.forecastEntry?.forecast.modelRunDate {
                    LabeledContent("Forecast from", value: model.day(run, format: "EEE h a"))
                }
                CreditMeter(ledger: model.ledger)
            }
            Section {
                NavigationLink("Debug") {
                    List {
                        NavigationLink("Last raw forecast") { RawForecastView() }
                        RankTimeReadout()
                        Toggle("Map alignment diagnostic", isOn: Binding(
                            get: { model.skyMap.settings.alignmentDiagnostics },
                            set: { model.skyMap.settings.alignmentDiagnostics = $0 }))
                    }
                    .appBackground()
                    .navigationTitle("Debug")
                }
            }
        }
        .appBackground()
        .navigationTitle("About")
        .navigationBarTitleDisplayMode(.inline)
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
            .appBackground()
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
                    LabeledContent("First hour (UTC)", value: entry.latest.utcStart.formatted(.iso8601))
                    LabeledContent("ModelTime", value: entry.latest.modelTime ?? "—")
                    LabeledContent("Call cost", value: entry.latest.creditCost.map(String.init) ?? "—")
                    LabeledContent("Credits remaining", value: entry.latest.creditsRemaining.map(String.init) ?? "—")
                    LabeledContent("Hours", value: "\(entry.latest.hourCount)")
                    ForEach(ForecastField.allCases, id: \.self) { field in
                        LabeledContent(field.rawValue,
                                       value: "\(entry.latest.series[field.rawValue]?.compactMap { $0 }.count ?? 0) values")
                            .font(.footnote)
                    }
                    if let url = shareFile(entry) {
                        ShareLink(item: url) { Label("Share raw JSON", systemImage: "square.and.arrow.up") }
                    }
                }
                Section("First 12 hours") {
                    ForEach(0..<min(entry.latest.hourCount, 12), id: \.self) { hour in
                        HourRow(forecast: entry.latest, hour: hour, time: model.time(entry.latest.date(ofHour: hour)))
                    }
                }
                Section("Raw (first 6,000 characters)") {
                    Text(String(String(decoding: entry.raw, as: UTF8.self).prefix(6000)))
                        .font(.caption2.monospaced())
                        .textSelection(.enabled)
                }
            }
            .appBackground()
            .navigationTitle("Raw forecast")
        } else {
            ContentUnavailableView("No forecast yet", systemImage: "doc.text").appBackground()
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
            ValueStepper(title: "Bortle", text: "\(model.settings.site.bortle)", value: $model.settings.site.bortle, range: 1...9)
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
        } header: {
            Text("Site")
        } footer: {
            Text("Nautical darkness suits narrowband.")
        }
    }
}

/// What decides the ranked list besides the rig: the shortest window worth listing, guessed brightness, and how much
/// moonlight counts through D1 and D2.
struct RankingSection: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        Section {
            ValueStepper(title: "Minimum window", text: "\(Int(model.settings.minimumWindowMinutes)) minutes",
                         value: $model.settings.minimumWindowMinutes, range: 15...240, step: 15)
            Toggle("Rank guessed brightness lower", isOn: $model.settings.rankGuessesLower)
            ValueStepper(title: "Moonlight through D1 and D2", text: "\(Int((model.settings.narrowbandMoonlight * 100).rounded()))%",
                         value: $model.settings.narrowbandMoonlight, range: 0...1, step: 0.05)
            InfoRow(text: "Targets above your horizon for less than the minimum window are hidden from the list. Guessed brightness: most dark nebulae, faint LBN and Abell PNe have only a type default, and some nebulae the survey didn't detect have only an upper limit. When the switch is on their brightness factor is halved, so measured targets lead. Moonlight through D1 and D2 scales how much of the Moon's sky brightening counts against D1 and D2, in plans and in the ranked Targets list. Each line then gets its own share: moonlight is bluer than the sky, so oxygen sees about 1.4 times the visual-band moonlight, hydrogen-alpha about half and sulfur a little less.")
        } footer: {
            Text("Changes re-rank the Targets list.")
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
            Text("Tap a rig for its rotation, sub length and optics, or to add a second configuration.")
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
                    InfoRow(title: "Rotation and rotators", text: "Rotation as the ASIAIR shows it after a plate solve: 90° puts the frame's long side north to south, 0° east to west. Framing and mosaics use it. Turn on Camera can rotate when a rotator can turn the camera between targets; mosaic suggestions may then turn the grid to the target.")
                } header: {
                    Text("Camera")
                } footer: {
                    Text("Rotation as the ASIAIR shows it: 90° is long side north to south.")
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
            .appBackground()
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
            NavigationLink("Moon rules") { MoonRulesPage() }
        } header: {
            Text("Filters in the wheel")
        } footer: {
            Text("Ranking uses only these. The IR pass is for plans and logging only.")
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
            InfoRow(title: "What each one sends",
                    text: "One notification a day with the verdict, best window, clear and rain times, and your plan. It names the forecast it stands on and how old that is. You get one more alert before dusk only when a new forecast changes tonight's pick, turns GO into NO-GO or back, or makes rain likely. Tonight's pick changes only for a gain of an hour or more, or when it is no longer possible, and stands once its first window starts. The morning reminder comes at 9 AM after a GO or MARGINAL night when your plan had targets scheduled and nothing is logged; the Plan tab shows it too. The season ending alert comes once per target and season, when a target in progress has under three weeks of season left and hours still to go.")
        } header: {
            Text("Notifications")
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
            ValueStepper(title: "Good: cloud up to", text: "\(Int(t.wrappedValue.goodCloud))%", value: t.goodCloud,
                         range: 0...t.wrappedValue.fairCloud, step: 5)
            ValueStepper(title: "Fair: cloud up to", text: "\(Int(t.wrappedValue.fairCloud))%", value: t.fairCloud,
                         range: t.wrappedValue.goodCloud...90, step: 5)
            ValueStepper(title: "Good: transparency up to", text: "\(Int(t.wrappedValue.goodTransparency))", value: t.goodTransparency,
                         range: 0...t.wrappedValue.fairTransparency)
            ValueStepper(title: "Fair: transparency up to", text: "\(Int(t.wrappedValue.fairTransparency))", value: t.fairTransparency,
                         range: t.wrappedValue.goodTransparency...26)
            ValueStepper(title: "GO: minutes of Good", text: "\(Int(t.wrappedValue.goRunMinutes))", value: t.goRunMinutes,
                         range: 30...360, step: 15)
            ValueStepper(title: "MARGINAL: minutes of Good or Fair", text: "\(Int(t.wrappedValue.marginalRunMinutes))",
                         value: t.marginalRunMinutes, range: 15...240, step: 15)
            Toggle("Dew warnings", isOn: t.dewWarnings)
            if t.wrappedValue.dewWarnings {
                ValueStepper(title: "Dew possible within", text: "\(Int(t.wrappedValue.dewWatch)) degrees", value: t.dewWatch,
                             range: t.wrappedValue.dewWarning...10)
                ValueStepper(title: "Dew likely within", text: "\(Int(t.wrappedValue.dewWarning)) degrees", value: t.dewWarning,
                             range: 1...t.wrappedValue.dewWatch)
            }
            windRow("FRA400 windy from", value: t.wideWindCaution, upTo: t.wrappedValue.wideWindNoGo)
            windRow("FRA400 too windy from", value: t.wideWindNoGo, from: t.wrappedValue.wideWindCaution)
            windRow("RC6 windy from", value: t.longWindCaution, upTo: t.wrappedValue.longWindNoGo)
            windRow("RC6 too windy from", value: t.longWindNoGo, from: t.wrappedValue.longWindCaution)
            Button("Reset to defaults") { model.settings.thresholds = Thresholds() }
                .disabled(model.settings.thresholds == Thresholds())
            InfoRow(text: "Each hour takes the worst class its cloud, transparency and wind give. Transparency is Astrospheric's index: lower is better, 27 or more counts as cloud. Dew compares temperature with dew point. The RC6 limits apply to any rig finer than 1.5 arcseconds per pixel.")
        } header: {
            Text("Go or no-go thresholds")
        }
    }

    /// Wind steps of about 1 mile per hour, shown in miles per hour; stored in metres per second.
    private func windRow(_ title: String, value: Binding<Double>, from low: Double = 1, upTo high: Double = 20) -> some View {
        ValueStepper(title: title, text: "\(VerdictText.mph(value.wrappedValue)) miles per hour", value: value,
                     range: low...high, step: 0.447)
    }
}
