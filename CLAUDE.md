# Duo-apps — notes for Claude

iPhone apps for **iPhone Duo**, written by Claude, built entirely in GitHub Actions
(no local Mac). Jake tests on-device via TestFlight.

## Layout
- `apps/<Name>/project.yml` — XcodeGen spec (the .xcodeproj is generated in CI, never committed)
- `apps/<Name>/Sources`, `Resources` (asset catalog incl. 1024 px AppIcon — required for upload)
- `apps/<Name>/ExportOptions.plist` — app-store-connect + upload
- `scripts/asc_prepare.py` — registers bundle ID, checks the App Store Connect app record exists
- `scripts/sim_screenshot.sh` — iPhone Duo simulator screenshot when the runner's Xcode has one
- `.github/workflows/build.yml` — runner `xcode-27`; unsigned simulator build always;
  TestFlight upload on push to main / manual run when secrets exist

Bundle ID = `io.github.<owner>.<AppFolder>`; build number = `run_number.run_attempt`.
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
- Display sizes (Xcode 27.2 simulator, 3x): outer 1398×2034 px = 466×678 pt;
  inner 2007×2853 px = 669×951 pt (the 626×890 figure from the panel spec is wrong).
  Confirm on device with DuoStarter's "Copy report".
- Runner has Xcode 27.0–27.2; the workflow selects the newest (27.2, iOS 27.2 SDK).
  The Duo simulator needs the device-specific runtime (iOS-27-2-iPhone19-4); boot+launch ≈ 7 min.

## Signing
Archive is ad-hoc signed (no registered devices needed); export re-signs for App Store via
cloud signing with the API key. This works as of 2026-12-05.

## Signing fallback
If cloud signing fails ("Cloud signing permission error"), switch to fastlane match with a
private certs repo.
