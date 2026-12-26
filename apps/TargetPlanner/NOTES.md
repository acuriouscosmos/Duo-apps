# TargetPlanner — build history and technical notes

Moved from CLAUDE.md on 2026-12-17 to keep that file short. Dated entries in order; **later entries supersede
earlier ones** (e.g. calibration and shown hour estimates were later removed). Current state and rules are in
CLAUDE.md; the sky map handoff is `SKYMAP.md`.

**TargetPlanner** (`io.github.acuriouscosmos.TargetPlanner` + `.Widgets`; App Store Connect name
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
One "Brightness" section (Jake, 2026-12-17; build 120): the separate "Survey brightness" section repeated the same
numbers, so `BrightnessSection` now holds the lines (with "under X rayleighs (survey)" where the survey looked but
didn't detect a line), the catalog percentile, outline coverage above 5 R, and the survey source notes in the
footer. The "Catalog estimate it replaces" row was dropped at Jake's request.

## 2026-12-18 — Audit packages 0 to 2 (PR 9; audit https://claude.ai/artifact/JqrFDZ4yfcVnSdR1D2vKHT)
Finding ids (B, D, F) are the audit's. Packages 3 and later and sky map Phase 2 are separate threads.
**Package 0, data safety.** B1: `SafeStore.load` reads settings.json / userlog.json strictly; on failure it copies
the file to Documents/Backups as `<name>-unreadable-<stamp>.json`, then decodes leniently (`Lossy`, the
`field/list/dict` helpers): one bad plan or field drops alone (`.partial`), an unreadable file gives defaults
(`.unreadable`). The app shows `StorageBanner` and writes no daily backup that session. A failed save is reported, not
silent. F10: Settings → Backup: Export (one JSON: format 1, settings, userLog) and Import (backup, or a raw
settings.json/userlog.json; a "before import" copy is written first). Daily copy "Target Planner daily <date>.json"
on app activation, newest 5 kept. Documents is visible in Files (UIFileSharingEnabled). Saved-file fixtures for builds
71, 97 and 120 (`Fixtures/saved`) must keep decoding: add a fixture whenever a saved type changes.
`PlanEntry.goal` stays (audit B21 suggested removing it): older builds would fail to read plans without it.
**Package 1, small fixes.** B2 mosaic panels numbered in shooting order; B3 an unknown angle follows the grid; the
camera angle is fixed at 90° (`Rig.cameraAngle`; Jake: no rotator yet), `Mosaic.suggest(canRotate:)` reserved for
a rotator switch. Framing preview was 90° off its own label (fixed: rotation = pa − angle + 90). B4 titles name the
night shown. B5 search includes hidden targets. B6/B7 survey upper limits cap SII/OIII estimates and read "under X".
B8 one `BrightnessIndex` per catalog. B12 forecast cache keyed by site. B13 the plan builder ranks the night being
planned. B14 nautical twilight when that is the limit. B15 hourly forecast grouped by day, wind in mph. B18 targets
whose Hα is only an upper limit rank lower (same switch as guessed brightness). B19 Moon per night in the widget feed.
B20/B21 smaller items (wording, chart time zone, 300 ms publish debounce, `RunGeneration`). Tests: AuditFixTests.
**Package 2, catalog data pass.** The catalog is rebuilt only by the sky-data workflow: build → `fit_outlines.py`
→ build → `measure.py` (re-measures rows whose outline changed; `--baseline-db` gives older rows their outline) →
build → `review.py` (REVIEW.md + review.csv against the catalog from before the run; Jake reads ~30 named rows
before merging). B9 merges keep one entry's whole outline (`takes_extent`: the larger Sharpless/Green/Abell size;
LBN only within 3× the primary's own size; a circle doesn't replace an elongated outline within 2.5× of it; a PN
keeps its own size); another entry's minor axis or angle never fills a gap. B16 inverted axes swap (angle + 90).
B10 vdB-alias emission rows ≤ 30′: Hα under 30% above the ring → reflection (no lines); otherwise `continuum` = 1
with a broadband sb_v shown as "Reflected starlight" (display only). The Iris stays line + continuum: its outline is
about 5× its ring in Hα, so the data can't call it pure reflection. D1 `outline-fits.csv`: moments of the connected Hα
region overlapping the catalog outline, quality good/poor; a good fit's angle is used only for an elongated target
the catalogs left without one (`pa_source` "survey fit"); sizes stay the catalogs'. D2 ring background, Hα 90th
percentile, OIII/SII medians stored. D3 MEASURE.md adds the background-subtracted SII ratio beside the literature.
D6 `sources/common-names.csv` (150 names; the curated name leads; placeholders like "Supernova remnant" give way).
D7 `sources/supplementary-targets.csv`: Ou 4, HFG 1, Jones-Emberson 1 (Abell 85 is Green's G116.9+0.2, named).
sii_ratio is left empty in the catalog (B21): the app resolves SII itself.

## 2026-12-18 — Audit packages 3 and 4 (PR 10; audit https://claude.ai/artifact/JqrFDZ4yfcVnSdR1D2vKHT)
**Package 3, brightness presentation** (Core `Imaging/BrightnessPresentation.swift`; display only, nothing feeds
ranking). F5 `Target.lineSummary` ("Hydrogen-alpha strong, oxygen 4% of it, sulfur 26%"; under/about marks limits and
estimates). Hα words by outline mean: strong ≥ 200 R, moderate ≥ 50, faint ≥ 15, very faint below (near the
quartiles of the 1,000 survey-measured targets: 18.7, 53.2, 117.7 R). Tags `LineTag`: oxygen-rich [OIII]/Hα ≥ 0.25
(top fifth of 578 survey ratios), sulfur-rich [SII]/Hα ≥ 0.35 (top tenth of 830); only measured or published ratios
tag (a class default would tag every remnant). Targets list: menu filters for the tags and a minimum measured Hα.
B11: "Suggested filter" gone from the target page, rows, the reason line ("Up X hours in a good window") and the
widget's top targets; the model's filter still ranks and is still the default filter when adding to a plan.
F6 `lineStatistics`: outline mean, above surroundings (mean − ring median), typical (median), bright parts (Hα 90th
percentile) for survey-measured targets; radio remnants show no "above" (their values already are). D8
`BrightnessIndex`: one sorted list per line, only measured or published values (type defaults and limits out, also in
the whole-catalog index); the target page uses `BrightnessIndex(targets:rig:)` = targets that frame on the active rig
(`Rig.frames`, the list's too-small/too-large rule), cached per rig in AppModel. F7 `BrightnessLadder`: 14 line
references (M42 … HFG1, 9–1,955 R) or 6 galaxies by μV, plus every target with a logged result, brightest first;
references with only a limit or estimate are left out. Target page: "Between X and Y" + a Brightness ladder page.
Rows still mark values by words (plain = measured/published, "under", "about"); the page labels each kind.
**Package 4, tonight in time** (Core `Planner/TonightInTime.swift`, Plan.swift). F1 "From now" (AppModel.fromNow, not
saved, off at launch; toggles on Tonight, Targets menu and Plan): `NightTracks(context:targets:from:)` sums only steps
starting at or after now (`NightContext.stepIndex`); a target with nothing left is hidden as `.notUpRestOfNight`;
re-ranks every 10 minutes while on. `Plan.timings(…, from:)`: blocks that ended by now stay with their whole-night times
as `past` (grey); the rest are re-timed on tracks sliced from now (`PlanTrack.sliced`), so blocks start at or after
now. The plan builder and hand-built preview use the rest of the night too. After dawn everything not past is
dropped. F3 `WidgetFeed.outlook`: tonight + the next two nights from the feed (level, clear spell, good hours, rain,
Moon). F4 `MoonNight`: rise/set sunset→sunrise (upper limb, 10-minute scan + bisection) and moonless dark stretches
from the context's Moon altitude. F8 `EntryTiming`: start/end altitude, meridian flip time (block spans transit,
whether or not the 10 minutes are charged), `HorizonWindow` (clears/leaves the profile, from `PlanTrack.up`);
`TonightPlan.tomorrow` (forecast night 1, else astronomy only); timeline draws each target's altitude in its colour and
a line at now. Tests: AuditPackage3and4Tests.

## 2026-12-18 — Sky map Phase A: tile data (framework https://claude.ai/artifact/QGoW2L3XF1AaTYF27zSM8B)
Started from the Fable 5.2 framework (phases A–G replace the plan's Phase 2–4; handoff now `SKYMAP.md`). Its size
finding stands: the plan's "~400 MB to order 5" is ~5.0 GB lossless (measured: lossless PNG of the stacked
three-line tile averages 468 KB over 61 tiles; coverage to order 5 is 10,728 tiles: 12/36/136/528/2,016/8,000).
**Encoding test** (`tools/skymap/out/ENCODING.md`, sky-tiles run 50223400390): the framework's noise test (codec error
< ½ the survey's own noise per tile and line) is met by no lossy level at any useful size; even JPEG 97 / AVIF 94 /
JPEG XL 0.3 (280–360 KB a tile) pass only half the tile-lines. NSNS tiles are noise-dominated at orders 5–6, and
coding noise faithfully costs about 1 bit a pixel (≈100 KB a tile) before any structure, so the test and the 60 KB
target cannot both hold. ImageIO on the Mac runner: JPEG 4.7 ms a tile (exact within 1 code), PNG 14 ms, AVIF 121 ms,
JPEG XL 94 ms, so only JPEG meets the 10 ms rule. Chosen by rule (fast decode, best quality within ~700 MB to order 5):
greyscale JPEG quality 45, 58 KB a tile, ~653 MB to order 5 (~162 MB to order 4). By eye (sheets and 3× zooms): the
Veil's filaments, Sh2-240 and the Squid's [OIII] survive at every ~50–60 KB setting; what changes is the noise
texture (JPEG shows 8×8 blocks in empty sky under a hard stretch at 3×; AVIF is smoother). Jake was asked to pick.
Other facts: survey PNG tiles = FITS tile flipped vertically, so packs are stored that way and one orientation
(swap axes, no flips, in hips.tile_rc terms) serves packs and order-6 PNG tiles. ohs8 is NOT the three single-line
8-bit tiles (0 of 61 equal), so order 6 costs three requests a tile. Clipping at the curve's floor: [SII] 2.9 % of
pixels, [OIII] 0.5 %, hydrogen-alpha 0 % (noise below −0.6 R; a small upward bias in the faintest [SII]).
**Packs**: `build_packs.py` encodes several codec levels from one crawl (JPEG 45 main, JPEG 80 and AVIF 50 as
variants) so Jake's choice needs no second crawl of GAVO; order 5 sits in its own file per region so decision 2
(order 4 first) is a manifest flag, not a rebuild.
**Bundled files and fixtures** (made in the sandbox): 83,479 HYG stars to magnitude 9 (the framework's "~120,000"
was HYG's whole table), 1.0 MB; d3-celestial lines (149 polylines) and bounds (88 rings). Fixtures: healpy agrees
with astropy-healpix on all 500 points at orders 0/3/6/15 (exact face-edge ties removed: libraries break them
differently); astropy TAN matches `Mosaic.deproject` to 1e-10°.
Also: `build.yml` now builds every app only when `build.yml` or `scripts/` change (other workflows build nothing).
Scripts live in `tools/skymap/` (not `tools/skydata/`) because sky-data.yml's push filter is `tools/skydata/*.py`.
**Built and published** (sky-tiles runs 50225723869 build, 50278705637 publish; release `skytiles-nsns-dr0.2-v1`,
https://github.com/acuriouscosmos/Duo-apps/releases/tag/skytiles-nsns-dr0.2-v1): Jake picked JPEG 45 (card). Real
sizes run above the 61-tile sample: order 5 averages 77 KB a tile (sample 63), orders 3–4 68 KB, base 30 KB. Packs
to order 5: 780 MB (8,000 order-5 tiles = 605 MB); to order 4: 175 MB (base 7.3 MB + 168 MB). 780 MB is over the
~700 MB budget, so by Jake's decision 2 the manifest sets `first_download_to_order: 4` and order 5 comes by region
(`region-NN-o5.sqlite`, 36 files). Flipping to order 5 first is only that manifest flag (re-run publish with
`budget_mb=800`), no rebuild. The build took 6 h (GAVO gives ~0.3 MB/s a connection; 36 shards, six at a time).
Verified from the sandbox: base.sqlite and region-00-o5.sqlite download from the release and match the manifest's
SHA-256; all 12 order-0 tiles decode with data (south filled from Finkbeiner).

## 2026-12-18 — Sky map Phase B: map foundation (framework https://claude.ai/artifact/QGoW2L3XF1AaTYF27zSM8B)
Built from SKYMAP.md and the framework's Phase B row; what exists is listed in SKYMAP.md "Phase B".
**Checked before any Swift**: a Python prototype of the HEALPix maths (continuous face position → vector via the
HEALPix projection plane; healpy's ang2pix) matched every fixture (0 wrong pixels, 0.004″ on corners and meshes) and
agreed with itself forward and backward on 3,000 random tile points; rendering the published base pack with it put the
North America Nebula at the centre of a 20h 59m +44° view, the gamma Cygni region lower right, Barnard's Loop and the
Lambda Orionis ring where they belong. `tiles.json` was regenerated with the pack orientation (it had `null` from
before the probe); the HEALPix, tangent and frames fixtures came out byte-identical.
**Choices**: the map state is its own file (`skymap.json`) because any PlannerSettings change re-scores the target
list; the live camera is a separate observed property so a pan does not re-render views that read switches.
Textures are r8 2D arrays (a slice per line) rather than one RGBA texture: no CPU interleave and no bleeding between
the stacked bands. Order 1 is the coarsest order drawn (an order-0 tile is 58° wide for one 16 × 16 mesh). The pan
solve is a rotation step then Newton on the centre; with the pole on screen north-up cannot always keep the grabbed
point exactly (tests leave those views out of the bound but require a usable camera). Display stretch for HOO tuned
on the base pack (SKYMAP.md). The base pack opens with every other verified file, so region packs from Phase C draw
without further wiring.
**Local Swift toolchain** (new this phase): the sandbox can't reach download.swift.org, but Docker Hub can be read
with curl: token from `auth.docker.io/token?service=registry.docker.io&scope=repository:library/swift:pull`,
manifest `registry-1.docker.io/v2/library/swift/manifests/6.1-noble` (pick the amd64 digest), then the biggest layer
blob (~900 MB, the toolchain) extracted to /tmp/swiftroot gives a working `swift` 6.1.3. A scratch package that
symlinks PlannerCore's sources and tests (plus a SQLite3 modulemap, a small CryptoKit SHA256 stand-in, and
`import FoundationNetworking` copies of the two forecast files) ran 128 PlannerCore tests; it caught three Swift 6
errors and a pan-solver bug before the first CI run. ImageIO, UIKit and Metal still need the Mac runner.
**CI** (runs 140–142 on the branch): 194 PlannerCore tests pass on the Mac runner (the ImageIO decode of a published
tile included). Xcode 27 on the runner has no Metal compiler until `xcodebuild -downloadComponent MetalToolchain`;
build.yml now fetches it for any app with a `.metal` file. Artifacts can't be downloaded from the sandbox (the blob
host is blocked), so `sim_screenshot.sh` also prints each scene as a 640 px JPEG in base64 (`SHOT <file> <line>`
lines; join and decode from the job log). In the Duo simulator the app runs on the outer display (display 1); the
inner display stays blank. Run 142's scenes looked right: whole sky with the Cygnus Milky Way, the North America
Nebula centred at 20h 59m +44° 18′ with the Pelican to its right and no seams under the order-2 tile borders, Orion
with the Lambda Orionis ring above, Barnard's Loop and the Rosette to the east (left). Copies in the project files,
`sky-map/phase-b/`.
**Horizon mode on the same PR** (Jake on build 144, 2026-12-18: "change to alt az, much easier for me to control",
plus meridian, cardinal points, toggleable equatorial and alt-az grids, ground/horizon line). Horizon (zenith up) is
the default and equatorial (north up) a View switch in Layers; this pulls part of framework Phase G forward (no
decision needed: the framework already says "north, or the zenith, stays up"). The camera keeps its centre in its own
frame (azimuth/altitude or J2000), so the pan solve is unchanged apart from doing the rotation step in that frame;
azimuth enters the basis negated so growing azimuth is to the right. Map time follows the framework rule (now from
sunset to sunrise, else the middle of tonight's dark window) and refreshes every 30 s, so at night the sky drifts
under a fixed azimuth/altitude like a planetarium. Lines are one full-screen fragment pass (angular distance per
pixel ÷ the stereographic angle per pixel, (1 + z)/(2k)); your 36-point horizon profile goes to the shader as 360
per-degree altitudes. Ground is geometric (no refraction). Fine azimuth and right ascension lines stop 10° from the
zenith/pole; 15° multiples continue. Tests: horizon frame vs HorizonMath with precession (< 0.4″), zenith up and
azimuth right, mode switch keeps the centre, horizon pan bound, map time, grid steps, compass words.

## 2026-12-18 — Sky map Phase C: detail and layers (PR 14; framework row C)
Built from SKYMAP.md "Phase C" on top of PR 13; what exists is listed in SKYMAP.md "Phase C".
**Choices**: the region holding the view centre downloads first, then the rest by angle from the view (an order-1
pixel's centre can be nearer a neighbour's, so "nearest centre" alone put the wrong region first). Order-6 survey
tiles are remapped on the CPU (256-entry table per line: survey code → rayleighs from Phase A's lookup table → pack
code), so the shader and the texture format stay the same for packs and survey tiles; survey code 0 is treated as
faint data, since the table was measured on finite pixels and code 0 holds most of the faint hydrogen-alpha. Each
tile draws from the deepest pack on the phone for its own region, so a mixed view (one region at order 5, the next at
order 2) is sharp where it can be. Brightness: gain 4^(2b−1) (¼ to 4), white and softening ÷ gain, black ÷ √gain.
Palette for pairs with sulfur (not in the framework): sulfur red plus hydrogen-alpha green, or oxygen green-blue.
"Download the finest detail everywhere" (order 5, 634 MB more) is in Storage for dark sites without a signal; the
default stays order 5 by region (decision 2). Deleting detail sets the choice back to "declined" so it does not
re-download. Pack downloads follow NWPathMonitor (Wi-Fi = not expensive) and set allowsCellularAccess per request.
**Local tests**: the Swift 6.1 toolchain recipe from Phase B works; the scratch package needs Security-free sources
(skip APIKeyStore, SharedFeedStore) and only the sky test files. 43 sky tests pass there (the star file test fails
only because of the scratch path).
**CI** (run 151 on PR 14): 209 PlannerCore tests pass on the Mac runner; the simulator build succeeds with no new
warnings. Scenes: the North America Nebula from the downloaded region pack at order 4 (10° field) with tile numbers,
the same area in SHO at 6°, the eastern Veil at 2° in HOO and oxygen alone; the detail card shows the remaining
size. Copies in the project files, `sky-map/phase-c/`.
Run 153 (TestFlight 153.2; attempt 1 got no Mac runner): `veil-diag` shows order 6 with 23 of 23 tiles from the
survey in the simulator, so the GAVO fetch, PNG decode and lookup-table remap work end to end.

## 2026-12-18 — Sky map Phase D: targets on the map (PR 15; framework row D)
Built from SKYMAP.md "Phase D" and the framework's "Interaction model"; what exists is listed in SKYMAP.md "Phase D".
**Choices**: the overlay is a SwiftUI Canvas over the Metal view (as the compass labels), built per frame by
`MapOverlay.build` from plain values; the tap rebuilds the same frame from the same call, so what is drawn is what
can be tapped. Measured on the sandbox (release, Linux x86): 2 ms a frame with All on the real catalog at 10–20°
fields, 94 outlines, 60 names. "Centre marker" in the tap rule is read as the small circle drawn for targets under
12 points across (big outlines have no marker; their names are labels). Big outlines (over 120 points, or running
off screen) carry their name inside at the centre. Star names come after selected, planned and ranked names but
before the rest of All, so the bright stars stay named in a crowded field. Below the horizon hides while the ground
is on (the selection stays). A new selection that the hinge split or the outer display's card sheet would hide is
re-centred at the same zoom. Map labels use the common name when there is one. The card copies right ascension and
declination separately (J2000 or JNow), in the target page's format. Favourites don't exist in the app, so
"always drawn" is the selection and the active plan.
**Local tests**: Swift 6.1 scratch package (Phase B recipe; Phase C note on skipped files): 56 sky and overlay tests
pass. The resource tests read `Resources/Sky` four levels above the test file, so the scratch package needs
`/tmp/Resources` linked to the repo's Resources folder.
**CI** (run 155 attempt 2 on PR 15; attempt 1 got no Mac runner): 228 PlannerCore tests pass on the Mac runner; the
simulator build has no warnings in the new files. Scenes showed the notification prompt over the map and a card that
read "Target not found" because it was drawn before the catalog loaded (the target lookup isn't observed); scenes now
skip the prompt, the card waits for the catalog, and `nan-select` draws the North America Nebula alone to check its
outline. All at 12° in Cygnus is busy with Lynds bright nebula circles (dashed: no catalog angle); Tonight's best is
the default.
Run 156 (TestFlight 156.1): the scenes line up. The North America Nebula's outline (catalog 120′ × 30′, survey-fit
angle 168°) sits on the nebula, though thinner than it looks; the Eastern Veil's ellipse lies along its filament;
in Orion the Horsehead region's ellipse runs down IC 434 beside Alnitak and the Orion Nebula's sits on M42, with the
belt stars named. Copies in the project files, `sky-map/phase-d/`. After it: labels use the catalog name where the
common name is a shared description ("Supernova remnant", "Uncatalogued … region": 393 rows), named targets are
labelled before larger unnamed ones in the same tier (the Pelican lost its label to Lynds circles in Cygnus), and
constellations are spelled out (`Constellation.name`, 88 IAU names plus Se1/Se2 for Serpens Caput and Cauda) on the
card and the target page.

## 2026-12-18 — Sky map Phase E: photo and dust (PR 16; framework row E)
Built from SKYMAP.md "Phase E" and the framework's "On-demand layers" and "Passes"; what exists is listed in SKYMAP.md
"Phase E".
**Choices**: the photo draws opaque at its opacity, dust goes over it as a premultiplied brown glow, and emission now
uses a max (lighten) blend instead of overwriting: an empty emission pixel leaves the photo, and a hairline drawn twice
on a face boundary does not brighten (an additive blend would). Dust is the Planck colour tile's brightness through
its own stretch (black 0.06, white 0.75, gamma 0.7; `ImageDisplay`), tinted brown so it reads apart from
hydrogen-alpha red and oxygen; Planck's own colours were not used. Dust orders 1–2 only (256-pixel tiles; the 5′ beam
is sampled at order 2) and the whole sky (240 tiles, a few MB) is fetched into the cache the first time dust is
switched on. Tiles are chosen in each survey's own frame (`TileSelector.visible(toLayer:)`) and meshes carried to
J2000, so the galactic Planck grid needs no shader change. Pan-STARRS tiles wholly south of −30° are never asked for.
Hosts: alasky.cds.unistra.fr, then alaskybis. Lynds outlines show only while the photo or dust is on (switch in the
section, on by default; the Phase D "All" kinds are unchanged), drawn in dust brown; LDN rows have no angle, so they
are dashed circles. Dobashi was not attempted (framework: only if a source is reachable from CI).
**Local tests**: Swift 6.1 scratch package (Phase B recipe) also needs `CatalogTests.swift` linked (its
`BundledCatalog` helper is used by MapOverlayTests): 65 sky tests pass.
**CI** (run 159 on PR 16): 238 PlannerCore tests pass on the Mac runner; the simulator build has no new warnings.
Scenes: M31 at 2.2° in DSS2 and Pan-STARRS (major axis north-east to south-west, M110 north-west, M32 south: not
mirrored, so the HiPS JPEG orientation is the packs' one), the Polaris Flare as brown cirrus around the pole, Taurus
in DSS2 with Lynds circles, then with dust (LDN 1495 and 1521 sit on dust filaments), Orion in DSS2 under HOO (M42 and
IC 434 on the photo's nebulae). Copies in the project files, `sky-map/phase-e/`.
**Dust detail** (Jake on build 160.1, 2026-12-19: "a bit splotchy and lacking detail"): Planck was capped at order 2
(3.4′ pixels under a ~5′ beam); now orders 1–3 (1.7′), with orders 1–2 still prefetched. A temporary CI probe of every
dust HiPS on the CDS MocServer (AKARI FIS, IRIS, WISE W3/W4, Planck R2/R3, SFD) found nothing sharper over the whole
sky than AKARI FIS (about 1′; `CDS/P/AKARI/FIS/Color`, equatorial, order 5, 512-pixel JPEG): finer filaments in dense
clouds, but grainy in faint cirrus (Polaris Flare) and with scan stripes. IRIS (4.3′) is no better than Planck; WISE
12 µm is dominated by artefacts. Layers now has a Dust survey picker (Planck default, AKARI) with a stretch each
(`ImageDisplay.stretch`); Planck's white point went from 0.75 to 1 (the Cassiopeia plane went flat) and gamma to 0.6.
The real limit: at 2.3° a field holds only about 28 Planck beams, or 140 AKARI ones. Scenes `cas-dust`, `cas-akari`,
`polaris-narrow`, `taurus-akari` (run 162).
**NSNS true colour** (Jake, 2026-12-19, as another photo layer): a temporary CI probe of the MocServer and simg.de
found DR0.2 `rgb8` ("RGB continuum": red, green and blue continuum with the stars partly subtracted, 8-bit colour
PNG, order 5, 65% of the sky), served by simg.de only (GAVO has the line tiles and `ohs8`, not this). DR0.1 called
it `tc8`, "True-color". The survey's other colour sets are false colour (`hbr8`: hydrogen-alpha red, blue continuum
green, red continuum blue; `ohs8`: oxygen, hydrogen-alpha, sulfur). Added as Photo "NSNS true colour"
(`ImageSurvey.nsnsColour`, layer `nsnsColour`, `ext` png, south limit −21°); colour tiles now decode onto black so
transparent PNG pixels stay dark. Scene `nsns-colour`.


## 2026-12-19 — Audit packages 5 and 6 (PR 17; audit https://claude.ai/artifact/JqrFDZ4yfcVnSdR1D2vKHT)
**Package 5, logging (F9).** `HourLog` gains optional `subs` and `subSeconds` (hours stays the total; fixture
`saved/userlog-pkg5.json`). `PlanEntry`: `logsByNight`, `conflict(for:replacing:)`, `replaceLog(_:with:)` (one log
per night, panel and filter; saving onto a taken slot replaces it, the editor warns first), `removeLog`,
`panelTotals(panels:)`. App `HourLogViews.swift`: "Hours log" sheet from each plan entry (totals per filter and per
panel, nights newest first, tap to correct, swipe to delete, add any earlier night) and the editor (night, filter,
panel, hours or subs × seconds, seconds default to the rig's sub length). The quick steppers on the plan row are
unchanged (they still log to `logNight()`). Morning reminder: `LogReminder` (Core) — a publish stores a record per
night when the active plan has a block and the forecast verdict for the plan's rig is GO or MARGINAL (UserDefaults
`logReminder.records`, a week kept); notification `log-reminder-<date>` at 9 AM the next morning unless hours are
logged for that night; Plan tab banner (`LogReminderBanner`) for the night before `nightDay(0)` with "Nothing
captured" to dismiss. Setting `logReminderOn` (default on; fixture `saved/settings-pkg5.json`); the notification
also needs verdict notifications on. Tests: LoggingTests.
**Package 6, season view (F2).** Core `Planner/Season.swift`. `SeasonSky(site:limit:firstNight:nights:moon:)`: per
night, local noon + 144 ten-minute steps sampled at their middles; dark = Sun's geometric altitude below the limit;
Moon up = topocentric + refraction above 0. `Season`: per night dark hours, hours above the horizon profile
(refracted, like `NightTracks`, but unweighted), moonless hours; in season = 2 hours or more; status all year /
never / in season (ends) / later (starts, ends); best weeks = up to two 7-night runs with the most moonless hours in
the current or next season, starts ≥ 14 nights apart. `SeasonSky.seasonEnd(ra:dec:within:)` checks both ends and
halves (assumes one crossing in a month) for the list tag. Speed (debug, Linux): sky 0.14 s for a year, one target
4 ms. App: `AppModel+Season` caches one year's sky per site, horizon, darkness limit and tonight; `SeasonViews.swift`
target page section; list tag "Season ends …" within 30 nights of the night shown and sort "Season ending".
Fixture `Fixtures/astropy-season.json` (astropy 8.0.3, `tools/season/season_fixture.py`; 365 nights from
2026-12-20, East Providence, flat 30°; Sh2-240 ends 1 April, M42 7 March, M31 10 February, NGC 6888 out of season,
NGC 2276 all year). Scenes `season-spaghetti`, `season-crescent`, `season-polar` (`-seasonScene <id>` opens the
section alone in a sheet). Tests: SeasonTests.
**Short runs smoothed** (after CI run 170's screenshot read NGC 6888 "Back from 29 Mar until 30 Mar"): a morning
target can sit at two hours for a night or two, so in-season and out-of-season runs shorter than 7 nights between
longer ones are flipped (`Season.smoothedInSeason`; runs touching either end of the span stay). Best weeks are a
green band under the bars. **CI**: run 172, 256 PlannerCore tests pass, simulator build adds no warnings; scenes
checked (Sh2-240 ends Thu 1 Apr; NGC 6888 back from 31 Mar until 14 Dec; NGC 2276 all year). TestFlight build
173.1 uploaded 2026-12-19.
**Local tests**: Swift 6.1 scratch package (Phase B recipe; all layers of the `swift:6.1-noble` image extracted to
/tmp/swiftroot) with FoundationNetworking copies of Precipitation, ForecastClient and ForecastTests (APIKeyStore
suite cut), a TilePack copy with a SHA256 stand-in, and a SQLite3 system-library target: 151 tests pass (10 catalog-
file tests fail only on the scratch path).

## 2026-12-19 — Audit packages 7 and 8 (PR 18; audit https://claude.ai/artifact/JqrFDZ4yfcVnSdR1D2vKHT)
**Package 7, planner and mosaics.** F14: `Rig` gains `rotationDeg` (ASIAIR rotation, default 90; see below) and `canRotate` (default off), both
decoded with `decodeIfPresent` (explicit decoder; old fields stay required). `Rig.cameraAngle` is the angle in 0..<180;
`Rig.copy(named:existing:)` adds a second configuration (id = unique name, never changes); built-in rigs can't be
deleted. App: `RigEditor` (Settings → Rigs → a rig). `Mosaic.suggest(canRotate: nil)` follows the rig's switch; the
framing preview and mosaic editor show an angle slider only with the switch on (a saved grid at another angle is turned
to the camera in the editor). B17: `Mosaic.frameCorners` (each panel's frame at the camera angle against local north at
its own centre, on the mosaic centre's tangent plane), `frameTurn`, `overlapCheck` (smallest overlap between neighbours
along the grid axes; short when under half the nominal), `overlapNeeded` (whole percent up to 50). FRA400 side by side:
7.1° turn at Dec 60, 15.3° at 75. F13: `PlanWeight` — rank = quality (score / 100 / T^0.35, i.e. without time) over
the best candidate, floor 0.25; hours left = 0.5 + 0.5 × share (`PlanEntry.shareLeft`); `PlanTrack.weighted` scales
value only (drop decisions use usable time). Builder: rank × hours left (`AppModel.hoursLeftShares`, plans not
finished); kept plans (`Plan.wholeNightTimings`): hours left only. Settings `setupMinutes`, `flipMinutes` (10 each,
5-minute steps) → `PlannerSettings.plannerConfig`; `minimumPanelHours` (2). `Mosaic.panelsTonight`: one or two panels
with the fewest hours (`PlanEntry.panelHours(filter:)`, tonight's filter when the entry has goals; ties western first),
as many as the block holds at the minimum; `Mosaic.schedule` splits the block between those only. Plan row says
"Tonight: panels 2 and 5", other panels "not tonight"; widget/notification block names carry the panels.
Fixture `saved/settings-pkg7.json`. Tests: AuditPackage7Tests.
**Package 8, sky conditions.** F11: `NWSDecoder` also reads skyCover, windSpeed, windGust (km/h → m/s) and fog from the
weather layer (`fogWords`: "patchy fog", "fog likely"); `PrecipForecast.Hour` optional fields. `Verdict.evaluate`:
`agreement` (`ForecastAgreement`: hours in the dark window with both values, clear = cloud ≤ Fair threshold, agree when
≥ 75% match; never changes the level), `fog` (`Fog.alert`, first run sunset → sunrise), gusts (`Gusts.strongest`) added
to the wind alert; gusts at the rig's no-go speed with calm sustained wind make a caution. Notification body adds fog
and "Forecasts disagree". Fixture `nws/grid-sky.json` (nws-sample workflow now also writes it; grid.json unchanged).
F12: `VerdictSnapshot` (level, best window, rain level/kind) stored per night and rig (UserDefaults
`verdict.<date>.<rig>.snapshot`; falls back to the old level key); `ChangeAlert.changes`: whole-level move, window start
or end moved ≥ 2 h, rain became likely. F16: `MoonLines.factor(nm:)` = 0.87 (550/λ)^4 + 0.13 (550/λ)^1.3 (Rayleigh share
from K&S at 60°; solar photon flux taken flat): oxygen 1.41, Hα 0.53, sulfur 0.49 of V. `SNRModel.hours(moonSkyMu:)`
splits the narrowband sky into light pollution (as before) and moonlight per band; Scorer passes
`TrackSummary.moonMu(moonScale:)`; plan tracks scale the Moon by setting × `SNRModel.moonFactor(filter, signal)`
(bands weighted by the target's line signal). At 100% D1 no longer equals broadband (NarrowbandMoonTests updated).
Tonight: "Through D1 and D2: oxygen hit hard, …" (`NightContext.moonLineEffect`: reference point 60° from the Moon,
50° up; under 15% of the light-polluted sky mild, under 60% moderate, else hit hard). Tests: AuditPackage8Tests.
Scenes: `mosaic-lbn522`, `mosaic-polar` (-mosaicScene), `rig-editor` (-rigScene), `verdict-sample` (-verdictScene).
**ASIAIR plan import** (Jake, 2026-12-19, answers the audit's open question): the ASIAIR app's Plan → Import box takes
pasted text, J2000, in its Share format `Name,RA,DEC,Angle` / `M 42|M 42,05h 35m 26s,-05° 19′ 26″` (two names joined by
a pipe, whole seconds, ASCII minus; Jake's rows leave Angle out, so ours do too; the box recommends ≥15% mosaic
overlap). `ASIAIRPlan` (Core) writes it; "Copy plan for the ASIAIR" on each plan (mosaics as one row per panel,
"<name> panel N" in shooting order) and "Copy panels for the ASIAIR" in the mosaic editor. Not yet tried on the ASIAIR.
**Local tests**: Swift 6.1 scratch package (`/tmp/mkscratch.sh` pattern: symlinks; skips APIKeyStore, SharedFeedStore,
SkyData/SharedFeedStore/WidgetFeed tests; `SQLite3` system-library target; FoundationNetworking copies of the two
forecast files; SHA256 stand-in): 254 tests, only the 17 catalog/star-file path tests fail (scratch path).
**CI**: run 175 (PR 18): 277 PlannerCore tests pass, simulator build clean; scenes checked (LBN 522 2 × 3 frames turn
up to 9°; LBN 617 at Dec 86 warns, 81° turn; rig editor; sample verdict card with disagree, fog and gusts lines).
Run 177 (manual, with the ASIAIR copy): 279 tests pass; TestFlight build 177.1 uploaded 2026-12-19.
**Camera angle = ASIAIR rotation** (Jake, 2026-12-19, after build 177.1): his ASIAIR SkyAtlas solve of NGC 1499
on the FRA400 shows "Rotation 90.3°" with the 4.80° long side north to south, so the app's old 90 (long side east to
west) was a quarter turn off. `Rig.rotationDeg` (stored, default 90, key `rotationDeg`; the 177.1 key `cameraAngleDeg`
is ignored) is the ASIAIR number; `Rig.cameraAngle` (long side's position angle) = rotation + 90 mod 180
(`Rig.longSide(forRotation:)`, inverse `Rig.rotation(forLongSide:)`). Only 0 and 90 are confirmed: the direction of
turn (rotation increasing with position angle) is assumed until Jake compares an in-between angle. Rig editor, rig
list, mosaic editor and framing preview show the rotation; the framing preview is now north up, east left (like the
SkyAtlas and the mosaic preview) with the frame turned, not the sky. `MosaicSpec.shot(by:)` turns saved grids to a
fixed camera everywhere panels are listed or exported. ASIAIR export keeps Angle blank (Jake's Share rows have none).

## 2026-12-19 — Sky map Phase F: framing and mosaics on the map (PR 19; framework row F)
Built from the framework's "Framing and mosaics on the map"; what exists is listed in SKYMAP.md "Phase F".
**Choices**: the frame sits at a fixed point of the map view (the anchor: centre, or a third of the way down on
compact width so the card's 40% sheet doesn't cover it) and the sky moves beneath; folds, the sheet and horizon-view
time steps keep the framed sky under the anchor. Frames are `Footprint` rings (each edge a great circle, 8 samples) at
the rig's long side against local north at each panel, so horizon view shows them turned by the parallactic angle.
A long press frames there (no separate pin card); while framing, taps pick panels, not targets. A moved centre is
saved only with a mosaic (`MosaicSpec.centreRA/Dec`, optional, fixture `userlog-skymap-f.json`); a single frame is
planned on the target's centre and the card says to copy the moved centre instead (PlanEntry readers treat any
`mosaic` as a mosaic). Mosaic editors open with the active plan's grid before the ranked suggestion, so a saved
centre isn't lost. Framing previews (target page, mosaic editor) draw real sky from the map engine through
`SkySnapshotView` once the base pack is ready (they call `SkyMapModel.start`, so the first preview downloads the
base pack as the first map open does); target outline in the selection yellow over real sky. At the ASIAIR's 90°
the long side runs north-south, so a 3 × 1 grid (columns along the long side) runs north-south and barely turns;
the fan shows east-west (1 × 3): NGC 7822, 13° between the outer frames.
**Local tests**: Swift 6.1 scratch package (`/tmp/pc`, Phase B recipe; all image layers to /tmp/swiftroot in about a
minute): 268 tests pass.
**CI**: run 181 (PR 19): 288 PlannerCore tests pass, simulator build clean on the first try. Scenes (project files
`sky-map/phase-f/`): FRA400 frame on the North America Nebula stands north-south over the survey-fit outline; in
horizon view it is turned and still centred; NGC 7822 1 × 3 fans with panels numbered 3-2-1 east to west (western
first); the target page preview and the LBN 522 editor show real sky. Fixed after: the card named "Frame here" before
the catalog loaded; red target outlines vanished on the nebulae.
**Build 184.1 crash** (Jake, framing a spot from a long press): any tap on the map while framing crashed.
`map.framing?.selectedPanel = framingOverlay(…)`: with optional chaining the right side runs inside the modify
access to `framing` (the Observable macro's `_modify` yields the stored value), and it reads `framing` again →
"Simultaneous accesses" trap. Reproduced on Linux with a plain class; fixed by computing the panel first. Rule: never
read an Observable property on the right of an optional-chained assignment to the same property.


## 2026-12-19 — Sky map Phase G: tonight's sky (PR 20; framework row G)
Built what G still lacked after Phase B took horizon mode, ground, profile, meridian, compass and grids; what exists
is listed in SKYMAP.md "Phase G".
**Default time** (Jake, 2026-12-18): astronomical dusk while it is ahead, otherwise now (fallbacks nautical dusk,
sunset). "Tonight" moves on at sunrise (`AppModel.nightDay`), so in the day the map opens at this evening's dusk.
**Scrubber**: clock button, bar over the map's lower edge; span sunset → sunrise of tonight; drag (5-minute snap) or
±15 minutes; "Darkness <time>" / "Now" returns to the default. Scrubbed time is session-only and dropped when it
leaves tonight's span. The 30-second refresh keeps a scrubbed time.
**Moon**: topocentric from the site (Earth radius along the zenith; agrees with `moonTopocentricAltitude` to 0.02°
and with astropy to 0.03°), drawn ≥ 7 points, lit part a half disc plus a terminator ellipse; the bright limb is
found by projecting a point a little toward the Sun, so it is right in both views without a position angle formula.
**30° line**: the orange profile line already is it (flat 30° by default), so no separate line.
**Local tests**: Swift 6.1 scratch package (`/tmp/mkscratch.sh` pattern; this time ForecastTests kept with its
APIKeyStore suite cut, since AuditFixTests needs its FakeTransport): 279 tests, 262 pass, the 17 catalog/star-file
path tests fail only on the scratch path.
**CI**: run 192 (PR 20): 299 PlannerCore tests pass, simulator build adds no warnings. Scenes (project files
`sky-map/phase-g/`): 19 Dec, Moon 78% lit, highest at 7:45 PM ET, 65° up in the south; the disc at 2° is lit on the
west (right, toward the set Sun) with the terminator bulging east, as a waxing gibbous should be. The step buttons
wrapped on the outer display, so the "back to default" button moved beside the time.

## 2026-12-19 — Audit package 9: dust brightness (D5) and Also in this field (F15) (PR 21; audit https://claude.ai/artifact/JqrFDZ4yfcVnSdR1D2vKHT)
Jake picked D5 and F15 ("also in this field with recommended framing"); F17 (second site) and F18 (small
conveniences) stay open.
**D5, measured dust** (Jake, 2026-12-19, decision card: measured dust *ranks* dark nebulae, not display only).
`tools/skydata/measure_dust.py` (in `sky-data`, after the Hα measure) reads Planck PR2 HFI 857 GHz as linear FITS HiPS
from CDS (`PLANCK/R2/HFI_SkyMap_857_2048_R2.00`, galactic, order 3, 256-pixel tiles; `hips.Survey` now takes its tile
width from the properties) and measures mean, median, 90th percentile inside each dark and reflection outline and
the median of the 1.25–1.75 ring, as for Hα. Tile orientation is scored, not assumed: compact far-infrared peaks
(Orion KL, W51, Sgr B2, M17, NGC 7538, W3) stand 1.17 dex above their fields only for (swap, flip y), which SFD over
Taurus confirms (r 0.90; next best 0.18). Visual extinction: A_V = 3.1 × 0.0274 × I857 (E(B−V) per MJy/sr fitted
on 295 rings against LAMBDA's SFD map, 0.02–0.5 mag; fallback 0.020). Catalog columns `dust_857`, `_bg`, `_p90`,
`dust_av`, `_bg`, `_p90` (1,745 dark, 310 reflection). Report: `tools/skydata/out/DUST.md`.
Ranking (`Catalog/Dust.swift`): Planck sees the whole sight line, so a cloud on the plane reads its column (LDN 443:
80 mag inside and in the ring). The Lynds opacity class (a visual darkness from the plates) is the check: it
rank-correlates 0.26 with the outline A_V, 0.14 with outline minus ring, 0.28 with outline minus half the ring (0.48
off the plane, 0.20 within 5° of it; class is mostly size, −0.61). So `rankingExtinction` = outline − ½ ring, put on
the old Lynds range logarithmically: 0.8 mag → μV 24, 9 mag → 22.5 (5th and 95th percentiles), no estimate halving.
Words on the same value: dense ≥ 3 (28%), moderate ≥ 1.2 (56%), thin (16%). Reflection nebulae show dust only.
Target page Brightness: summary line, grid (visual extinction and 857 GHz: outline, around it, densest tenth),
"Denser than X% of N measured dark nebulae that fit <rig>"; rows read "Dense dust, visual extinction about …".
The run also re-ran the outline fits (they start from the last run's angles, so they drift a little): 13 angle and
4 survey-fit changes, all in `tools/catalog/REVIEW.md`.
**F15, Also in this field** (`Imaging/FieldGroup.swift`): neighbours of a target in the active rig's frame at its
camera angle (fixed 90° = long side north-south). Candidates: at least max(1.5′, 1.5% of the short side) (galaxies
to magnitude 13, from 1.5′ at 11.5 or brighter), dark nebulae only moderate or dense. Each outline is 16 points plus
its centre, tested on the frame's own tangent plane with a 3%-of-short-side margin: whole, partly, inside this
target, around this target (larger and containing its centre). The recommended centre: a 25 × 25 grid over the room
the target leaves (target stays whole), never dropping a neighbour the centred frame holds whole, scored
Σ weight × fraction² (weight √(size/¼ short side), dark and clusters × 0.6); offered when it adds ≥ 0.45 and more
whole neighbours; the middle of the near-best region is used. FRA400 examples: M81 77′ north-west adds NGC 2985 and
NGC 3027; Rosette (NGC 2239) 122′ north-east; NGC 7000 36′ west adds the Pelican; M42 45′ north-east; M31, M66, NGC 7822 none.
App: target page "Also in this field" (tap through), "Recommended framing" with a real-sky preview (group outlines
in white), Frame the group on the map, Add to plan with the group centre, and the centre for the ASIAIR; the frame
card on the map has "Move to the group centre". `PlanEntry.centreRA/centreDec` (optional) keep a single frame's
moved centre: ASIAIR rows and Frame on map use it, and the map's Add to plan now keeps a moved single frame too
(Phase F did not). Groups are worked out off the main thread and cached per target, rig and angle.
**Local tests**: Swift 6.1 scratch package (Phase B recipe, `/tmp/Resources` symlink, CryptoKit stand-in, SQLite
modulemap): 249 PlannerCore tests pass with the rebuilt catalog.
**CI** run 196: 314 tests pass, simulator build clean; scenes frame-m81, field-m81, field-rosette, dust-ldn1622,
dust-shark, dust-witch (outer display; the inner shots come out black on the runner, as before). Map scenes draw
targets only from 24 pt across, so M82 and the small M81 galaxies don't show at 9°; the target page lists them.
The dust footer says the word and the ranking use the outline less half the ring (LDN 1622: 5.0 outline, 4.1 around
= moderate).
**Jake on 197.1**: M81 inside a frame on NSNS-H143.5 couldn't be picked (a tap inside a frame only picked the panel).
Now a tap inside a frame on another target that fits in one frame (`MapFraming.retargets`) makes it the framing's
target and leaves the frame where it is; the framing's own target or a region larger than the frame still picks the panel.

## 2026-12-21 — Group centre trade-offs (framework https://claude.ai/artifact/YN91qeFUm71m7v37Hgq6ra)
Jake asked why some targets (Sh2-185) get no group centre in Also in this field. Read-only review, then a Fable 5.2
framework; he chose "Trade-offs shown, complex kept" and "Keep 0.45 and say why". Built in
`PlannerCore/Imaging/FieldGroup.swift` (shared `CentreSearch`), reference port and expected outcomes in the project
files `field-group/` (fg.py, final.py, expected_FRA400.csv, expected_RC6.csv).
- **Frame-edge fix.** Each grid centre counts only if the target is whole on that centre's own tangent plane. Before,
  the room was worked out on the target's plane only; edge centres failed the final check and hid the whole centre
  (IC 410, NGC 281 and about 110 FRA400 nebulae had none). Pinned by `tadpolesHaveAGroupCentre` (fails on main) and
  `edgeCentreAtHighDeclination` (dec 60, neighbour 2.62° east: 82′ now, none before).
- **Scored set** = the 60 most prominent weighted neighbours plus every one the centred frame holds whole, so a drop
  is always counted and named.
- **Kept complex** = every "Around this target" neighbour the centred frame holds whole. Neither centre may cut it
  (IC 59 moves 113′ → 70′ north and keeps Sh2-185; IC 63 and the Soul lose their centre). Weight stays 0.
- **Trade-off centre** = best centre with the keep rule lifted (complexes still kept). Offered when net gain ≥ 0.45
  (`tradeOffMinimumGain`), it drops ≥ 1 kept neighbour, adds ≥ 1 whole, whole weight rises, and, beside a no-loss
  centre, it gains ≥ 0.45 more (`tradeOffMargin`). Adds and drops come from the whole scored set.
- **No-centre reason** (target fits, has weighted company, no centre): "would cut <complex>" when the best field with
  nothing kept gains ≥ 0.45 and cuts a kept complex; otherwise "adds too little". Slightly stricter than final.py (it
  checks the cut), which moves 3 reasons (G84.2-0.8, LBN580 on FRA400; LBN510 on RC6) to "adds too little".
- **Check against the expected files** (scratch Swift 6.1, every listable nebula north of −30, ASIAIR 90): FRA400 878
  no-loss, 239 trade-off only, 277 both; RC6 561, 24, 23, exactly the framework's counts. Differences: LBN122 no-loss
  offset 133′ vs 117′ (grid rounding) and the 3 reasons above. FRA400 debug build on Linux: about 80 ms per target.
- **App.** Target page: rows say each framing where they differ ("… with the trade-off centre"), an Around row says
  whole or partly in the frame; a reason line under the list; new "Trade-off framing on <rig>" section (loss in the
  first sentence, orange dropped outlines in the preview, Frame the trade-off on the map, Add to plan with the
  trade-off centre, Trade-off centre for the ASIAIR). Map frame card: second line and "Move to the trade-off centre".
  Score line counts the most whole in any framing. No change to PlanEntry (a trade-off centre is stored like any
  moved centre), no catalog rebuild, no new host.
- **Scenes:** field-m42, field-m42-framings (`-fieldScene M42:framings` skips the list), field-ic410-framings,
  field-sh2-185, field-ic63, plus field-m81 and field-rosette.
- **Scratch tests on Linux:** the Phase B recipe still works; this time APIKeyStore.swift and SharedFeedStore.swift
  (Security), TilePack.swift (FoundationNetworking, SHA256 stand-in) and the test files that need them
  (SkyDataTests, SharedFeedStoreTests, WidgetFeedTests, ForecastTests, AuditFixTests, AuditPackage3and4Tests) had to
  be left out or patched.
- Parked (framework): letting a complex the centred frame cuts pull the frame until it is whole; the 42 FRA400 targets
  where a move gains 0.45 but adds no whole neighbour or no whole weight.

## 2026-12-20 — More measured sulfur: options A + C (options review https://claude.ai/artifact/UaaC7fsGrMCgtMPkawSkpq)
Jake asked how to get more SII targets; he picked "A + C: use survey sulfur better" on the review's card (B, a search
of the sulfur map for new objects, not chosen). No new measuring: the columns were already in emission-measured.csv.
**A, sulfur in its own right** (`SurveyEmission.siiDetectedR`, `Target.surveySulfurR`): survey sulfur at S/N ≥ 3
counts in rayleighs whether or not Hα reaches S/N 5. `SIIRatio.resolve` then gives sulfur over the catalog's Hα, so
rows, the Sulfur II sort, percentiles and the model see the measured value. Without the survey's own ratio the
sulfur must sit at or under Hα's ceiling (`haCeilingR`: 3σ when Hα is undetected, mean + 2σ at S/N 3–5) and the
survey must be trusted for the target (it set Hα, or a radio remnant): 34 targets gain measured sulfur (31 remnants
such as CTB 1, Cassiopeia A, G65.3+5.7, Kes 78); 10 compact objects are dropped as star-removal artefacts (Sh2-186,
NGC 588 and NGC 5471/5455 in M33/M101, small planetaries; sulfur 1.1 to 5.5 times the Hα ceiling).
**A, ratio above the surroundings** (`Target.sulfurRatio`, `SulfurRatio`): where the survey's ratio exists and Hα
stands ≥ 30% over its ring (as REFLECTION_EXCESS), [SII]/Hα = (sulfur − ring) / (Hα − ring); else the outline
ratio; without an Hα ratio, "at least" sulfur / Hα ceiling; else a published value. Radio remnants are already
excess (no second subtraction). Rows and the model keep the outline mean in rayleighs; the ratio is display and tag
only. Target page: "Sulfur to hydrogen-alpha" row with its basis; line summary "sulfur 60% above the surroundings",
"at least 82%", or "sulfur 17 rayleighs" beside a guessed or limit Hα.
**Sulfur-rich** (`Target.isSulfurRich`): ratio ≥ 0.35 and, for a survey ratio, ≥ 3 R of the object's own sulfur
(`LineTag.sulfurRichMinR`; mean − ring, six times the 0.5 R noise floor). Hα a class guess still earns no tag,
except radio remnants. Counts on the local rebuild: 70 → 146 (82 gained, 6 lost); at 0/2/5/10 R: 179/168/113/60.
**Peak sulfur**: `survey_sii_p90` (brightest tenth; radio remnants less the ring, Hα p90 too) in the catalog,
"Bright parts" for sulfur in the Brightness grid; the grid now also shows for radio remnants with measured sulfur.
Sulfur II sort (Jake, 2026-12-20, after 207.1: "a toggle to change the sulfur sort to either peak or mean"; 3 R
minimum kept): Targets options menu shows "Sulfur II by: Outline mean / Peak (brightest tenth)" while the sort is
Sulfur II (`@AppStorage("sulfurSortPeak")`, default mean). Peak = `Target.sulfurPeakR` where the survey measured
the sulfur; published, estimate and limit values sort on their mean in the same list.
**C, published values south of the survey** (`SIILiterature`): Lagoon 0.13 (SDSS-V LVM whole field), Trifid 0.16
(García-Rojas 2006), NGC 2467 0.18 (García-Rojas 2005, S 311), Helix 0.10 (LVM integrated), W28 0.7 (Mavromatakis
2004, ratio imaging; Sulfur-rich). Five, not the ~12 hoped for: NGC 6357, NGC 6334, Sh2-9, Kepler and NGC 1360 had
no [SII]/Hα I could verify (papers give only density from the doublet, or plots).
**Review table**: `tools/catalog/sulfur_review.py` mirrors the Swift rules (checked: same 146 ids as the Swift code
on the same catalog) and writes `tools/catalog/SULFUR-REVIEW.md`; the sky-data workflow runs it against main.
**Local tests**: Swift 6.1 scratch package (Phase B recipe, /tmp/pc): 302 PlannerCore tests pass. CI on 207.1: 321.

## 2026-12-20 — Sky map v2 packs: star specks removed (dot clip; review https://claude.ai/artifact/QXPoc9CLT13Fbhqiqv4ULL)
Jake chose "Remove dots, same download sizes" (option B in the review doc). Supersedes draft PR 23 (cleaned packs,
which failed its probe); its v1 → v2 migration code is reused here, its order-6 packs and smoothing are not.
- Build: `tools/skymap/dotclip.py` (rule, guard list, order-3 cell geometry from PR 23's clean.py), `build_packs.py`
  v2, `dotclip_check.py`. Matches the review's `spike_clip` exactly (max diff 0.0); margin 8 px against 32 px: 0.0.
- Probe on the review's five cells (`out/dotclip-probe.json`). Order 5 route: test 1 (stack peak at Gaia G 16–17 ≤
  1.5 × random) passes everywhere (0.41–0.94); test 3 (bright-crest ratio 0.98–1.02) misses Veil OIII 0.59, Veil
  SII 0.88, Sh2-240 SII 0.968 — the clip at 13″ trims narrow crests. App route (order 6, 8-bit survey tiles, one
  tile at a time): test 3 1.000 everywhere, test 1 misses in SII and the blank field (the review's own float code
  misses the same). Test 2 passes everywhere. By eye the order-5 clip is cleanest; no tile seams in the app route.
  The stop rule was hit and Jake was asked (card, 1:45 PM ET) before the pack build.
- Swift `SpikeClip` equals Python within 0.001 R on six 64 × 64 fixtures (one and three passes, NaN, guard).
  Release build on the sandbox: ~45 ms a tile for three lines, so it runs in a detached task.
- App: `SkyMapSettings.removeStarSpecks` (on; version 3 turns it on once), Storage toggle, engine drops order-6
  tiles when it flips (generation counter drops loads already in flight), guard discs from the bundled catalog
  (`ClipGuard`, healpy-checked masks for M57 and M76). `SkyTileRelease.tag` v2, `legacyTags` [v1],
  `PackMigration`: v1 files draw until the same-named v2 file verifies, then are deleted; replacements download
  first. Tests `SkyDotClipTests`, `SkyPacksV2Tests`.
- Open: bright-star rings (OIII), survey mottling, IPHAS/MDW, clip speed on the phone (unmeasured).
- Later the same day (TestFlight 211.1): Jake on Sh2-124 / LBN 426 (2.8°, SHO, photo on) couldn't tell the difference.
  Measured v1 against v2 on that tile: fine speckle down 50–60 %, but faint sulfur and oxygen (~6 R and ~3 R there)
  carry the survey's blotchy noise; raising the black point only dims them. He asked to "tone it down a bit".
  A first try in 213.1 (Gaussian softening of faint sulfur/oxygen) barely showed in the simulator (~12 %).
  Measured: the pink specks are residues of brighter stars, positive in all three lines (at sulfur peaks +10 R,
  oxygen +2.5 R, hydrogen-alpha +4 R), 2–3 order-5 pixels (30–40″) across, too wide for the dot clip's ±1–2 px
  ring. `SpeckTone` (PlannerCore; reference `tools/skymap/speck_tone.py`, fixture `speck-tone.json`) runs
  `SpikeClip` on sulfur and oxygen with the ring at 3 and 4 px, high side only, two passes, guard list on, at
  orders 5 and 6, in a detached task on tile load. Hydrogen-alpha untouched; Veil filaments kept (checked on the
  v2 tile). Storage switch "Tone down sulfur and oxygen specks" (`toneDownSpecks`, on). Scenes
  `tone-sh2-124(-off)`.


## 2026-12-21 — Sky map palettes and per-line brightness (framework https://claude.ai/artifact/1AXubeg3jqwagQSzofidpY)
Jake on 2026-12-20: a brightness slider per emission line, and palettes to toggle through ("something like a foraxx
where hydrogen is red oxygen is blueish teal and sulfur ends up coming out as yellow"). Fable 5.2 framework, then
"Yes, build as framed". Built exactly as framed; summary and file map in SKYMAP.md "Palettes and line sliders".
- PlannerCore: `EmissionPalette`, `EmissionMix`, `EmissionMixing` (new Sky/EmissionPalette.swift); `EmissionDisplay`
  loses `palette(_:)`/`paletteDescription` (only the engine and one test used them) and gains `stretch(_:brightness:level:)`,
  `totalGain`, `caption`. `SkyMapSettings` gains `palette`, three levels, `level`, `setLevel`, `pick`, `levelsMoved`,
  `resetLevels`, `levels`, `mix`.
- Choices beyond the framework: a line's slider is disabled (dimmed) while the line is off; the sulfur switch is
  disabled in HOO; palette dots are each palette's colours scaled to full brightness (HOO's sulfur grey, Foraxx's sulfur
  pink). Older screenshot scenes set the palette from their switches (sulfur on → SHO) so they still look as before.
- Local Swift 6.1 scratch (Linux, Docker Hub `swift:6.1-noble`; Security, CryptoKit and SkyDataTests cut): 349 tests
  pass, 13 new in `SkyPaletteTests` (framework reference rows to 1e-4, edges, clamps, settings files).


## 2026-12-21 — Audit build PR 1: the record and the Logbook (design https://claude.ai/artifact/Na8DKu14NjLF9RDBVZSUj7)
Jake asked for three Fable 5.2 audits (code https://claude.ai/artifact/4KcZoixA3fckcRsj2yeYtP , features
https://claude.ai/artifact/2cB1yCDAoaHALcoEZsUULz , aesthetics https://claude.ai/artifact/Vx3zhu8nUHMzy8AtTQBJsm ) and a
Fable 5.2 architect to build what he approved: FS1–FS6, C1–C18 (no background download session), aesthetics packages
1–6. The design doc holds the order: eight PRs, one at a time, record keeping first. Ids (FS, C, A–G) are the audits'.
This PR: FS1, FS2, FS5, FS6 and code C2, C4, C5, C6, C9, C18 (night helpers). FS3, FS4 are PR 2.
- **Saved format 2 ("the record").** Hours, goals, notes and the last framing belong to the target:
  `UserLog.records: [targetID: TargetRecord]` (Planner/TargetRecord.swift, UserLog.swift). A log (`HourLog`) carries
  `rigID`, `filter` (always set), `panel` + `grid` ("rows x columns", `MosaicSpec.gridKey`) and `conditions`. One log per
  slot (night, rig, filter, panel, grid). `PlanEntry.logs` still exists but is a mirror `UserLog.sync()` refills from
  the record (the logs for the plan's rig and the entry's framing: single frame = no panel; mosaic = same grid), so
  timing, goals and widget code read entries as before. Never write `entry.logs`; use `UserLog.saveLog/removeLog/
  setHours/updateRecord` (the app wraps them: `AppModel.saveLog(_:replacing:target:)`, `deleteLog(_:target:)`,
  `logHours`). `plans` is a computed property over private storage so every plan change re-syncs.
- Consequences: deleting a plan or an entry keeps the hours; a new plan for the same target, rig and framing starts
  from the hours already logged and the goals last set (`rememberedGoals`, key `TargetRecord.projectKey`: "FRA400" or
  "FRA400|2x3"); hours on another rig or grid don't count for an entry but show in the Logbook; `undatedHours` (the old
  "hours captured outside plans") count in totals only. `manualHours` is gone.
- **File safety.** Format 2 is written to `Settings/userlog-v2.json`. The older `Settings/userlog.json` is read once
  (`UserLog.init(from:)` migrates schema 1: every entry log goes to its target's record with the plan's rig), copied to
  Backups as "Target Planner before the logbook <date>.json", and never written again, so an older TestFlight build still
  finds its own file. A file with a schema newer than 2 is refused in strict mode (kept, not overwritten).
  `Backup.currentFormat` is 2; format 1 backups still import. Code audit C9: a file that exists but can't be read is
  reported (`LoadProblem` `.unreadable`), no longer treated as a first launch.
- **Conditions kept with a night (FS5, record only).** `NightConditions` (Moon lit, share of the window the Moon was
  up, separation, altitude range, window = the plan block if there was one, else dark time above the horizon; forecast
  verdict, cloud, transparency, seeing when a forecast was kept). Every publish stores tonight's forecast, verdict levels
  and plan blocks in `Settings/night-sky.json` (`NightSkyRecord`, 21 nights), so a log entered the next morning still
  gets them. Older logs get the astronomy part at launch (`fillMissingConditions`). Nothing ranks or plans from them.
- **Screens.** Sixth tab Logbook (`LogbookViews.swift`): Nights (totals, every night, tap to correct), Targets (totals
  per target, opens `TargetRecordView`), Results; share menu with two CSV files (`Logbook.hoursCSV`, 22 columns;
  `UserLog.resultsCSV(timeZone:)`, site dates and quoted fields, C4); plus button logs a night for any target.
  Target page: "Hours logged" opens the record, "Log a night", Notes, "Add with the last framing". `HourLogEditor` is
  per target (rig picker unless opened from a plan entry). Deleting a log or a result asks first (C2); removing a
  plan entry doesn't ask because it no longer loses hours. C5: the Plan stepper and the mosaic panel steppers set the
  entry's own filter slot and show that filter's hours. C6/C18: `NightMath` (noon of a night, night steps by
  calendar day, `logNight`) replaces the 86,400-second arithmetic, tested across both clock changes.
- Screenshot scenes `-logbookScene nights|targets|record|editor` seed sample hours in the simulator only
  (`seedSampleRecord`, `#if targetEnvironment(simulator)`).
- Tests: `RecordTests` (21: every hour of five saved fixtures survives the move, newer schema kept, C5, C6, C9, CSVs,
  conditions). Linux scratch (Swift 6.1.3, stand-ins for Security/CryptoKit/SQLite3, SkyDataTests cut): 373 pass.
- For FS17 (run planner, not approved yet): its output can be ordinary plans; a run's hours need nothing new in the
  record. Month-by-Moon data would come from `NightContext`, not from `NightSkyRecord` (that is the past).

## 2026-12-21 — Audit build PR 2: My targets and the project watch (FS3, FS4; design https://claude.ai/artifact/Na8DKu14NjLF9RDBVZSUj7)
- **Shortlist** is a fourth status (`TargetFlag`: shortlist, inProgress, done, skip; `Scorer.swift`). It changes no
  score. Logging hours turns no status or Shortlist into In progress (`TargetStatus.afterLogging`; Done and Skip are
  never overridden); the app calls it from `followLoggedHours` whenever hours above zero are saved.
- **Project watch** (`Planner/ProjectWatch.swift`): one `Item` per shortlisted or in-progress target, with hours
  logged against the goal for the active rig and framing (`TargetRecord.projectParts`, `logs(projectKey:)`), and the
  season (`SeasonNote`). `ProjectWatch.alertNights = 21`: an item is "ending soon" under 21 usable nights left.
  `ProjectWatch.alerts(_:sent:timeZone:)` gives each target one alert per season; the app keeps what it sent in
  UserDefaults "watch.alerted" (`sendSeasonAlerts`). Settings switch "Season ending alert" (`seasonAlertOn`, on by
  default). No hour estimates anywhere: goals are the ones Jake set.
- **Screens** (`ProjectWatchViews.swift`): "My projects" section on Tonight after the plan; My targets screen
  (Shortlist, In progress, Done, Skipped lists) from the Targets toolbar bookmark and from Settings; a Status filter in
  the Targets options menu; the target page's Status section is a menu with all four; shortlisted rows carry a bookmark.
- **Map**: shortlisted and in-progress targets always show (`MapTargetTier.mine`, drawn blue, after planned targets in
  `MapOverlay` candidates).
- The watch is rebuilt when settings or the log change, after the catalog loads and when the app becomes active
  (`refreshProjectWatch`, off the main actor, newest run wins).
- Screenshot scenes `-logbookScene watch|mytargets` (simulator only, `seedSampleProjects`).
- Tests: `ProjectWatchTests` (8). Linux scratch: 381 pass. The app layer was written before PR 1 merged and first
  compiles in CI when this PR is pushed.

## 2026-12-21 — Audit build PR 3: forecast, plan and map download fixes (code audit C1, C3, C7, C8, C11, C16, C18)
- **C1 (offline refresh no longer counts).** `ForecastError.notSent` for URL errors that mean the request never left
  the phone (`ForecastError.neverSentCodes`: not connected, host not found or not reachable, DNS failure, data not
  allowed, roaming off). `ForecastService` takes the call and its estimated credits back off the day's count for
  those. A timeout or a dropped connection still counts: the request may have reached Astrospheric.
- **C11.** "Build the next plan" no longer finishes the plan first. `AppModel.planBeingReplaced` holds its id while
  the builder is open; `PlanView.finishReplacedPlan` (the sheet's onDismiss) marks it finished only if another plan
  became active. `hoursLeftShares()` skips that plan, so the builder ranks exactly as it did when the button finished
  the plan up front.
- **C18 (rest).** `NightMath.tonight`, `logNightLabel`, `planName` replace the app's own date arithmetic
  (`NightMathTests`, both clock changes).
- **C16.** `Sky/PackStream.swift` (PlannerCore): a URLSession data delegate writes each piece the network delivers to
  the `.part` file (progress every 64 KB), replacing the byte-by-byte loop. Same rules as before: Range header on a
  resume, a 200 to a ranged request starts the part file over, 404 = `PackError.missing`, other statuses =
  `PackError.badResponse`, cancellation = `CancellationError`. `PackStore.install` (resume, size, SHA-256, one
  refetch) is untouched. `URLSessionPackTransport` keeps its settings (4 connections, 60 s, generic User-Agent,
  cellular switch) and calls `stream.fetch`. Tests: `PackStreamTests` (9) run the stream and the installer against a
  `URLProtocol` stub (whole file, resume, server without ranges, 404, 503, drop, cancel, corrupt file).
- **C3.** A failed detail file is tried again after 5 s, 30 s and 2 min (`DetailRetry`; a file that arrives resets the
  count; a missing file or a twice-failed checksum stops at once). Status `.retrying` shows "trying again shortly".
  `SkyMapModel.appBecameActive()` restarts a download left failed or waiting for Wi-Fi. No background session
  (Jake's decision): downloads still run only while the app is open.
- **C8.** `detailRun` identifies the current download: one that ends after being replaced or deleted no longer clears
  the newer task. A file that finishes installing after a cancel is not opened, and `deleteDetail()` waits for the
  stopped download before removing files.
- **C7.** `SkyMapEngine.resetFine` now clears the waiting set from order 5 whichever switch changed, because loads of
  order 5 and finer that started before a reset are ignored when they arrive.
- How each was reproduced: C1 by a failing test first; C16 measured by reading (one loop pass per byte); C3, C7, C8,
  C11 by tracing the code paths named in the audit (all four held). Not reproduced on a device.
- Linux scratch: 396 pass (add nothing to the scratch script for PackStream.swift: it imports FoundationNetworking
  itself). The app layer first compiles in CI when this PR is pushed.

## 2026-12-21 — Audit build PR 4: speed (code audit C10, C12, C13, C14, C15, C17)
Every item must give exactly what the slower code gave; `AuditSpeedTests.swift` holds the comparisons.
- **C12 search.** `Target.searchKey`: every name folded once when the target is made, one per line. `SearchTerm`
  folds the typed text once; `Target.matches(_:)` is a byte search for plain ASCII names and the old text
  comparison for the rest. `Catalog.fold` has an ASCII fast path (`foldGeneral` is the reference). Used by
  `Catalog.search`, `TargetList.filter`, `AppModel.searchCatalog`. Measured on Linux (release build, whole catalog):
  127 ms a search before, 3 ms after; the tests compare old and new matching over the bundled catalog.
- **C13 settings changes.** `SettingsChange.kind(from:to:)` (PlannerCore/Settings) sorts a change into none, saveOnly,
  publish, ranking or tracks; the app's `settings` observer does only that much. Table: site (name only = saveOnly,
  else tracks), darknessLimit = tracks; rigs (name only = publish, else ranking), activeRigID, minimumWindowMinutes,
  flags, rankGuessesLower, mosaicRigIDs, filtersInWheel, narrowbandMoonlight = ranking; thresholds, notificationsOn,
  notifyHour, notifyMinute, logReminderOn, meridianFlipLoss, setupMinutes, flipMinutes, minimumPanelHours = publish;
  seasonAlertOn = saveOnly (the project watch refresh is separate). **A new setting needs a line in
  `SettingsChange.fields`**: `SettingsChangeTests.everySettingIsSorted` fails until it has one, and a difference
  no line explains takes the full path. Timing: the first change acts at once; changes within 300 ms of the last
  (a held stepper, typing) wait 300 ms for the newest (`rescore(debounce:)`, `schedulePublish`). `AppModel.offMain`
  runs heavy work detached and passes cancellation on (a detached task doesn't inherit it): work not yet started is
  skipped, and the season tag loop stops between targets.
- **C14 night tracks.** `Parallel.map` (PlannerCore/Planner) builds the track summaries in slices on every core, same
  order and values (`ParallelTests` compares all targets). Linux, 4 cores, release: 150 ms before, 46 ms after.
- **C15 date labels.** `DateLabels.string(_:format:timeZone:posix:)` keeps one formatter per pattern, time zone and
  locale kind (cleared for the phone's locale when the region or 12/24 hour setting changes). Used for the per-label
  sites: `AppModel.time/day/nightLabel`, Tonight's day names, `NightFormatter.time`, `Notifier.weekday`, the season
  alert. One-off file-name stamps (backups, SafeStore) still make their own.
- **C17 housekeeping.** `VerdictRecords.staleKeys` + `Notifier.pruneVerdicts`: verdict entries in the preferences
  for nights over a week old are removed when the app becomes active. `SurveyFetch.data(_, fetched:)`: only bytes
  written to the tile cache count toward the next trim.
- **C10.** `AppModel.reloadCatalogIfTheCutMoved`: the catalog is read again (800 ms after the last change) when the
  site's latitude moves its declination cut; the old one stays in use until the new one is in. Loading the whole
  catalog instead was rejected: brightness percentiles and the hand-built plan search count the loaded rows.
- Linux scratch: 411 pass. The app layer first compiles in CI when this PR is pushed.

## 2026-12-21 — Audit build PR 5: look foundations (aesthetics audit A1, A2, B2, C4, F1)
- **Dark only (A1).** `UIUserInterfaceStyle: Dark` in the app's Info.plist (project.yml) plus `.preferredColorScheme(.dark)`
  at the root. Widgets are untouched (G1 was not approved).
- **Colour roles (A2).** `Sources/App/Theme.swift` is the only place colours are defined: `Theme.accent` (taps only;
  also the new AccentColor asset), `good` / `marginal` / `poor` (verdicts, scores, factor bars, a goal reached),
  `warning` (needs action: rain, season ending, setup problems, errors), `hydrogen` / `oxygen` / `sulfur` (lines).
  States that are not warnings (mosaic, in progress, shortlist, your own results, a hidden row's reason, "from now")
  are secondary text with an icon or a `StateChip`. Plan timeline blocks are numbered neutral tints
  (`Theme.planTint`). **Never write a literal `.orange`, `.teal`, `.green` in a view again.** Left for later PRs:
  `KindIcon` colours (A3, PR 6), chart series colours in the altitude, season, conditions and horizon charts (E2,
  PR 6), the map overlay canvases.
- **Type, spacing, shapes (B2).** `Font.rowTitle / value / label / note / axis`, `valueText() / labelText() /
  noteText() / warningText()`, `Theme.Space`, `Theme.Corner` (chip 6, card 14), `Theme.Chart` (strip 130, full 210).
  Applied now: chart heights and the card corners. The text roles are applied screen by screen in PRs 6 to 8 as
  each screen is rebuilt, with simulator screenshots: changing 130 font sizes unseen would trade one problem for
  truncated rows. Sky previews, the mosaic diagram and the horizon editor keep their own heights (imagery and
  controls, not charts).
- **Map sheets (C4).** The outer display's map sheet has `presentationBackground(Theme.mapSheet)` (dark, 92% opaque)
  with the list background hidden and a visible bar behind the title; the Layers sheet is titled "Layers", inline.
- **Detail fixes (F1).** "Tomorrow: not usable" (`DropReason.tomorrowLabel`); timeline blocks show the entry number
  and the name when it fits; the cloud strip sits above 90° (y domain now -20 to 100); coordinates in a fixed-width
  face on one line; "Forecast from Sun 7 AM" (`Forecast.modelRunDate`); hand-built plan targets in the primary
  colour; "Also in this field" placement as a chip (`FieldPlacement.chip`) with the other centres only when they
  differ; Debug is a page under About.
- Tests: `LookTests` (3). Seen rendered together with PRs 6 to 8 on the check-only branch
  `claude/audit-build-check` (runs 236, 241, 242: Tonight, Targets, a target page, Plan, the map and its Layers
  sheet, Settings), outer display only. Not seen: the inner display, widgets, this PR on its own beyond the
  Logbook and map scenes of its TestFlight run.
- Screenshot runs: the Duo simulator stalls for about five minutes after its first boot (a 35 second scene takes
  four minutes, screenshots take 20 seconds, the app's main thread is starved and a screen can look stuck on its
  loading state). `sim_scenes.txt` therefore starts with a `settle` scene that only waits; keep it first.

## 2026-12-21 — Audit build PR 6: lists and Tonight (aesthetics audit B3, A3, C1, E1, E2)
- **Target row (B3).** Three lines: name and `ScoreRing`; "x hours · peak N° · transit"; one notable line (the
  limiting factor, line tags as compact chips, mosaic chip, season warning, or the reason a row is hidden). The
  filter is not in the row (audit B11 still holds). `PlannerCore/Planner/ScoreNotes.swift`: `ScoreFactor`,
  `ScoreBand` (0.7 / 0.4), `ScoredTarget.limitingFactor` (a factor is named only when it costs 10 points or more and
  at least 1.5 times the next one; otherwise the row says nothing) and `limitNote`.
- **Type glyphs (A3).** `KindIcon` draws `KindGlyph` shapes in the secondary colour: no colour per type any more.
  Kind filter chips are filled amber when on and outlined when off.
- **Rig and night under the title (C1).** `rigSubtitle(_:night:)` uses `navigationSubtitle` (compiles on the
  iOS 27.2 SDK).
- **Verdict card (E1).** `VerdictCardContent`: the verdict word on a wash of its colour, the clear line, `MoonBadge`
  (`MoonPhaseName`, SF Symbols moonphase.*), three tiles from `NightTiles.make` (mean cloud, mean seeing without
  zeros, peak wind), warnings as neutral chips. `DarknessStrip` replaces the darkness rows. Forecast age, "Forecast
  from" and the credits meter moved to Settings, About.
- **One chart style (E2).** `Sources/App/ChartStyle.swift`: `Theme.Series` (target white, horizon grey, Moon light
  grey and always dashed, `night` indigo for dark time, `rule` for reference lines), `nightAxes(values:timeZone:)`
  (two-hour labels, 0.5 pt grid, axis font) and `ChartKey` (swatches with two or three words, replacing the sentences
  under each chart). Used by the altitude chart, Tonight's conditions chart, the plan timeline and the season strip.
  The hour labels are now formatted with the site's time zone explicitly (`Date.FormatStyle(timeZone:)`): the
  aesthetics audit saw them follow the phone's zone although `\.timeZone` was set in the environment. The plan
  timeline now washes the dark window (as Tonight does) instead of tinting the twilight ends. The season strip's
  two-hour line is a neutral dashed rule, not orange (orange means "needs action"). Widgets keep their own charts
  (G1 not approved); the horizon editor keeps its diagram colours.
- Tests: `ScoreNotesTests` (6), `NightTilesTests` (5), `MoonUpWindowsTests` (4); see the end of this entry for
  what was seen.
- Fixes found at the first compile and in the simulator (commits "PR 6 fix"): `KindGlyph` and `ChartKeyItem` are
  `nonisolated` (a `Shape` is `Sendable`; the app target defaults to the main actor); the verdict card's three tiles
  end level and its warning chips share one width; a row whose usable time is under 0.6 of its time up says
  "Limited by cloud" (`ScoredTarget.isCloudedOut`), not "Limited by a short window".
- Seen rendered with PRs 7 and 8 on the check-only branch (runs 236, 241, 242, outer display): Tonight on a clear and
  on an overcast demo night (verdict card, conditions chart, My projects, top targets with score rings, darkness
  strip, the no-key state), Targets, the altitude and season charts. Not seen: "Limited by cloud" in a row, the
  inner display, this PR on its own beyond the scenes of its TestFlight run (`verdict-sample`, `season-crescent`).
- Parked, as before this PR: a night past the forecast's last hours gets a "marginal" verdict with no forecast
  hours; on a fully overcast night every score is 0 and Top targets lists them in no particular order.
- **Side bar: five tabs and a Settings gear (Jake, 2026-12-21).** History, so it is not tried again: PR 28 made
  Logbook a sixth tab because the simulator showed six in the side bar. On the phone, whenever the bars are on the
  side (outer display, and the inner display in landscape), the tab bar has five places: six tabs showed as four
  and a More button with plenty of empty bar above them (his screenshots of build 250.1; inner portrait, where the
  bar is horizontal, showed all six). Build 250.1 first tried `axisBehavior(.horizontalOnly)` on every toolbar
  button to free the side bar; that could not help (the limit is a count, not room) and was taken back in PR 7.
  Now: five tabs (Tonight, Targets, Map, Plan, Logbook); Settings is a sheet (`AppModel.showSettings`, presented in
  `RootView`, Done button) opened by `SettingsToolbarItem` (`Sources/App/SideBar.swift`), the last toolbar item of
  each tab's first screen, so the gear sits in the side bar just above the tabs. The map has no bar and no gear.
  The simulator cannot show the five-place limit: only the phone can confirm a tab bar change. Facts from Apple's
  "Adjusting bar behavior on iPhone Duo": a text-only or custom-view toolbar item never goes to the side bar; the
  toolbar gives way to the tabs by default (`toolbarVerticalCompressionBehavior`);
  `toolbarVerticalBehavior(.disabled)` turns the side bar off for a view; an app's own toolbar item should not use
  the ellipsis symbol. Scenes `bars-targets`, `bars-plan`, `bars-settings` (`-startTab targets | plan | settings`).

## 2026-12-21 — Audit build PR 7: Plan, target page, map controls (aesthetics audit B4, B5, B7, C3)
- **Plan entries (B4).** `PlanEntryRow` is a compact card: a numbered badge in the block's tint, the name, and one
  line "D1 · 9:40 PM to 1:15 AM · 3.5 hours" (the whole line opens the target, so the chevron sits at the trailing
  edge). Per filter one line with a bar and "x of y hours", then tonight's stepper. One action line: Coordinates
  (copies the same "RA … Dec …" text as the target page), Hours log, Goals (`FilterGoalsSheet`, moved out of
  `FilterGoalsList`), Details. Details holds the J2000 coordinates, altitudes, flip, Moon distance, horizon and
  tomorrow's times. The action line falls back to icons when the titles don't fit.
- **Plan actions (B5).** `PlanControls` is gone. The toolbar's More menu has Rename, Keep until, Pause, Finish and,
  in its own group, Delete plan (same confirmation; the dialog and the rename alert now hang on the screen's root, one
  dialog for the active plan and the other plans). The header keeps a progress bar, "Night 3 · 12.5 of 40.0 hours ·
  FRA400", the nights stepper when the plan is kept for nights, and `CopyPlanButton` (ASIAIR text).
- **Target page (B7).** Order: header (common name large, catalogue number · type · constellation, `ScoreRing` at 56
  points), coordinates (unchanged), the night block (`FactorBars` two by two with values, `FactTile`s for usable,
  transit and Moon, the reason, sky and fill in one line), Imaging (hours, Log a night, Add to plan, Status picker,
  sulfur row), Notes, Integration results, Altitude, Season, Mosaic, Framing, Also in this field, Brightness, About.
  The Status section at the bottom is gone (its picker is in Imaging). Brightness shows each line's percentile as a
  bar in the line's colour; the long method note is a page behind "How these are measured" (`MethodNoteView`,
  `MethodNote.paragraphs` in PlannerCore).
- **Map controls (C3).** `mapGlass(in:interactive:)` is the only place the map's chrome gets its material
  (`glassEffect`; iOS 27 deployment target, so no availability check). NOT compiled yet: if `glassEffect`,
  `GlassEffectContainer` or `Glass.regular.interactive()` are refused, change that one modifier back to
  `.background(.ultraThinMaterial, in: shape)` and drop the container. The readout is one line (coordinates and
  field width); a tap opens the full readout with Copy. Time is a glass capsule with the clock time; Search and
  Layers are two icon buttons in one glass group. The time bar is three rows (time and light, track with a 15-minute
  step at each end, sunset · sunrise · Moon). The "Sky detail" offer shows on one visit to the map: left unanswered
  it becomes "Not now" (`detailDownload = .declined`) and the download is a row in Layers, Sky tiles.
- Tests: `MethodNoteTests` (2); 431 core tests pass on Linux.
- `glassEffect`, `GlassEffectContainer` and `Glass.regular.interactive()` compile on the iOS 27.2 SDK (check-only
  branch, run 234), so `mapGlass` keeps the glass.
- Fixes found in the simulator (commits "PR 7 fix"): the time bar's first row fits the outer display (the reset
  button shows only while scrubbed, one word, "Now" or "Dusk"); text on a filled amber button uses
  `Theme.onAccent`; a plan entry's actions fall back to words before bare symbols (`ViewThatFits`: title and icon,
  title, icon); a filter's goal hours stay on one line; the Details button reads "Less" when open.
- The verdict card's tile is now the shared `FactTile` (`fillHeight: true` so the three end level).
- The new More menu on Plan still uses the ellipsis symbol, which Apple advises against for an app's own toolbar
  item (it looks like the system's overflow button): parked.
- Fix after Jake's device check of build 253.1 (inner display, landscape; "I don't think compact entries for plans
  worked", "the right panel is cramped"): a project with four filter goals drew a bar and a stepper for every filter
  (eight rows), and each stepper ran into the hours above and below it (on the phone a `Stepper` beside a one-line
  label reports the label's height, about 20 points, and draws about 31). Now `PlanEntryRow.goalRows` shows one
  filter (tonight's; a menu on its name lists the others with their hours) and one logging row; rows with a stepper
  are at least 44 points (`PlanEntryRow.stepperRow`, also a mosaic's panel rows); `FilterGoalsList` is bars only in a `Grid` (mosaics, and under
  Details). The simulator's sample plan (`-logbookScene watch`) has four goals; `-planDetails 1` opens Details.
- Seen rendered on the check-only branch (runs 236, 241, 242, outer display): Plan (header, timeline, compact
  entries, details, More menu closed), a target page top to bottom, the map with glass controls, readout, time bar
  and the sky detail offer. Not seen: the inner display, this PR on its own beyond its TestFlight run's scenes.

## 2026-12-21 — Audit build PR 8: Settings pages, less text, motion, loading and empty states (aesthetics audit B6, B1, D1, D2)
- **Settings (B6).** The top level is nine rows with a symbol and a summary line: Forecast and verdict (key, refresh,
  thresholds), Site and sky, Rigs and filters, Ranking (minimum window, guessed brightness, moonlight through D1 and
  D2), Plans and logging (setup, flip, panel minimum, My targets, clear statuses), Notifications, Sky map and
  storage, Backup, About (forecast age and run, credits, Debug). The sections are the old `…Section` views, each on a
  page; `RankingSection` is new (two rows came from Site, one from Planning). `ValueStepper` puts the name left and
  the value right. In-app texts that pointed at "Settings, Rigs" or "Settings, Site" now name the page.
- **Less text (B1).** `InfoRow(title:text:)` opens `MethodNoteView` (one sentence per row): the long notes for
  credits, ranking, planning, thresholds, notifications, rotation, the photo and dust layers, the map's horizon and
  time, moving the frame, detail downloads and on-demand tiles moved there. Other footers were cut to one line.
  Chart legends became `ChartKey` swatches in PR 6. Rule: a footer is one line; anything longer is an `InfoRow`.
- **Motion and touch (D1).** `Sources/App/Motion.swift`: `motion(_:value:)` (the only way to animate; nil with Reduce
  Motion), `fadeIn()`, `copyFeedback(_:)`, `CopySymbol` (document turns into a tick, success tap). Used for: every
  copy button; the score ring (number rolls, ring sweeps); lists re-ordering when a new ranking is published
  (`AppModel.rowsVersion`, so typing in search does not animate); a target row zooming into its page on the outer
  display (`matchedTransitionSource` + `navigationTransition(.zoom)`, Targets and Tonight's top targets); a light
  tick each hour on the map's time scrubber; the verdict card fading in. No `withAnimation` elsewhere.
- **Loading and empty states (D2).** `TargetRowPlaceholder` (Targets and Tonight while the first ranking runs) and
  `VerdictCardPlaceholder`, both redacted; `ContentUnavailableView` with one action for no plan (build / by hand),
  no key ("Open Settings", `AppModel.requestOpenSettings()` shows the Settings sheet) and no forecast ("Refresh now").
- `navigationTransition(.zoom)` inside a `navigationDestination`, `sensoryFeedback` with a condition and
  `contentTransition(.numericText(value:))` compile on the iOS 27.2 SDK (check-only branch, run 234).
- Fix found in the simulator (commit "PR 8 fix"): the empty Plan screen's two buttons are ordinary rows under the
  `ContentUnavailableView` (its `actions:` inside a List row squeezed them to one letter a line); Settings summaries
  were shortened to fit one line.
- Seen rendered on the check-only branch (runs 236, 241, 242, outer display): Settings top level and its Forecast,
  Ranking, Plans and Rigs pages, the method note page, placeholder rows, the empty Plan and no-key states. Not seen:
  motion and touch feedback (stills only), the inner display, the phone.

## 2026-12-21 — Part 9: one Framing section with a nudge (Jake, same day)
Jake on build 250.1: "a redundancy of the framing screen and the group framing. Surely this can be condensed into
one section. Also the ability to move the framing slightly without having to go back to the big map would be
awesome." Approved as a part 9 after the audit build's part 8 ("Plan sounds good. Go ahead").
- **One section.** `Sources/App/FramingSection.swift` replaces `FramingPreview`, the "Recommended framing" and the
  "Trade-off framing" sections and their two coordinate sections. A segmented choice (Target, Group, Trade-off; only
  the centres the group has) picks where the single frame starts; one real-sky preview (`FramingSkyView`, or
  `FramingSchematic` until the sky pack is in) shows it; the sentence above it is the group's own while the frame
  sits on a group centre, and what the frame holds otherwise. Neighbours the centred frame holds whole and this one
  does not are the orange outlines (the trade-off's drops, and anything a nudge pushes out).
- **Nudge.** Four arrows move the frame on the sky (the left arrow is east, as on the north-up preview) by
  `FrameNudge.step`: 2% of the short side in whole arcminutes (4′ on the FRA400, 1′ on the RC6); holding an arrow
  repeats. "Moved 8′ north-east of the group centre" and Reset under them. Choosing another centre drops the nudge.
- **One set of actions**, all on the centre shown: Frame on map (a planned mosaic keeps its grid while the frame
  here is untouched), "Add to plan with this centre" / "Use this centre in the plan" / "Centre the plan's frame on
  the target" (only when it would change something; `PlanEntry.centre`, as the group centres already did), and one
  "Frame centre for the ASIAIR" coordinate section when the centre is off the target.
- The section opens on the plan's saved centre for the target (`FrameNudge.choice(for:)`: a group centre if it is
  one, otherwise the target moved by the difference).
- "Also in this field" (`FieldNeighboursSection`) is now the list and the no-centre line only.
- Core: `PlannerCore/Imaging/FrameNudge.swift` (`FramingChoice`, `FramingContents`, `FrameNudge`). The contents
  check only the group's listed neighbours (those in frame on one of its three centres), which is enough for small
  moves; whole uses the same 3% edge margin as the group centres.
- Tests: `FrameNudgeTests` (6); 437 core tests pass on Linux. Launch argument `-framingChoice <base>:<east>:<north>`
  for screenshots (with `-fieldScene <id>` or `-framingScene <id>`).
- Not compiled on the Mac or seen yet when this was written.


## 2026-12-21 — The background behind the lists (Jake, after the audit build)

Jake: the background "is currently just black … it just feels very flat and undynamic"; a dark grey or "something
that isn't a single block of color", no picture in mind. So four styles to choose from on the phone, in Settings,
Appearance (a tenth Settings row): **Black** (the system's look, untouched), **Graphite** (one even dark grey),
**Twilight** (deep blue at the top fading to near black, with a soft lighter patch) and **Starfield**
(a darker sky with 181 faint fixed stars; 161 and about 15% brighter on build 270.1, then "slightly fainter but
also denser by like 10-15%", Jake). All stay very dark and nothing moves. Starfield is the default:
on build 270.1 it "is what I gravitated towards" (Jake, same day); the other three stay as choices.

- `Sources/App/AppBackground.swift`: `AppBackgroundStyle` (the choice, kept in `UserDefaults` under
  `backgroundStyle` through `@AppStorage`; a look, so not in `PlannerSettings` and not in backups), one drawing
  function for a `Canvas`, `AppBackground`, the `.appBackground()` modifier and the Appearance page with swatches
  (the same drawing at small scale). Colours are `Theme.Backdrop`.
- The drawing is placed in **window** coordinates (the view reads its frame in the global space and shifts the
  canvas), so the two panes of the inner display share one sky and the gradient does not restart in the lower pane.
- `.appBackground()` = `scrollContentBackground(.hidden)` + the canvas as a background that ignores the safe area.
  Every `List` and `Form` carries it (44 sites, added by script right after the closing brace), plus the screens
  that are only a message (`ContentUnavailableView`) and the credits page. The sky map's own sheets (Layers,
  selection, frame panel) keep `Theme.mapSheet`. A new screen needs the modifier or it shows black.
- Grouped lists' rows keep the system's dark grey cards. The Targets list is plain style and its rows were opaque
  black on the phone (build 273.1; Jake asked for the list to let the stars through), so its rows carry
  `.appBackgroundRow()` (a clear `listRowBackground`; the selected row of the two-pane list gets
  `Theme.Backdrop.selectedRow`, since a row background replaces the system's highlight). With Black nothing changes.
- Launch arguments: `-backgroundStyle black|graphite|twilight|starfield`, `-settingsPage appearance`. Scenes
  `bg-*` in `sim_scenes.txt`.
- Not checked on a device before the first TestFlight build: banding of the dark gradient on the phone's display,
  and the Targets list's selection highlight on the inner display.

## 2026-12-21 — AKARI dust gaps filled from Planck (PR 38; framework https://claude.ai/artifact/XMSgd7y9NnDpEWsFY6FAzv)
Jake's screenshot (Map, 13° at Elnath, Dust survey AKARI) showed long parallel dark bands. A read-only review found
them in CDS's own AKARI-FIS/ColorLSN60 tiles: strips with no data along the satellite's scans, 0.24% of the sky,
crowded toward the ecliptic (2.3% of his field). Jake chose "Fill the gaps from Planck", then "Yes, build as framed".
- **Core**: `PlannerCore/Sky/DustGapFill.swift`. `plan` (masks; nil when nothing to repair), `planckLookup` (tile
  pixel → J2000 → galactic → Planck order-3 tile and pixel; `TileOrientation.subPixel` is `rowCol`'s inverse),
  `fill` (in place on RGBA bytes; whole pixels never touched). Constants in the doc comment and the fixture.
- **Tuning beyond the prototype** (measured on the 46 gapped Elnath tiles of the check-only branch): gap margin 6 px
  (4 left a bright fringe of +0.013 strength just outside the strips); strips missing both red and blue are gaps
  (their green runs 11% low); beside a strip, a pixel whose second band is under half what green predicts is carried
  by green alone (removed the hair-thin dark trace; changes 2% of partly missing pixels).
- **App**: `TileLoader.loadAKARI` (AKARI only): decode (`rgba`), plan and lookup in a detached task, Planck tiles
  through the same fetcher and disk cache (24 decoded kept in memory), fill in a detached task, upload
  (`texture(rgba:)`). Cached files stay AKARI's own. Planck fetch failed: `TileLoad.provisional`; the engine draws it
  and loads it again after 20 s (`SkyMapEngine.provisional`). No switch; the About row names the fill.
- **Reference**: `tools/skymap/dust_gap_fill.py` (needs the probe tiles from branch `claude/project-thread-mlp1fd`,
  check only, never merge) writes `Fixtures/sky/dust-gap-fill.json` (128 px patch of AKARI order 4 pixel 1530).
- Tests: `DustGapFillTests` (11). Linux Swift 6.1: one gapped 512 px tile in 91 ms (release, x86).
- Scenes: `elnath-akari` (13°), `elnath-akari-4` (4° at 81.0 +29.7), `cas-akari`, `taurus-akari`.

## 2026-12-22 — Run planner Phase A: Moon rules and sky hours (framework https://claude.ai/artifact/4bMvofg4Zqgm11AkJcS7xd)
Jake asked for a Moon-aware planner of observing runs (2026-12-20) and answered the framework's four cards on
2026-12-21: rule numbers as drafted, every plan obeys the rules, up to four targets a run, all three phases. One PR
per phase: A the rules and the hours the sky allows, B plans obey the rules, C the builder.
- **Rule** (`Planner/MoonRule.swift`): two numbers per filter, the lit fraction the Moon must stay under while it is up
  (0 = Moon down only, 1 = any phase) and the least distance from it. D1, D2 any phase and 30°; UV/IR cut and L-Quad
  under 35% and 60°; IR pass Moon down only. `PlannerSettings.moonRules` (`MoonRules`, saved by filter name; a missing
  filter has its standard rule). Limits, not a sky model. Moon up = apparent topocentric altitude over 0°.
- **Sky hours** (`Planner/SkyHours.swift`): `SkyTrack` = one target on `SeasonSky`'s 10-minute grid (up, degrees from the
  Moon), worked out once; `SkyHours(track:rule:)` = one pass per filter. `SeasonSky.Night` now keeps the Moon's place
  and `darkStart`. The night's one lit fraction is used for all its steps; separations are geocentric, as in
  `NightContext`.
- **Against the prototype** (30 nights from 2026-12-22, home; `MoonRuleTests.matchesThePrototype`): 340 dark hours, 177
  Moon-down, LDN 1622 UV/IR cut 107 (99 Moon-down only, 114 at 50% and 45°), IC 443 D2 214 (196 at 45°, 226 at 20°),
  Sh2-240 D2 213: all within 1.5 hours.
- **App**: Settings, Rigs and filters, Moon rules (`MoonRulesPage`); target page "Next 30 nights" under Season
  (`SkyHoursSection`): one row per filter in the wheel, a calendar (`NightCalendar`, one column per night, dusk at the
  top; shared with Phases B and C) and the picked night's times or the reason it has none (`SkyLimit`).
- Wording rule: "at most", "the sky allows". Never hours a target needs.
- **Linux scratch**: Docker Hub refused manifests now and then (pull limit on the shared address); retrying worked. Swift
  6.1.3, stand-ins for Security and CryptoKit, SkyDataTests cut: 460 pass.
- `-seasonScene <id>` now shows the next 30 nights above the season; `-startTab settings -settingsPage moon`.

## 2026-12-22 — Run planner Phase B: plans obey the Moon rules, order each night, look ahead
**Existing plans change on bright Moon nights** (Jake's answer: every plan obeys the rules). Plans whose targets are all
D1 or D2 and farther from the Moon than the rule time exactly as before (`narrowbandFarFromTheMoonIsUnchanged`).
- **One night of a plan is `PlanNight`** (`Planner/PlanNight.swift`): each entry's filter, its track with the rule applied,
  and the times. It replaces the assembly that stood four times in `publishTonight` and `previewTimings`. The filter
  of the night travels in `EntryTiming.filter`; the app reads it through `filterTonight(_:)`. The old
  `PlanEntry.filterTonight(moonIllumination:)` (narrowband first over half lit) is gone.
- **Rule in the tracks**: `NightTracks.planTracks(moonRules:)` makes a forbidden step worth 0 and not usable; `usableAnyMoon`
  keeps what it was, so an entry the rule leaves too little time says "Too much Moon for its filter", not "Not usable".
  The ranking (Targets, Tonight) has no Moon rule.
- **Filter of a night** (`FilterChoice`): among filters that still want hours, the share of the goal left times the allowed
  time, D1 and D2 steps at half while a broadband filter of the entry could use them. One filter per entry per night.
- **Giving way** (`Planner.givingWay`): in one plan a D1 or D2 step is worth half where a target with a UV/IR cut, L-Quad or
  IR pass filter could use it. Without it a dark nebula gets no hours beside a better-ranked D2 target. Applies to
  the listed order, the chosen order and the times "Build tonight's best plan" shows.
- **`Plan.orderEachNight`** (optional; missing = the listed order): the order comes fresh from `Planner.build` on the plan's
  entries, weighed by `PlanWeight.standingQuality` (rank on a standard moonless night) and hours left. Such a plan stops an
  entry at its goals even when kept for a number of nights; an entry without goals wants everything the span allows
  and gives way as it is served. Switch: Plan tab, More, "Choose the order each night". Off unless switched on.
- **`RunSchedule`** (`Planner/RunSchedule.swift`): the plan over its coming nights on the season grid, no weather, hours carried
  forward night to night. Hours are block time less setup and flip. Against the prototype's sample run (LDN 1622
  84 hours, IC 443 100, Sh2-240 32, 216 in all) it gives 92, 96 and 20, 209 in all, with the same six empty nights and
  ceilings within an hour: blocks here come from the app's planner (an hour at least, its own weights), so the
  sharing differs by a few hours.
- **App**: Plan tab, More, "Look ahead by the Moon" (`Sources/App/RunViews.swift`; hinge split on the inner display); "Keep for"
  goes to 60 nights (`Plan.maxNights`); the widget and the ASIAIR text follow the night's order in a plan that chooses it.
  Run colours `Theme.runColors` (four hues, worst colour-blind pair 11.9 against a target of 8).
- Scenes: `-logbookScene run` seeds the framework's sample run, `-lookAhead 1` opens its look ahead.
- The look ahead waits for the catalog (`model.catalog != nil` in its task id): run 287's scenes opened it before the catalog
  was read and it stayed at "Next 0 nights". Any page that looks targets up once must do the same.

## 2026-12-22 — Tonight's forecast keeps the evening (Jake: "NO-GO, clear from 4:03 AM" after a night he imaged)
**Cause**: Astrospheric answers from about three hours after its model run, so a download at 6:25 AM (06 UTC run) starts at
4:00 AM. It replaced the whole cache, and the verdict counted every dark hour before it as Bad: NO-GO, "clear from" the first
grid step after 4:00, and no cloud bars at all (the bars needed the first and the last dark step covered). Until sunrise
Tonight is still the night just ending, so it shows then, and after any download in the night. The clouds that really came
at 4 AM were a miss by the forecast itself, which had 0%.
- **`Forecast.extended(with:)`**: the hours just before a new download come from the one before it (unbroken run with a cloud
  value, at most 36 hours, same site). `ForecastCache` keeps them in `forecast-earlier.json`; `Entry.forecast` is the joined
  one (verdict, ranking, charts, widget), `Entry.latest` the download alone (Hourly list, raw forecast page). The new
  download wins wherever it has an hour.
- **Nothing kept from before** (new install, new site): `NightVerdict.forecastFrom` is set when the forecast starts more than
  half an hour after dusk. If the unknown hours could have raised the level there is none ("No verdict", with "Forecast
  starts at 4:00 AM; the hours before are unknown"); GO from known hours stands. Hours past the forecast's end still count
  as Bad.
- Bars are drawn for whatever part of the dark window the forecast covers.
- Tests: `ForecastNightTests`, with Jake's morning as the first case.
- The plan name "LBN 797: From 2027-12-21" was typed: the app's own is "Plan from December 21", without a year.

## 2026-12-22 — Run planner Phase C: "Plan a run by the Moon"
Plan tab, New plan menu and the empty state. Three pages (`Sources/App/RunPlannerViews.swift`): rig, span (14, 30, 60
nights) and kinds with a filter each; the candidates per kind, up to four ticked by the app; the run (calendar, both
numbers per target, night by night, empty nights with the best other target and an Add button). Save makes an ordinary
active plan: kept for the span, `orderEachNight` on.
- **`RunKind`** (`Planner/RunKind.swift`): nine kinds. Hydrogen-alpha rich = 50 R or more, measured or published; oxygen and
  sulfur rich = the line tags; dark nebulae with `rankingExtinction` of 1.2 or more. Filters start at D1 (hydrogen, oxygen,
  remnants, planetaries), D2 (sulfur), UV/IR cut (the rest), or the nearest in the wheel. A target of several ticked kinds
  is listed once (`listingOrder`: its own type first, then the rarer line).
- **`RunCandidates`** (`Planner/RunCandidates.swift`): rank on a standard night times the ranking's time factor on the span's
  mean allowed hours. Own targets (shortlist, in progress) first; done and skip left out; an own target no night allows is
  listed last with the reason. The list stops early where no later target can enter it (tested against the full
  list), so 10,800 galaxies cost only the ones near the top.
- **Suggestion**: one per kind, then up to four, by hours added times rank. An hour that n chosen targets could already use
  counts 1/(n+1). The framework's "hours no chosen target uses" was tried first: one circumpolar D1 target (Sh2-174, 340
  of 340 hours) then covered everything and shut the others out. Never two targets closer than the frame's short side.
- **Goals**: an entry takes the hour goals last set for its target and rig when they include the run's filter. The app
  proposes none.
- Scenes: `-runScene setup | targets | run` opens that page with dark nebulae, sulfur rich and remnants ticked.
- **After Jake's first look at Phase B** (2026-12-22): "Look ahead by the Moon" is also a row on the Plan tab, and on Tonight under a
  plan whose target the Moon leaves out (`LookAheadRow`); it stood only in the More menu. The calendar's "Moon up" and
  "Dark" are opaque colours (`Theme.Series.moonUp`, `darkHours`), so the key matches the bars: before, both swatches
  came out the same grey.

## 2026-12-22 — A run's kind can have several filters
Jake: "select supernova remnant and get both d1 and d2 or do a dark nebula with uv ir cut and IR pass".
- **`PlanEntry.filterNames`** (optional, raw values; read as `chosenFilters`): the filters a run chose. `plannedFilters` is what an
  entry is shot with: its hour goals' filters, else the chosen ones, else `filter`. Chosen filters limit `goals` to the
  ones shot here; `hourGoals` keeps the rest, because the target's record copies it.
- **Sharing**: still one filter per target per night. Without hour goals `Plan.share(_:filter:)` favours the filter with
  the fewest hours since the plan began (earlier hours don't count), so they even out over the run, each inside its own
  Moon rule. Goals count instead when the target's record has one for every chosen filter.
- **Hours the sky allows** a candidate are the steps any of its filters may use, each once (`SkyHours(track:rules:)`); the run
  page and the look ahead still list each filter with its own ceiling.
- **App**: the filter menu on the setup page ticks several and stays open; on a narrow row it goes under the kind's name.
  A saved entry with several filters and no goals gets the filter menu and logging row an entry with goals has.

## 2026-12-22: Weather-aware runs, Phase A
Jake: "this needs to be weather aware … I obviously won't be able to observe all of these nights in a row". Framework
https://claude.ai/artifact/TEPrfCTzYs69jtQocWF3cT (three phases; tests of the forecasts and of two against three targets are
in it). His answers: two targets and a standby per new run, a likely finish range past the forecast (Phase B), alerts only when
tonight changes (Phase C).
- **`NightOutlook`** (`Forecast/NightOutlook.swift`): the National Weather Service's mean sky cover over a night's dark hours, as
  Likely (30% or less), Open (31 to 70%), Unlikely (over 70%). None when any dark hour is missing from the file. Checked on
  three years of archived forecasts against airports: five nights ahead 91, 57 and 16% of them were usable.
- **`RunWeather`**: at most six nights from the plan's first. A night is a `forecast` when Astrospheric covers all its dark
  hours, else an `outlook`, and the weather ends at the first night neither covers. The nights after it count as clear.
- **`RunSchedule`**: a forecast night goes through `PlanNight` with its cloud and rain, so its times are the Plan tab's. A
  Likely or Open night is laid out as if clear and shown without times. An Unlikely one has no blocks and adds no hours; what
  it would shoot is in `ifClear`. `emptyNights` counts only nights the sky itself leaves empty, not cloudy ones.
- **Standby** (`PlanEntry.standby`, optional): `PlanNight` times the other entries as if it were not there, then gives it the free
  steps (its filter is picked on those). Otherwise dropped as `.standby`, "not needed". It counts neither for a plan being over
  nor in the header's hours. A plan whose only entry is a standby treats it as a main one.
- **Two targets**: `Plan.maxRunEntries` limits the builder and `RunCandidates.suggestion`; `maxEntries` stays 4 for plans made by hand,
  and saved plans are never trimmed. The suggestion pairs the best dark-sky target with the best one that takes moonlight
  (`MoonRule.takesMoonlight`: the rule allows a Moon three quarters lit), by hours added times rank; with one sort only,
  two of that sort and `pairNote` says why that is weaker.
- `RunCandidates.standbys` ranks targets by the hours the chosen ones leave free (at least an hour every five nights). It is empty when one
  of the chosen can use every dark hour (Sh2-174, circumpolar). It replaces the "fill the empty night" button (`filler`, removed).
- **App**: "Next 6 nights" above the calendar, which starts after them; the look ahead and the run page are laid out again when a
  forecast arrives (`AppModel.weatherKey`). A plan entry's Details make it the standby or a main target.
- Simulator: `-runWeather sample | none`, `-runKinds dark,remnant`.
- Swift on Linux: Docker Hub was rate limited; the same `library/swift` image is on `mirror.gcr.io` without a sign-in.
- **Known difference, left as it is**: on forecast nights a block ends where the target is within 5 degrees of the horizon limit
  (`Planner.shownUsable`, the Plan tab's rule since 2026-12-16); label and calendar nights count down to the limit itself. Sh2-174
  on a fully clear night: 8.3 hours by the forecast, 11.3 by the calendar. Settle it before Phase B replays hours.
- Simulator scenes of build 304.1 looked right (outer display only). Not seen there: the calendar after six weather nights, an
  Unlikely night's "If it clears", the inner display.
- **Goals on every plan entry** (Jake, 2026-12-22: "Where do I adjust hour goals in a plan? Was this accidentally removed?"). The button
  had always been shown only on entries that already had goals, and a run is saved for a number of nights, without any. It now
  stands on every entry. The first goal gives each of the entry's filters one (`PlanEntry.startGoals`), since an entry with goals is
  shot only with the filters that have one; "Remove hour goals" (`clearGoals`) keeps the filters. A new goal starts at the one
  last set for the target, else 10 hours. Jake also missed it in his running plan, which has goals: nothing in the code can clear an
  entry's goals but the editor (`goalsSurviveRuns`), but the whole card was dimmed on a night the entry is dropped, and the row could
  fall back to bare symbols. Now only the top lines dim, the row keeps its words, and the hours themselves open the goals.

## 2026-12-22: Weather-aware runs, Phase B (likely finish)
PR 44 (Phase A) merged. Beyond the six forecast nights the app now says when a run is likely done, by playing it through past
weather. Only for hour goals Jake sets; no recommended hours anywhere.
- **The record** (`Resources/Weather/clear-hours.bin`, 37 KB): `tools/weather/build_clear_hours.py` builds it from NOAA's public hourly
  airport files (bucket `noaa-ghcnh-pds`), 2010 to December 2026. Clear = Providence reports 2 oktas or less, unless Boston and
  Hartford both report 4 or more. Two rows of bits (reported, clear), one per **UTC** hour, behind a JSON header. It agrees with the
  framework's analysis copy to 0.2% of the hours. That copy's README says "UTC minus 5"; its times are UTC (found by shifting:
  at minus 5 a fifth of the hours disagree). Never include fully automated stations: they see no cloud above 12,000 feet.
- **`TypicalWeather`** answers within 100 km of the airport and nowhere else; `TypicalNights` lays the past years over the coming
  365 nights by calendar date (years with nine in ten dark hours reported; nights past the record's end take the year before).
- **`RunFinish`** plays the run through every past year with the app's own planner: `RunSchedule.Stage` holds what no night changes, and its
  `shoot` is the one place a night is laid out, for the look ahead and the replays alike. Forecast nights as they are; Likely =
  clear, Open = that past year's hours, Unlikely = nothing. Nights he skips are drawn by a hash of past year, replay and calendar date
  (four replays a year, one when every clear night is shot), so the range does not jitter from day to day. 10, 50 and 90% of the
  replays; not done before the season's end counts as never. A quarter to half a second in a debug build.
- **Checked against the framework**: the monthly table within a tenth. The 15-hour pair, medians over the twelve months: first night
  12.7 and last 24.4 against 13.8 and 24.2 there. Its targets were not recorded, so the middle depends on the pair chosen (13 to
  18.5 against 19.0). On the same targets the app's planner needs 1 to 4 nights more than the framework's plain rule, which has no
  setup, flips or shortest block.
- **`SeasonPressure`**: in a plan that chooses its order, a moonlight target with an hour goal weighs up to five times as much as the hours
  it still needs near the hours to expect before its season ends (`SkyTrack.seasonEnd`: a week of nights under two hours, so a
  target back in season a year later still has an end). Past that it falls off again, so a hopeless goal takes nothing. Replays, pairs from every
  month, half the clear nights: both reach 20 hours in 64% of runs against 51%, 30 hours in 47% against 32%; the dark-sky target alone
  reaches its own a little less often (95 against 97%, 83 against 90%). Tonight's plan uses it too (`EntryBias.urgency`).
- **Low targets, one rule**: `Planner.trimmed` now trims a block for cloud only, not for a low target, so a block runs to the site's own horizon
  limit on forecast nights as it does on later ones. The Plan tab's blocks for a low target end later than before (Sh2-174 on a clear
  night was 8.3 hours against 11.3).
- **App**: "Likely finish" under the six nights on Look ahead and on the builder's run page (`RunFinishSection`,
  `AppModel+Finish.swift`, last answer kept per plan). A target without a goal has no line; the clear hours to expect stand there
  instead. "Clear nights you shoot" (a quarter, half, three quarters, all) is in Settings, Plans and logging.
- Simulator: `-samplePlan ranges` (the winter run with 12-hour goals), `-settingsPage plans`.

## 2026-12-22: Weather-aware runs, Phase C (steady picks and alerts)
PR 45 (Phase B) merged. Tonight's plan no longer follows every forecast, and the app speaks up only when tonight changes (Jake's card
answer).
- **`TonightPick`** (PlannerCore): what was last published for tonight (targets in order, each one's filter, the hours), kept in
  UserDefaults `tonight.pick`. `TonightPick.publish` is the only way tonight is laid out. The same targets, order and filters get
  fresh hours. Another choice replaces the pick only for 60 usable minutes more (the framework's figure, not tested), or when the
  old one has nothing left to shoot. A change by hand (plan, rig, site, Moon rules, darkness limit, thresholds the planner reads: the
  `edits` text) starts afresh with no alert, and so do newly logged hours and the night's first forecast. From the start of its first
  window the pick is locked, hours and all; one first made after that start still follows forecasts for 15 minutes.
- An entry the pick leaves out while it holds is dropped with `DropReason.pickStands`. "From now" and a launch before the catalog is
  read go around the pick and leave it as it is. "Choose tonight again" in the plan's More menu forgets it. The look ahead uses it for
  its first night (`RunSchedule(tonight:)`) when `applies` holds.
- **`ChangeAlert`**: a changed pick, or GO to NO-GO and back, before dusk, once each. `VerdictSnapshot.call` is the last GO or
  NO-GO, so GO, MARGINAL, NO-GO is one alert and GO, MARGINAL, GO is none. A verdict that moved without a new download (a changed
  threshold) is no alert. The alerts of audit F12 for a moved window and a step to MARGINAL are gone. The one for
  rain that becomes likely was gone too in build 314.2; Jake asked for it back the same day ("Yea bring back the rain alert").
- **Daily messages** end "As of the forecast from 11:00 AM, 5 hours old." The second and third nights' messages now name that
  night's plan too (`feed.nextNights`).
- **`RefreshForecastIntent`** ("Refresh tonight's forecast"): a trial for a Shortcuts automation, not mentioned in the app and with no
  App Shortcut. It counts as a manual refresh in `RefreshPolicy` (same daily limits), does what the background refresh does and
  returns tonight in words, or why no download was made. `AppModel.shared` exists for it.

## 2026-12-22: Layered app icon, widgets in tinted and clear modes (aesthetics audit C5 and G1)
- **Icon**: `Resources/AppIcon.icon` (an Icon Composer folder written by hand: `icon.json`, `Assets/reticle.svg`, `stars.svg`, `glow.png`)
  replaces the flat `AppIcon.appiconset` (in git history). Two groups: the amber reticle in glass over the sky (stars from the old
  icon, the nebula glow). The background is a gradient in `fill-specializations`, darker for the dark style; the `tinted` appearance
  (used for both tinted and clear) has a white reticle and fainter stars. The first group and the first layer in the file are on top.
  XcodeGen takes a `.icon` folder as a resource; `ASSETCATALOG_COMPILER_APPICON_NAME` must equal its name.
- **Seeing it without a phone**: on the Mac runner, `$(xcode-select -p)/../Applications/Icon Composer.app/Contents/Executables/ictool
  AppIcon.icon --export-image --output-file x.png --platform iOS --rendition Default --width 512 --height 512 --scale 1`; the other
  renditions are Dark, TintedLight, TintedDark, ClearLight and ClearDark.
- **Widgets**: on a tinted or clear Home Screen (`widgetRenderingMode == .accented`) iOS removes the background and draws everything
  white, keeping only opacity. `WidgetState.oneColor` turns each colour's meaning into opacity: usable hours are the brightest cloud
  bars, plan blocks and their circles step down together, the now marker stands above the blocks. The verdict, plan names
  and hours per filter are full strength and `widgetAccentable`; Moon, warnings and forecast age step back. On the iPhone the accent group is
  white too, so the opacity does the work, not the modifier. Full colour and the Lock Screen are unchanged.
- A new colour in a widget needs its `oneColor` answer.
- Seen on the Mac runner (run 320, a throwaway harness kept as `icon-widgets/preview-harness.patch` in the project files): the icon in
  all six styles and on the simulator's Home Screen; the small, medium and large widget in full colour and as a white mask over a dark and a
  light ground, which stands in for the system's own drawing. Not seen: real tinted or clear widgets, which need the phone.
- Open, older than this change and not touched: at an assumed 338 x 354 points the large widget with three plan entries is taller than its
  space (top and bottom are cut), and the medium one cuts the end time in "Now NGC 6888 with D1 until 11:...".

## 2026-12-22: Real-sky pictures of targets (aesthetics audit E3; plan https://claude.ai/artifact/HE6kwL1Dvf55SGaV6z4oE9)
- **The pictures** are made once by the `target-images` workflow (`tools/skymap/target_images.py`; how to rebuild and publish:
  `tools/skymap/README.md`) and published as release `targetimages-v1`: `manifest.json`, `thumbs.sqlite` (192 px WebP per target north
  of -35 degrees, plus each page picture's offset, length and checksum) and `banners.bin` (1026 x 480 WebP, end to end).
  Source per target: DSS2 colour photo, or the narrowband packs in red, teal and yellow where a photo barely shows the nebula. Hand
  corrections with their reason: `target_images_overrides.json`. Report and contact sheets: `tools/skymap/out/`.
- **App**: `TargetImageModel` downloads the thumbnails once through `PackStore.install` (resumes, checksum, Wi-Fi unless Storage allows
  cellular), keeps 300 decoded, and fetches a page picture with one HTTP Range request when the page opens. GitHub must answer 206; a
  200 would be the whole file, so it is dropped. Page pictures live in the map's on-demand cache and go oldest first.
- **Views** (`TargetPictureViews.swift`): `TargetThumbnail` (64 points, so the row height did not change; the type glyph moves to its
  corner) and `TargetPageHeader` (name and score on the picture, a tap opens the map). Without a picture both look as before.
- Switch: Settings, Appearance (`targetPictures` in UserDefaults, a look, so not a `PlannerSettings` field). Off keeps the files;
  Storage deletes them and switches the pictures off, or they would come straight back.
- New pictures need a new release tag in `TargetImageRelease`, never a changed file under the old one: phones keep the manifest.
- Seen in the simulator, outer display (run 325): the list with and without pictures, a photo page (M31), a line-colour page (Sh2-240), the
  switch. Longer names are cut a little sooner beside a picture. Not seen: the inner display, fast scrolling, and going offline.

## 2026-12-25: "Tonight" moves on when the dark window ends, not at sunrise
Jake, 6:31 AM: "Morning forecast still doesn't look ahead. It needs to change sooner then sunrise since I'm up before then."
- One rule, `NightTimes.end(limit:)`: the end of the dark window at the Darkness setting (astronomical or nautical dawn), or
  sunrise on a night that never gets that dark. `AppModel.nightDay` reads it, so every screen, the plan, the pick for tonight, the
  alerts, the season and the map move on together. The widgets use `WidgetFeed.end` (`darkEnd ?? sunrise`), the same moment, and have a
  timeline entry exactly then.
- An app that is open at that moment moves on by itself within a minute (`AppModel.followTheNight`); before, only opening it did.
- Logging is not touched: until noon hours go to the night before (`NightMath.logNight`). The label "Last night" and the reminder banner
  on the Plan tab now start when the dark window ends.
- The map follows: from then on it opens at the coming dusk, so the sky of the morning's twilight can't be scrubbed to.
- In that hour and a half the change alert and the pick already belong to the coming night.
- Seen on the phone the same morning: the cloud bars cover the whole night (the fix of 2026-12-22 holds).

## 2026-12-26: Notes on whole nights in the Logbook (Jake: a meridian flip failed while he slept)
- `NightNote` (night, text) in `UserLog.nightNotes`, one per night, for the night and not a target; no hours needed. Change it only
  through `saveNightNote(_:on:replacing:)` and `removeNightNote`. A note saved onto a night that already has one goes below it, so
  nothing typed is lost.
- The saved format stays 2 (a new optional key), so an older build still opens the file; it drops the notes when it next saves.
  Backups carry them.
- `Logbook.nights` now also returns nights with only a note; the totals still count only nights with hours. The hours CSV has a last
  column `night_note` (on every row of the night; a night with only a note is a row with no target).
- Screens (`Sources/App/NightNoteViews.swift`): the Logbook's plus is a menu (Log hours, Add a night note), a night without a note has a
  note button in its header, and the note also shows under that night in each target's record. It opens on `logNight()`, so in the
  morning that is the night that just ended.
