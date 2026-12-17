# Duo-apps — notes for Claude

iPhone apps for **iPhone Duo**, written by Claude, built entirely in GitHub Actions
(no local Mac). Jake tests on-device via TestFlight.

**Phone-only project.** Jake works on this exclusively from his iPhone Duo. Everything learned must live
where the phone can reach it: this file (canonical) and the claude.ai project doc
`claude/duo-apps-pipeline.md` (summary). Update both at milestones. Never rely on his laptop.

## Layout
- `apps/<Name>/project.yml` — XcodeGen spec (the .xcodeproj is generated in CI, never committed)
- `apps/<Name>/Sources`, `Resources` (asset catalog incl. 1024 px AppIcon — required for upload)
- `apps/<Name>/ExportOptions.plist` — app-store-connect + upload
- `scripts/asc_prepare.py` — registers bundle ID(s), checks the App Store Connect app record exists.
  Optional `apps/<Name>/asc.json`: `bundleIdSuffixes` (e.g. `.Widgets` for an extension) and
  `capabilities` to enable on every ID.
- `scripts/sim_screenshot.sh` — iPhone Duo simulator screenshot when the runner's Xcode has one
- `.github/workflows/build.yml` — `plan` job picks the apps: every `apps/<Name>` folder the push/PR
  touched (all apps if `.github/workflows/` or `scripts/` changed; docs-only pushes build nothing);
  manual run builds the `app` input. Then a matrix `build` job per app on runner `xcode-27`:
  logic tests → unsigned simulator build → TestFlight upload on push to main / manual run.
- `apps/<Name>/LogicTests/` (optional) — `main.swift` + `sources.txt` (app files it needs). CI compiles
  them with `xcrun swiftc -swift-version 6` and runs them on the Mac; a failure blocks the upload but the
  simulator build still runs, so one run shows both. Keep pure logic free of UIKit so it can be tested here.
  Vision's `.accurate` text model fails on the CI runner ("nilError"); `.fast` works. Code paths
  must not depend on the accurate model being available.
- `apps/<Name>/PlannerCore/Package.swift` (optional) — a local Swift package; the logic-test step also
  runs `swift test` on it (Swift Testing works). Either kind of test failing blocks the upload.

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

## Apps
- **DuoStarter** — layout inspector (sizes/insets/size classes, change log). Reference for the hinge split.
- **CouponClip** (`io.github.acuriouscosmos.CouponClip`; App Store Connect name "CouponClipIt" because "CouponClip" was taken; started 2026-12-05) — photograph a receipt (VisionKit
  document camera, or Photos); each decoded barcode = one coupon; text above it (to the previous coupon,
  a dashed separator or a big gap) + digits/expiry below it are parsed into store, type, value, title,
  expiry (`CouponParser`). Barcodes are redrawn (EAN-13/UPC-A, EAN-8, ITF, Code 39 hand-encoded;
  Code 128, PDF417, QR via Core Image); other types (Aztec, Data Matrix, DataBar, UPC-E, GS1-128) show the
  barcode cropped from the photo. SwiftData, on-device only. Review sheet before saving; list grouped by
  store or type, Active vs Used & expired; register screen (white, full brightness, stays awake);
  edit, mark used, share as image, expiry reminders (local notifications, N days before at a set hour).
  Inner display: list and coupon split on the hinge (`HingeSplit`); compact: list pushes detail.
  Build settings: Swift 6 + default MainActor isolation + approachable concurrency; analyzer, parser and
  encoder types are `nonisolated`, analysis is `@concurrent`.
  Status 2026-12-05: logic tests pass (parser cases, Vision decodes every redrawn type, synthetic
  2-coupon receipt), simulator build clean; build 15.1 uploaded to TestFlight 2026-12-05. First real CVS receipt (3 coupons) read correctly
  apart from titles repeating the value and "$3 off $3"; fixed in 17.1, with those lines as logic tests. Not yet
  tested at a real register.
  CVS coupon barcodes (decoded from Jake's receipt, 2026-12-05): plain Code 128 (]C0), 30 digits =
  "41"/"42" + ExtraCare number + CPN# + value in cents; the 16 digits printed under the barcode are a
  different code. The app redraws the encoded data and shows the printed number (`printedNumber`,
  what a cashier keys in) under it; 18.1.
  CVS policy (cvs.com coupon policy, checked 2026-12-05): "We cannot scan coupon barcodes directly from a
  mobile device"; copied/scanned coupons are void. Coupons sent to the ExtraCare card apply automatically.
  So at CVS the app is an organizer + expiry reminder (bring the paper, or send to card in the CVS app);
  phone redemption may work at other stores (store policy varies). Register test at CVS cancelled.
  Local survey 2026-12-05: Stop & Shop, Walmart, BJ's, Shaw's refuse phone-displayed coupons; Walgreens
  only its own app; Target accepts its own mobile coupons; Aldi/Costco take no coupons.
  **SHELVED 2026-12-05** (Jake): stores won't take phone coupons, so the core use case doesn't hold.
  Kept as a working reference (receipt OCR + barcode decode/redraw, logic tests, hinge split). Last build 19.1.
  Idea if revived: per-store "how to redeem here" note + "bring the receipt" in expiry reminders.
- **TargetPlanner** (`io.github.acuriouscosmos.TargetPlanner` + `.Widgets`; App Store Connect name
  "Target Planner Astro"; started 2026-12-12) — deep-sky target planner: ranked targets for tonight, plan my
  night, go/no-go, dew/wind, integration-time estimate, widgets. Spec: Claude Doc
  https://claude.ai/artifact/8F8xkNYfwJAiDRgFuMMhoQ ; build plan https://claude.ai/artifact/DykLXFaehB1xQYw2q6SfVA .
  Phone-only, talks only to Astrospheric GetForecastData (API v2; key in Keychain), catalogs bundled, RA/Dec copy
  buttons for manual ASIAIR entry. All logic in `PlannerCore` (no UIKit). App and widget share data via a
  keychain access group (see Signing). One PR per phase; Jake merges.
  Status 2026-12-12: Phase 0 (shell, placeholder widget, shared-keychain round trip) build 32.1 verified on
  Jake's Duo: keychain found, read back matches, widget shows and follows the app's writes. HEASARC, USNO and Astrospheric hosts are blocked from the cloud sandbox, so the
  catalog build and USNO reference fetch run as GitHub Actions jobs.
  **Astrospheric v1 is retired** (found 2026-12-13: astrosphericpublicaccess.azurewebsites.net answers 403
  "Web App - Unavailable"). v2: POST https://v2-api-public.astrospheric.com/api/GetForecastData with
  `Variables` (Cloud, Transparency, Seeing, Temperature, DewPoint, Wind, WindDirection); docs
  https://www.astrospheric.com/DynamicContent/api_info_v2 . The live response is `HourlyForecast[]`
  ({UTCForecastHour, HourOffset, <Var>: {ActualValue, ValueColor}}, 82 hourly steps) with
  APICreditCostOfCall / APICreditsRemaining, which differs from the docs page (per-variable arrays); the decoder
  takes both, and the real response is the fixture `forecast/v2-real-2026-12-13.json`. Credits: 130 per fresh
  7-variable call, 15 cached repeat, 100,000/month. Seeing: higher is better (1–5), 0 = none under cloud
  (checked against the Astrospheric app). A 403 with an HTML body is the host, not the key: the app shows
  the body text (key redacted) to tell them apart.
  Status 2026-12-13: Phase 1 (PR 2) working on device, build 42.1: key entry, v2 forecast, credit guard,
  Tonight darkness times and hourly conditions.
  Phase 2 (PR 3, 2026-12-13): catalog `Resources/targets.sqlite` (15,017 rows) built locally by
  `tools/catalog/build_catalog.py` (needs astropy) from source tables the `catalog-sources` workflow commits
  (OpenNGC via raw.githubusercontent.com, HEASARC via W3Browse batch). LBN/vdB entries merge into NGC objects by
  catalog cross-reference first (big nebula centres differ by more than the match radius), then by position.
  Ranking: `NightContext` (5-min dark grid) → `NightTracks` (rig-independent per-target summaries, ~0.5 s for
  11,500 targets in a debug build on the Mac runner) → `Scorer` per rig (cheap, so a rig switch only re-scores).
  Settings are JSON in Application Support (`PlannerSettings`). Jake's toggle "Rank guessed brightness lower"
  (default on) halves C for targets whose brightness is a type default (confidence "default"); off = spec.
  swift-testing: an `#expect` comment must be a literal or interpolation ("\(x)"), not a String variable.
  Phase 3 (PR 4, 2026-12-13): `Verdict.evaluate` (PlannerCore/Verdict) classifies each 5-min dark step
  (worst of cloud/transparency/wind; steps past the forecast count as Bad), GO/MARGINAL by run length,
  best window = highest summed quality, dew from sunset to sunrise, wind over the dark window; thresholds
  are user-editable (`Thresholds` in settings). After every re-score `AppModel.publishTonight` writes
  `WidgetFeed` (key "feed.v1": verdict + top 3 per rig, hourly cloud, Moon curve) to the shared keychain,
  reloads widgets, re-schedules the daily notification for the next three nights the forecast reaches
  (time-interval triggers, ids "daily-verdict-N"), and after a fresh forecast before dusk posts a change
  alert when the level moves (last level per night+rig in UserDefaults). Background refresh: SwiftUI
  `.backgroundTask(.appRefresh("TargetPlanner.refresh"))`, requested ~90 min before the notification.
  Widget: one AppIntentConfiguration "Tonight" (rig: active/FRA400/RC6), six families, reads only the feed.
  Phase 4 (PR 5, 2026-12-13): `EstimateOptions` (frames kept, default 0.765, adjustable; measured SII; calibration
  factors) flows into Scorer/ranked. SII/Hα: user measurement → `SIILiterature` (7 sourced targets so far) →
  class default. Rows carry `cleanByFilter`. Calibration: geometric mean of actual/model per (rig, narrowband or
  broadband), applied at ≥3 entries; model hours use the site's moonless zenith sky. `Planner` (Planner.swift):
  fixed-order hand-off DP in O(entries × steps) with 10-min setup, 60-min blocks (30 usable minutes when
  re-timing), meridian-flip loss; `build` = beam search over orders → best + 2 alternatives with different first
  targets. Plans, calibration and manual hours live in `UserLog` JSON (Settings/userlog.json), not SwiftData.
  The feed carries the re-timed plan (`plan: [FeedBlock]`) for widgets and the notification.
  Phase 5 (PR 6, 2026-12-13): `Mosaic` (Imaging/Mosaic.swift): `MosaicSpec` rows × columns (columns along the
  long side), overlap (default 15%), angle = position angle of the long side (N through E). Panel offsets on the
  tangent plane at the mosaic centre, inverse gnomonic to RA/Dec (matches astropy TAN within 1″). `suggest` =
  smallest grid up to 9 panels, long side along or across the major axis. Mosaics are per rig
  (`settings.mosaicRigIDs`, default off): oversized targets on those rigs score on the mosaic fill and their hours
  are panels × the single-frame estimate. A mosaic is one `PlanEntry` (`mosaic`); panels share its block equally,
  western (smallest RA offset) first; `HourLog.panel` logs hours per panel. App: Settings, Rigs toggle; target page
  "Plan as mosaic" sheet (`MosaicViews.swift`); Plan tab `MosaicPanelsList`. PlannerCore helpers used by the app
  must be public (`AstroMath` is internal).
  Widget fix (2026-12-15, Jake on iOS 27.3): before local noon the app's "tonight" (`nightDay(0)`) is the night
  that just ended (kept so morning hour logging goes to last night), so a feed written in the morning was already
  over and every widget showed "Open Target Planner for tonight". `WidgetFeed.nextNights` now carries up to 2
  following nights the forecast reaches (verdict, top 3 per rig ranked from the best 300 candidates of tonight,
  plan timings); the widget uses `feed.night(at: entry.date)`, and the timeline runs to the last night's sunrise
  (30-min entries, capped at 36 h). Build 79.2.
  "Tonight" moves on at sunrise (Jake, 2026-12-15; build 83.1): `nightDay(0)` = the coming night once the Sun is up
  (sunrise of the night from yesterday's noon, cached per site); `logNight()` keeps the noon cutoff for hour logging
  (Plan tab says "Last night" between sunrise and noon). Before this, morning rankings were for the night just
  ended, which the forecast no longer covers, so clouds were ignored (cloud weight 1 where there's no forecast).
  The app rebuilds tracks on foreground/background refresh when the night has moved on (`tracksDay`).
  Mosaic reach (2026-12-15, build 86.1): the mosaic tag means major > the rig's long side (FRA400 4.8°: only 44
  catalog targets, mostly faint LBN/Sh2; RC6 1.4°: 430). With mosaics on for the active rig, every target page shows
  "Plan as mosaic" (fitting targets start at 1 × 2; over nine panels at 3 × 3); Targets filter menu has
  "Mosaic targets only".
  PR 7 (2026-12-16), three additions in one build:
  Clear-sky wording: `Verdict.clearSpells` (step clear when cloud ≤ goodCloud and transparency < 27; gaps ≤ 15 min
  bridged, spells < 30 min dropped; past the forecast = not clear) → `VerdictText.clear` ("Clear from 11 PM",
  "Clear all night", "No clear spells after dark"); shown on the verdict card, every widget family and the notification.
  Rain warning (Jake chose the National Weather Service, 2026-12-16): **api.weather.gov is the second allowed network
  host** (besides Astrospheric; US only, no key; User-Agent names the app). Astrospheric v2 has no precipitation
  variable. `NWSClient`/`NWSDecoder` (Forecast/Precipitation.swift): /points/lat,lon → forecastGridData →
  probabilityOfPrecipitation, quantitativePrecipitation, weather (ISO 8601 interval layers spread to hours).
  `Rain.alert`: first run of hours ≥ 30% between sunset and sunrise; "likely" at a peak ≥ 60%. Fetched at most hourly
  (AppModel `PrecipCache`, Forecast/nws.json; 404 = outside coverage). Fixtures from the `nws-sample` workflow
  (runs on pushes of that file to non-main branches, since the sandbox can't reach api.weather.gov).
  Plans kept until hours are reached (Jake, 2026-12-16): `Plan.keepUntilGoals` (new plans default on; older plans
  decode as nights), `PlanEntry.hourGoals` (filter raw value → hours wanted, mosaic = total over panels), `HourLog.filter`
  (nil = the entry's filter). Goals start at the model's hours to the entry's level for its filter, rounded up to 0.5
  (5 when unknown). Met entries drop from the night's timings (`DropReason.goalMet`, "Hours reached"); the plan is over
  when every entry is met. `filterTonight`: goal with the largest share left; Moon > 50% lit → narrowband first. Plan
  tab: "Keep until" picker, per-filter progress and steppers, "Filters and hours" sheet; mosaics log panels with a
  chosen filter.
  Also on PR 7 (Jake, 2026-12-16; build 97.1): dew warnings off by default (`Thresholds.dewWarnings`, Settings toggle;
  he always runs heaters). Widgets show the active plan with hours per filter (`FeedBlock.filterHours`,
  `PlanEntry.hoursByFilter`) instead of the top targets; nothing there without a plan. New filters `uvIRCut`
  ("UV/IR cut", broadband 300 nm at the L-Quad's efficiency, uncalibrated) and `irPass` ("IR pass", 807–1000 nm,
  no hour model: plans and logging only, Jake's choice 2026-12-16). `PlannerSettings.filtersInWheel`
  (default D1, D2, UV/IR cut, IR pass; L-Quad out) → `EstimateOptions.filters`: estimates and ranking use only
  those. `isNarrowband` = D1/D2 only; display order D1, D2, UV/IR cut, IR pass, L-Quad.
  Plan fixes (Jake, 2026-12-16; build 102.1): the hand-off DP puts no cost on idle zero-value steps and picks the
  earliest start on ties, so blocks could begin in cloud/rain. `Planner.trimmed` (applied to `build` results and
  `retime`) trims shown blocks to steps with usable ≥ `shownUsable` (0.5). `NightContext(precipitation:)` zeroes
  cloud weight where the NWS chance is ≥ 30% (plan contexts only; the ranking ignores rain). Plan scoring is
  filter-aware: `planTracks(for:filters:in:narrowbandMoonlight:)` counts `settings.narrowbandMoonlight` (default
  0.25, Settings, Integration estimates) of the Moon's sky flux for D1/D2 entries; other filters count all of it.
  Build 103.1 (2026-12-17): plans use only steps the verdict calls clear: `planTracks(clearCloud:)` =
  `thresholds.goodCloud` zeroes steps whose forecast cloud (`NightContext.cloudCover`) is above it, so a plan never
  starts before "Clear from …" (102.1 still allowed up to ~35% cloud).
  Build 105.2 (2026-12-17): plans can be deleted (`AppModel.deletePlan`): active plan via the Delete button beside
  Rename/Pause/Finish, others by swipe or long-press in "Other plans"; a confirmation dialog says the plan's logged
  hours go with it. (105.1 failed at export with an Apple "request timed out"; rerunning the job fixed it.)
  **Sky map** (planning doc https://claude.ai/artifact/8pbUypKQDpbdzNFUY9PWnU ; Jake's 8 decisions 2026-12-17 are in
  its Decisions table). Card 1: the app may fetch sky tiles on demand from survey servers (CDS, simg.de/GAVO) and cache
  them, so the network hosts are now Astrospheric, api.weather.gov and HiPS survey servers. Phases: 1 measured emission +
  SII (PR 8), then the Metal map, layers, framing images, mosaics on the map, dust.
  Phase 0/1 (PR 8, 2026-12-17): `tools/skydata` + `sky-data` workflow (pushes to non-main touching it, or manual).
  Sky data comes from NSNS DR0.2 (Northern Sky Narrowband Survey, Ziegenbalg; CC BY-NC-SA 4.0, personal use; mirror
  https://dc.g-vo.org/nsns/q/{halpha,oiii,sii,sn_*}/hips; FITS in rayleighs to order 6, noise maps to order 5,
  equatorial, covers dec ≳ −16°) and Finkbeiner 2003 Hα (LAMBDA copy; faun.rc.fas.harvard.edu fails TLS in CI).
  HiPS tile pixel order measured against Finkbeiner: swap x/y, flip y (`out/orientation.json`); NSNS/Finkbeiner median
  0.96. The sandbox can't reach the survey hosts; measurement runs in CI (`measure.py`, only ids missing from
  `tools/catalog/sources/emission-measured.csv`; `--all` re-measures). Per target: mean/median/p90 over the ellipse,
  ring background, S/N with noise floors (Hα 1 R, OIII/SII 0.5 R in quadrature). `build_catalog.py` `apply_survey`:
  NSNS S/N ≥ 3 → ha_R = mean, else 3σ upper limit (confidence "measured"); Finkbeiner only for targets ≥ 10′; PNe < 1′
  keep catalog values; OIII ratio from the survey only when Hα S/N ≥ 5 and OIII S/N ≥ 3. Survey columns
  (`survey_*`, `catalog_ha_R`) → `SurveyEmission`; SII order: user measurement → survey (`.survey`) → literature →
  class default. New sources: 112 uncatalogued NSNS Hα/OIII regions (`NSNS-<name>`, from
  github.com/stzie/simg.de-discoveries new2) and Green's 2024 SNR catalogue (310; MRAO snrs.data.html; CDS FTP
  and VizieR both failed from CI). Green-only remnants (id like G73.9+0.9, `Target.isRadioRemnant`) use their excess over the ring background, with 20% of the background counted as noise, since most sit on the plane's diffuse Hα; not separable = keep the 10 R guess (123 of them). Dobashi dark clouds
  deferred to the dust phase. App: target page "Brightness" section (survey details folded in; Jake, 2026-12-17).
  Calibration removed (Jake, 2026-12-17, after 112.1): no calibration log, no per-target measured SII; hour
  estimates come from the survey-measured brightness only (`EstimateOptions` = frames kept, mosaics, filters;
  `SIIRatio.resolve` = survey → literature → class). Older settings/userlog files still decode; those keys are dropped.
  Hour logging for plans and manual hours stay.
  **No hour estimates shown** (Jake, 2026-12-17, after 116.2: the numbers didn't match targets he knows, and tuning
  them would be overfitting). Removed from target pages, rows, reason lines, mosaic sheets, Settings (frames kept,
  faint-structure level) and plan goals (new filter goals start at 10 hours, `AppModel.defaultGoalHours`; plans without
  goals show hours logged only). The SNR model stays internal: it ranks brightness against tonight's sky and Moon
  (Scorer C from `cleanHours`, unfloored, on `Target.typicalHaR` = survey median, else mean × 0.95) and picks the
  suggested filter; spec reference rows still test it. Shown instead: `Target.lineIntensities` (Hα outline mean, OIII
  and SII from their ratios, each with source survey/published/estimate) on rows (`IntensityLine`) and the target
  page "Brightness" section with `Catalog.brightnessPercentile` ("Brighter in hydrogen-alpha than N% of the catalog's
  nebulae"); Targets sort by Hydrogen-alpha / Oxygen III / Sulfur II; reason lines say "Up 6.5 hours, best with D1"
  or "Faint for this sky: hydrogen-alpha 13 rayleighs (survey)".
  Integration results (Jake, 2026-12-17): `UserLog.results` [`IntegrationResult`: date, target, rig, filter, SNR dB
  from PixInsight, hours (starts at plan hours logged for that filter), note]. Record only; target page "Integration
  results" section, Settings, Planning, "Integration results" list with Share as CSV (`UserLog.resultsCSV`).
  UI rule (Jake, 2026-12-13): no letter-only labels; spell them out (Time/Framing/Brightness/Seeing, "hours",
  Right ascension/Declination, Supernova remnants). Proper names stay (D1, D2, L-Quad, FRA400, RC6, J2000, JNow).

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
