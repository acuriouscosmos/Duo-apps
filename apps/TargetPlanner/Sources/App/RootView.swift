import PlannerCore
import SwiftUI
import UIKit

enum AppTab: Hashable { case tonight, targets, map, plan, logbook, settings }

/// The spec's four tabs plus the sky map and the Logbook (feature audit FS2). On the Duo's outer display the system draws the tab bar on the side.
struct RootView: View {
    @Environment(AppModel.self) private var model
    @State private var tab = AppTab.tonight
    /// -logbookScene watch | mytargets (CI screenshots): which of the two is shown in a sheet.
    @State var projectScene: String?
    /// Launch argument -seasonScene <target id>: shows that target's season section alone (CI screenshots).
    @State private var seasonScene = UserDefaults.standard.string(forKey: "seasonScene")
    /// Audit packages 7 and 8 screenshot scenes: -mosaicScene <target id> (mosaic editor on the active rig),
    /// -rigScene <rig id> (rig editor), -verdictScene 1 (the verdict card on a sample night with every package 8 line).
    /// Sky map Phase F: -framingScene <target id> (the target page's framing preview over real sky).
    /// Audit package 9: -fieldScene <target id>[:framings] (Also in this field and the framings), -dustScene <target id>
    /// (the Brightness section with measured dust).
    @State private var packageScene: String? = ["mosaicScene", "rigScene", "verdictScene", "framingScene", "fieldScene",
                                                "dustScene"]
        .first { UserDefaults.standard.string(forKey: $0) != nil }

    /// CHECK ONLY (never merge): -sheetScene <name> shows one screen in a sheet.
    @State private var auditSheet = UserDefaults.standard.string(forKey: "sheetScene")

    var body: some View {
        TabView(selection: $tab) {
            Tab("Tonight", systemImage: "moon.stars", value: AppTab.tonight) {
                TonightView()
            }
            Tab("Targets", systemImage: "scope", value: AppTab.targets) {
                if let id = UserDefaults.standard.string(forKey: "detailScene") {
                    // CHECK ONLY: the page reads the ranked rows through an index that isn't observed, so wait for them.
                    NavigationStack { if model.rows.isEmpty { ProgressView() } else { TargetDetailView(id: id) } }
                } else {
                    TargetsView()
                }
            }
            Tab("Map", systemImage: "map", value: AppTab.map) {
                SkyMapScreen()
            }
            Tab("Plan", systemImage: "calendar.day.timeline.left", value: AppTab.plan) {
                PlanView()
            }
            Tab("Logbook", systemImage: "book.closed", value: AppTab.logbook) {
                LogbookView()
            }
            Tab("Settings", systemImage: "gearshape", value: AppTab.settings) {
                SettingsView()
            }
        }
        .onAppear {
            // Launch argument -skymapScene <name>: opens the map on a fixed camera (CI screenshots).
            if let scene = UserDefaults.standard.string(forKey: "skymapScene") {
                model.skyMap.apply(scene: scene)
                tab = .map
            }
            // Launch argument -logbookScene <page>: opens the Logbook on sample hours (CI screenshots, simulator only).
            // -logbookScene watch | mytargets: the same sample with statuses and goals, on Tonight or in My targets.
            if let scene = UserDefaults.standard.string(forKey: "logbookScene") {
                tab = scene == "watch" || scene == "mytargets" ? .tonight : .logbook
            }
        }
        .onAppear {
            // CHECK ONLY (never merge).
            switch UserDefaults.standard.string(forKey: "tabScene") {
            case "targets": tab = .targets
            case "map": tab = .map
            case "plan": tab = .plan
            case "logbook": tab = .logbook
            case "settings": tab = .settings
            default: break
            }
            if UserDefaults.standard.string(forKey: "detailScene") != nil { tab = .targets }
        }
        .task { await AuditScenes.run(model) }
        .overlay(alignment: .bottomLeading) {
            if UserDefaults.standard.bool(forKey: "auditDiag") { AuditDiagOverlay() }
        }
        .sheet(isPresented: Binding(get: { auditSheet != nil }, set: { if !$0 { auditSheet = nil } })) {
            switch auditSheet {
            case "builder": PlanBuilderSheet()
            case "hourly": NavigationStack { HourlyConditionsList().navigationTitle("Hourly") }
            case "settings-forecast": NavigationStack { ForecastSettingsPage() }
            case "settings-site": NavigationStack { SiteSettingsPage() }
            case "settings-rigs": NavigationStack { RigSettingsPage() }
            case "settings-ranking": NavigationStack { RankingSettingsPage() }
            case "settings-plans": NavigationStack { PlanSettingsPage() }
            case "settings-notifications": NavigationStack { NotificationSettingsPage() }
            case "settings-about": NavigationStack { AboutSettingsPage() }
            case "method":
                NavigationStack {
                    MethodNoteView(title: "How this works",
                                   text: "Targets above your horizon for less than the minimum window are hidden from the list. Guessed brightness: most dark nebulae have only a type default. When the switch is on their brightness factor is halved, so measured targets lead.")
                }
            case "placeholders":
                NavigationStack {
                    List {
                        Section { VerdictCardPlaceholder() }
                        Section { ForEach(0..<4, id: \.self) { _ in TargetRowPlaceholder() } }
                    }
                    .navigationTitle("Loading shapes")
                }
            default: EmptyView()
            }
        }
        // Show on map (target page or the map's search) opens the Map tab.
        .onChange(of: model.skyMap.openMapRequest) { tab = .map }
        .onChange(of: model.openSettingsRequest) { tab = .settings }
        .sheet(isPresented: Binding(get: { seasonScene != nil }, set: { if !$0 { seasonScene = nil } })) {
            NavigationStack {
                if model.catalog != nil, let id = seasonScene, let t = model.target(id) {
                    List { SeasonSection(target: t) }.navigationTitle(t.displayName)
                } else {
                    ProgressView("Loading the catalog…")
                }
            }
        }
        .sheet(isPresented: Binding(get: { packageScene != nil }, set: { if !$0 { packageScene = nil } })) {
            PackageSceneView(scene: packageScene ?? "", value: UserDefaults.standard.string(forKey: packageScene ?? "") ?? "")
        }
        .task { await applyProjectScene() }
        .sheet(isPresented: Binding(get: { projectScene != nil }, set: { if !$0 { projectScene = nil } })) {
            NavigationStack {
                if projectScene == "mytargets" {
                    MyTargetsView()
                } else {
                    List { ProjectWatchSection() }.navigationTitle("Tonight")
                }
            }
        }
        .safeAreaInset(edge: .top) { StorageBanner() }
        .tint(Theme.accent)
        // Aesthetics audit A1: the app has one look, the dark one, like the sky it shows.
        .preferredColorScheme(.dark)
    }
}

extension RootView {
    /// CI screenshots (simulator only): seeds the sample projects for the watch on Tonight and for My targets.
    func applyProjectScene() async {
        #if targetEnvironment(simulator)
        guard let scene = UserDefaults.standard.string(forKey: "logbookScene"), scene == "watch" || scene == "mytargets"
        else { return }
        for _ in 0..<120 where model.catalog == nil { try? await Task.sleep(for: .milliseconds(250)) }
        model.seedSampleProjects()
        // The watch is worked out a moment after the statuses change.
        try? await Task.sleep(for: .seconds(3))
        projectScene = scene
        #endif
    }
}

struct PlaceholderScreen: View {
    let title: String
    let note: String

    var body: some View {
        NavigationStack {
            ContentUnavailableView(title, systemImage: "hammer", description: Text(note))
                .navigationTitle(title)
        }
    }
}

/// CI screenshot scenes for audit packages 7 and 8.
struct PackageSceneView: View {
    @Environment(AppModel.self) private var model
    let scene: String
    let value: String

    var body: some View {
        switch scene {
        case "mosaicScene":
            if model.catalog != nil, let t = model.target(value) {
                MosaicEditorSheet(target: t, filter: nil, rig: model.rig)
            } else {
                ProgressView("Loading the catalog…")
            }
        case "rigScene":
            NavigationStack { RigEditor(rigID: value) }
        case "framingScene":
            NavigationStack {
                if model.catalog != nil, let t = model.target(value) {
                    List { Section("Framing on \(model.rig.name)") { FramingPreview(rig: model.rig, target: t) } }
                        .navigationTitle(t.displayName)
                } else {
                    ProgressView("Loading the catalog…")
                }
            }
        case "fieldScene", "dustScene":
            NavigationStack {
                // "-fieldScene M42:framings" skips the list so both framings fit one screenshot.
                let id = value.split(separator: ":").first.map(String.init) ?? value
                if model.catalog != nil, let t = model.target(id) {
                    List {
                        if scene == "fieldScene" {
                            FieldNeighboursSection(target: t, showsList: !value.hasSuffix(":framings"))
                        } else {
                            BrightnessSection(target: t)
                        }
                    }
                    .navigationTitle(t.displayName)
                    .task { await model.loadFieldGroup(for: t) }
                } else {
                    ProgressView("Loading the catalog…")
                }
            }
        default:
            NavigationStack {
                List { Section { VerdictCardContent(v: .package8Sample(), rigID: model.rig.id) } }
                    .navigationTitle("Sample night")
            }
        }
    }
}

/// CHECK ONLY (branch claude/audit-build-check, never merge): demo data and a scroll offset for the CI scenes.
@MainActor
enum AuditScenes {
    /// -auditOmit card,timeline,outlook,darkness,motion: parts of Tonight left out, to find which one stalls.
    nonisolated static let omit = Set((UserDefaults.standard.string(forKey: "auditOmit") ?? "").split(separator: ",").map(String.init))

    /// The bundled real forecast (2026-12-13) moved forward by whole days so it covers tonight.
    nonisolated static func seedForecast(_ cache: ForecastCache) {
        guard let url = Bundle.main.url(forResource: "demo-forecast", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              var root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              var hours = root["HourlyForecast"] as? [[String: Any]] else { return }
        let iso = ISO8601DateFormatter()
        guard let first = (hours.first?["UTCForecastHour"] as? String).flatMap({ iso.date(from: $0) }) else { return }
        // The first hour is 10 AM at the site. Counting days from 2 hours 50 minutes before it (about sunrise) puts
        // the forecast's first night, a clear one, on tonight; -auditCloudy 1 puts its second, overcast night there.
        var days = ((Date.now.timeIntervalSince(first.addingTimeInterval(-10200))) / 86400).rounded(.down)
        if UserDefaults.standard.bool(forKey: "auditCloudy") { days -= 1 }
        for i in hours.indices {
            if let d = (hours[i]["UTCForecastHour"] as? String).flatMap({ iso.date(from: $0) }) {
                hours[i]["UTCForecastHour"] = iso.string(from: d.addingTimeInterval(days * 86400))
            }
        }
        root["HourlyForecast"] = hours
        guard let out = try? JSONSerialization.data(withJSONObject: root) else { return }
        _ = try? cache.store(raw: out, fetchedAt: Date.now.addingTimeInterval(-1500))
    }

    static func run(_ model: AppModel) async {
        let d = UserDefaults.standard
        if d.string(forKey: "demoScene") != nil, !d.bool(forKey: "auditNoPlan"), model.userLog.plans.isEmpty {
            for _ in 0..<60 where model.rows.isEmpty { try? await Task.sleep(for: .seconds(0.5)) }
            try? await Task.sleep(for: .seconds(1))
            if let choice = await model.buildPlanChoices().first, model.userLog.plans.isEmpty {
                model.savePlan(name: "", entries: model.entries(from: choice), nights: 5)
                if let plan = model.userLog.activePlan, let e = plan.entries.first {
                    model.logHours(2.5, plan: plan.id, entry: e.id, filter: e.goals.first?.filter)
                }
                model.rebuildTracks(debounce: false)
            }
        }
        if d.bool(forKey: "auditExpand") { model.skyMap.showTimeBar = true }
        let y = d.double(forKey: "scrollY")
        guard y > 0 else { return }
        for _ in 0..<40 {
            try? await Task.sleep(for: .seconds(0.75))
            scroll(to: y)
        }
    }

    /// Moves the largest scroll view of the frontmost screen (a sheet's, when one is up) to `y` points down.
    private static func scroll(to y: Double) {
        guard let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first,
              let window = scene.windows.first(where: \.isKeyWindow) ?? scene.windows.first,
              var top = window.rootViewController else { return }
        while let next = top.presentedViewController { top = next }
        var best: UIScrollView?
        func walk(_ v: UIView) {
            if let s = v as? UIScrollView, s.bounds.height > 200, s.contentSize.height > s.bounds.height + 1,
               s.bounds.width * s.bounds.height > (best.map { $0.bounds.width * $0.bounds.height } ?? 0) {
                best = s
            }
            v.subviews.forEach(walk)
        }
        walk(top.view)
        guard let s = best else { return }
        let top0 = -s.adjustedContentInset.top
        let maxY = max(top0, s.contentSize.height - s.bounds.height + s.adjustedContentInset.bottom)
        s.setContentOffset(CGPoint(x: s.contentOffset.x, y: min(top0 + y, maxY)), animated: false)
    }
}


/// CHECK ONLY (never merge): what the model holds, and two counters that stop if the main thread or the task pool
/// stalls (a timer on the run loop, and a sleeping task).
struct AuditDiagOverlay: View {
    @Environment(AppModel.self) private var model
    @State private var timerBeats = 0
    @State private var taskBeats = 0
    private let timer = Timer.publish(every: 0.5, on: .main, in: .common).autoconnect()

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text("timer \(timerBeats) · task \(taskBeats)")
            Text("publish started \(model.auditPublish.started) · current \(model.auditPublish.current) · feed set \(model.auditPublish.feedSet)")
            Text("feed \(model.feed == nil ? "nil" : "yes") · verdict \(model.verdict.map { $0.level?.rawValue ?? "astronomy" } ?? "nil")")
            Text("rows \(model.rows.count) · version \(model.rowsVersion) · ranking \(model.isRanking ? "yes" : "no")")
            Text("omit \(AuditScenes.omit.sorted().joined(separator: ","))")
        }
        .font(.system(size: 11).monospacedDigit())
        .foregroundStyle(.green)
        .padding(6)
        .background(.black)
        .onReceive(timer) { _ in timerBeats += 1 }
        .task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(500))
                taskBeats += 1
            }
        }
    }
}
