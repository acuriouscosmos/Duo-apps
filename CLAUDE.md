# Duo-apps — notes for Claude

iPhone apps for **iPhone Duo**, written by Claude, built entirely in GitHub Actions
(no local Mac). Jake tests on-device via TestFlight.

**Phone-only project.** Jake works on this exclusively from his iPhone Duo. Everything learned must live
where the phone can reach it: this file (canonical) and the claude.ai project doc
`claude/duo-apps-pipeline.md` (summary). Update both at milestones. Never rely on his laptop.

## Layout
- `apps/<Name>/project.yml` — XcodeGen spec (the .xcodeproj is generated in CI, never committed)
- `apps/<Name>/Sources`, `Resources` (asset catalog incl. 1024 px AppIcon, or an `AppIcon.icon` folder as in TargetPlanner — an icon is required for upload)
- `apps/<Name>/ExportOptions.plist` — app-store-connect + upload
- `scripts/asc_prepare.py` — registers bundle ID(s), checks the App Store Connect app record exists.
  Optional `apps/<Name>/asc.json`: `bundleIdSuffixes` (e.g. `.Widgets` for an extension) and
  `capabilities` to enable on every ID.
- `scripts/sim_screenshot.sh` — iPhone Duo simulator screenshot when the runner's Xcode has one; optional
  `apps/<Name>/sim_scenes.txt` relaunches with arguments per scene (name, wait seconds, args) and shoots each.
- `.github/workflows/build.yml` — `plan` job picks the apps: every `apps/<Name>` folder the push/PR
  touched (all apps if `build.yml` or `scripts/` changed; other workflows and docs-only pushes build nothing);
  manual run builds the `app` input. Then a matrix `build` job per app on runner `xcode-27`:
  logic tests → unsigned simulator build → TestFlight upload on push to main / manual run.
- `apps/<Name>/LogicTests/` (optional) — `main.swift` + `sources.txt` (app files it needs). CI compiles
  them with `xcrun swiftc -swift-version 6` and runs them on the Mac; a failure blocks the upload but the
  simulator build still runs, so one run shows both. Keep pure logic free of UIKit so it can be tested here.
  Vision's `.accurate` text model fails on the CI runner ("nilError"); `.fast` works. Code paths
  must not depend on the accurate model being available.
- `apps/<Name>/PlannerCore/Package.swift` (optional) — a local Swift package; the logic-test step also
  runs `swift test` on it (Swift Testing works). Either kind of test failing blocks the upload.
  The cloud sandbox can run most PlannerCore tests on Linux with Swift 6.1 from Docker Hub's `swift` image
  (recipe: `apps/TargetPlanner/NOTES.md`, sky map Phase B); catches Swift 6 errors before a CI round.

Bundle ID = `io.github.<owner>.<AppFolder>`. CI passes `BUNDLE_ID_PREFIX=io.github.<owner>` (not
PRODUCT_BUNDLE_IDENTIFIER, which would give an extension the app's ID); each target's project.yml
sets `PRODUCT_BUNDLE_IDENTIFIER: $(BUNDLE_ID_PREFIX).<App>[.Widgets]`. Build number = `run_number.run_attempt`
(project.yml must map CFBundleVersion to $(CURRENT_PROJECT_VERSION) or uploads reuse "1").
Secrets: APPLE_TEAM_ID, ASC_KEY_ID, ASC_ISSUER_ID, ASC_KEY_P8 (Admin-role App Store Connect key).
A new app folder needs its own app record in App Store Connect (can't be created via API).

## iPhone Duo design rules
- Two layout branches by **size class**: outer display = compact width (like other iPhones),
  inner display = regular/regular. Don't branch on idiom; there is intentionally no API to tell
  inner from outer.
- Inner display has a fold region; use reserved regions / safe areas, keep controls off the hinge.
- On the outer display the system puts toolbars/tab bars on the side.
- Apps resize live between displays (state preserved) — never assume a fixed size.
- Device uses Touch ID, not Face ID.
- App Store validation requires all four UISupportedInterfaceOrientations (multitasking rule).
- Display sizes, confirmed on Jake's Duo 2026-12-05 (3x):
  outer portrait 466×678 pt compact/regular; outer landscape 678×466 compact/compact;
  inner portrait 669×951 regular/regular; inner landscape 951×669 regular/regular;
  book posture (inner landscape, folded along the hinge; app on one half) 469×669 compact/regular.
  Safe-area insets: inner portrait top 82 (status band); inner landscape and outer portrait trailing 84,
  outer landscape leading 84 (system side bar); home indicator bottom 34. The hinge itself adds no inset.
- Hinge (inner display): runs HORIZONTALLY across the middle in portrait, VERTICALLY in landscape.
  Book posture = inner landscape folded along that vertical hinge.
- NavigationSplitView collapses to one column at 669 pt (inner portrait). For two panes, split on the
  hinge yourself: portrait → VStack at full.height/2, landscape → HStack at full.width/2, computed in
  full-window coordinates minus the leading/top inset (insets are asymmetric, so a plain 50/50 of the
  safe area misses the hinge). See DuoStarter RegularLayout. Verified on device in both orientations
  2026-12-05 (build 12).
- While folding, size class can briefly change before the window size does (seen: compact at
  951×669). Layouts must tolerate a momentary mismatch.
- Runner has Xcode 27.0–27.2; the workflow selects the newest (27.2, iOS 27.2 SDK).
  The Duo simulator needs the device-specific runtime (iOS-27-2-iPhone19-4); boot+launch ≈ 7 min.
  It then stalls for about five minutes (scenes shot in that time can show loading states): `sim_scenes.txt` starts
  with a scene that only waits.

## Apps
- **DuoStarter** — layout inspector (sizes/insets/size classes, change log). Reference for the hinge split.
- **CouponClip** (`io.github.acuriouscosmos.CouponClip`, ASC name "CouponClipIt") — receipt coupon organizer
  (VisionKit/Vision OCR + barcode decode/redraw, SwiftData, hinge split). **Shelved 2026-12-05** (stores won't take
  phone coupons); kept as a reference. Details: `apps/CouponClip/NOTES.md`.
- **TargetPlanner** (`io.github.acuriouscosmos.TargetPlanner` + `.Widgets`; ASC name "Target Planner Astro";
  started 2026-12-12) — deep-sky target planner. Spec https://claude.ai/artifact/8F8xkNYfwJAiDRgFuMMhoQ ; build plan
  https://claude.ai/artifact/DykLXFaehB1xQYw2q6SfVA ; sky map plan https://claude.ai/artifact/8pbUypKQDpbdzNFUY9PWnU ;
  sky map framework (phases A–G, supersedes the plan's build sections) https://claude.ai/artifact/QGoW2L3XF1AaTYF27zSM8B .
  **Full history and technical notes: `apps/TargetPlanner/NOTES.md`** (read the relevant entry before touching a
  feature). Sky map handoff, one section per phase: `apps/TargetPlanner/SKYMAP.md`.
  Current state (2026-12-20): spec phases, sky map Phase 0/1 and A–G, audit packages 0–8 merged (PRs 2–20; tile
  packs on release `skytiles-nsns-dr0.2-v1`; v2 with star specks removed is on branch
  `claude/project-thread-3hp0l3`, see SKYMAP.md). Audit package 9 picks D5 (measured dust ranks dark nebulae) and F15
  (Also in this field, recommended group centre) merged as PR 21; F17, F18 left. Integration-hour ranges (PR 22)
  dropped by Jake 2026-12-20, not merged. More measured sulfur (options A + C, NOTES 2026-12-20) on the
  `claude/project-thread-y9qw6x` branch.
  Group centre trade-offs (frame-edge fix, trade-off centre, kept complex, no-centre reason; NOTES 2026-12-21) on the
  `claude/project-thread-5fckqq` branch (merged, PR 26). Sky map palettes (HOO, SHO, Foraxx, "Red, teal, yellow") and
  per-line brightness sliders (NOTES 2026-12-21) on the `claude/project-thread-8bvv6t` branch.
  Audit build (2026-12-21; three Fable 5.2 audits, design and PR order https://claude.ai/artifact/Na8DKu14NjLF9RDBVZSUj7 ):
  PR 1 the record and the Logbook (hours, goals, notes belong to the target; saved file `userlog-v2.json`; NOTES
  2026-12-21) merged as PR 28. PR 2 My targets and the project watch (Shortlist status, status follows logged hours,
  "My projects" on Tonight, season ending alert) merged as PR 29. PR 3 forecast, plan and map download fixes (offline
  refresh costs nothing, detail download retries, pack download streaming in `PackStream`) merged as PR 30. PR 4
  speed (search on prepared names, settings changes do only the work they need, night tracks on every core, kept
  date formatters; NOTES 2026-12-21) merged as PR 31. PR 5 look foundations (dark only, colour roles in
  `Sources/App/Theme.swift`, text and spacing roles, readable map sheets) merged as PR 32. PR 6 lists and Tonight
  (three-line target row with a score ring, type glyphs, verdict card, darkness strip, one chart style in
  `Sources/App/ChartStyle.swift`) merged as PR 33. PR 7 Plan, target page and map controls (compact plan entries
  with one filter and one logging row, plan actions in a More menu, target page header and night block, map controls
  in glass through `mapGlass`; five tabs with Settings behind a gear) merged as PR 34. PR 8 Settings, text and motion
  (nine Settings pages, long notes behind `InfoRow`, motion only through `Sources/App/Motion.swift`, placeholder and
  empty states) merged as PR 35. Part 9, asked by Jake 2026-12-21: one Framing section on the target page
  (`Sources/App/FramingSection.swift`: target, group or trade-off centre, and arrows that nudge the frame; the
  arithmetic is `FrameNudge` in PlannerCore) merged as PR 36. After the audit build, asked by Jake the same day: a
  background behind the lists that is not plain black (four styles in Settings, Appearance; NOTES 2026-12-21) merged
  as PR 37.
  AKARI dust gaps filled from Planck at tile load (`DustGapFill`, NOTES 2026-12-21) on the `claude/project-thread-gk9adz`
  branch (PR 38); the probe tiles behind its fixture are on the check-only branch `claude/project-thread-mlp1fd`.
  Run planner (Jake, 2026-12-21; framework https://claude.ai/artifact/4bMvofg4Zqgm11AkJcS7xd ; NOTES 2026-12-22), three
  phases on `claude/project-thread-tosso3`, one PR each: A Moon rules per filter and sky hours (merged, PR 39), B every plan
  obeys the rules (`PlanNight`, `RunSchedule`, "Look ahead"; merged, PR 40), C the builder ("Plan a run",
  `RunKind`, `RunCandidates`, `Sources/App/RunPlannerViews.swift`; merged, PR 42). Then, asked by Jake 2026-12-22: several
  filters per kind (`PlanEntry.chosenFilters`, `plannedFilters`; read the latter for what an entry is shot with).
  Weather-aware runs (Jake, 2026-12-22; framework https://claude.ai/artifact/TEPrfCTzYs69jtQocWF3cT ; NOTES 2026-12-22), three
  phases on `claude/project-thread-t3z4bz`, one PR each: A six nights by the weather (`NightOutlook`, `RunWeather`), two targets per
  new run plus a standby (`PlanEntry.standby`; merged, PR 44); B a likely finish range from past weather (`RunFinish`,
  `TypicalWeather`, record built by `tools/weather/build_clear_hours.py`, `SeasonPressure`; merged, PR 45); C steady picks and
  alerts (`TonightPick`, `ChangeAlert`, the unadvertised Shortcuts action `RefreshForecastIntent`; merged, PR 46).
  Layered app icon (`Resources/AppIcon.icon`, written by hand) and widgets that read in tinted and clear modes (Jake, 2026-12-22; audit
  C5 and G1; NOTES 2026-12-22) on `claude/project-thread-0usnrh`. The audit's two-pane unfolded layout (C2) is not wanted.
  Real-sky target pictures (Jake, 2026-12-22; audit E3; plan https://claude.ai/artifact/HE6kwL1Dvf55SGaV6z4oE9 ; NOTES
  2026-12-22): the `target-images` workflow makes them, the app shows them in rows and on target pages.
  The check-only branch `claude/audit-build-check` holds the audit build's screenshot harness (NEVER merge it;
  deleting it needs Jake's OK).
  The catalog is rebuilt only by the `sky-data` workflow (build → fit outlines → measure Hα and dust → build → review).
  Rules that hold everywhere:
  - All logic in `PlannerCore` (no UIKit; `swift test` on the Mac runner); helpers the app uses must be public.
  - Network hosts: Astrospheric v2 GetForecastData (key in Keychain), api.weather.gov (rain, US only), HiPS survey
    servers for on-demand sky tiles (CDS, simg.de/GAVO), GitHub release downloads (sky tile packs). The sandbox can't
    reach the survey hosts, HEASARC or USNO: data jobs run as GitHub Actions workflows (`catalog-sources`, `sky-data`,
    `sky-tiles`, `nws-sample`).
  - App and widget share data through a keychain access group (no App Groups, see Signing).
  - One PR per phase; Jake merges. TestFlight = manual `build.yml` run on the branch.
  - Logged hours live in the target's record (`UserLog.records`); a plan entry's `logs` are a mirror. Change hours
    only through `UserLog.saveLog/removeLog/setHours/updateRecord`. The pre-record file `userlog.json` is never written.
    A note on a whole night (Jake, 2026-12-26) is `UserLog.nightNotes`, changed only through `saveNightNote/removeNightNote`.
  - Moon rules (`MoonRules`, Settings) are Jake's limits per filter, not a sky model. Sky hours are worded "at most" or
    "the sky allows". Every plan is timed through `PlanNight`, which applies them; never call `planTracks` for a plan
    without `moonRules`.
  - A finish is a range worded "likely", only for an hour goal Jake set, and only near home (`TypicalWeather.reach`). The bundled
    record's hours are UTC. A night is laid out in one place, `RunSchedule.Stage.shoot`.
  - Tonight's plan comes from `TonightPick.publish`, which keeps the published pick; only a gain of an hour, an impossible pick or a
    change by hand replaces it. Alerts go out only for a changed pick, GO and NO-GO turning, or rain becoming
    likely (Jake asked for that one back), before dusk.
  - No hour estimates in the UI (Jake, 2026-12-17); the SNR model only ranks and picks a filter. Jake's own image
    data (integration results log) is record only and never feeds the model.
  - A forecast download starts a few hours after its model run. Read `ForecastCache.Entry.forecast` (joined with the hours
    kept from before) for anything about the night, `latest` only to show the download itself. An hour before the
    forecast starts is unknown, never cloudy (`NightVerdict.forecastFrom`).
  - "Tonight" moves on to the coming night when the dark window ends (`NightTimes.end(limit:)`, and `WidgetFeed.end` in the
    widgets), not at sunrise or midnight (Jake, 2026-12-25). Hours logged before noon go to the night before.
  - A new `PlannerSettings` field needs a line in `SettingsChange.fields` (what a change to it must redo); a test
    fails until it has one.
  - Colours are defined only in `Sources/App/Theme.swift` (accent = taps only; good, marginal, poor; warning; the
    three lines). No literal `.orange`, `.teal`, `.green` in a view. The app is dark only.
  - A screen draws no background of its own: every `List`, `Form` and message-only screen ends with
    `.appBackground()` (`Sources/App/AppBackground.swift`; the style is chosen in Settings, Appearance). The sky
    map's sheets keep `Theme.mapSheet`.
  - Widgets: a colour that means something needs an opacity for the one-colour Home Screen (`WidgetState.oneColor`).
  - Target pictures (`TargetImageModel`, release `targetimages-v1`): a changed picture means a new release tag, never a new file under
    the old one. A view that shows one must also look right without it (off, offline, no picture).
  - Charts use `Theme.Series`, `nightAxes(values:timeZone:)` (site time, stated explicitly) and `ChartKey` swatches
    from `Sources/App/ChartStyle.swift`; no sentence under a chart explaining its colours.
  - At most five tabs: with the bars on the side the phone's tab bar has five places (a sixth tab becomes a More
    button; the simulator does not show this). Settings is a sheet behind `SettingsToolbarItem`
    (`Sources/App/SideBar.swift`), the last toolbar item on each tab's first screen (Jake, 2026-12-21).
  - A footer is one line; a longer note goes behind an `InfoRow`. Animate only through `motion(_:value:)`
    (`Sources/App/Motion.swift`, nothing with Reduce Motion). A row that holds a `Stepper` outside a plain List row
    is at least 44 points tall (`PlanEntryRow.stepperRow`): on the phone the stepper is drawn taller than a one-line
    label's row.
  - TestFlight: a build that is not offered about 15 minutes after "Upload succeeded" was lost in Apple's
    processing (261.1, 2026-12-21); run the workflow again. A Mac job that waits too long for a runner fails with
    "not acquired by Runner"; run it again too.
  - UI: no letter-only labels; spell names out (Right ascension, hours, Hydrogen-alpha). Proper names stay (D1, D2,
    L-Quad, FRA400, RC6, J2000, JNow).

## Signing
Archive is ad-hoc signed (no registered devices needed); export re-signs for App Store via
cloud signing with the API key. This works as of 2026-12-05.

**No App Groups.** API-key cloud signing fails on the `com.apple.security.application-groups`
entitlement at export ("Authentication failed … bearer token", then "No profiles" for every ID), even
with the group created and assigned in the developer portal; the same app without it exports fine
(TargetPlanner runs 24–29, 2026-12-12). To share data between an app and its extension, use a keychain
access group: entitlement `keychain-access-groups: [$(DEVELOPMENT_TEAM).<prefix>.<App>.shared]` (CI
passes DEVELOPMENT_TEAM at archive time; unsigned simulator builds expand it to `.…`, so treat that as
unavailable). No portal setup needed. Works as of build 32.1.

Manual TestFlight runs work from any branch (`workflow_dispatch` with `ref` = the branch), so uploads
don't wait on merges to main.

## Signing fallback
If cloud signing fails ("Cloud signing permission error"), switch to fastlane match with a
private certs repo.
