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
- `scripts/asc_prepare.py` — registers bundle ID, checks the App Store Connect app record exists
- `scripts/sim_screenshot.sh` — iPhone Duo simulator screenshot when the runner's Xcode has one
- `.github/workflows/build.yml` — runner `xcode-27`; unsigned simulator build always;
  TestFlight upload on push to main / manual run when secrets exist

Bundle ID = `io.github.<owner>.<AppFolder>`; build number = `run_number.run_attempt`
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

## Signing
Archive is ad-hoc signed (no registered devices needed); export re-signs for App Store via
cloud signing with the API key. This works as of 2026-12-05.

## Signing fallback
If cloud signing fails ("Cloud signing permission error"), switch to fastlane match with a
private certs repo.
