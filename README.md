# Duo-apps

SwiftUI apps for iPhone Duo, built in the cloud with GitHub Actions and delivered via TestFlight.

**DuoStarter** — the first app: a layout inspector that shows the live size classes, window size,
safe-area insets and scale, and logs every open / close / rotate / fold. Use **Copy report** to
capture real Duo measurements.

## How builds work
Every push to `main` builds the app for the simulator. Once the four secrets below are set, it also
signs the build and uploads it to TestFlight. You can also run it by hand: Actions → Build → Run workflow.

Secrets (Settings → Secrets and variables → Actions): `APPLE_TEAM_ID`, `ASC_KEY_ID`,
`ASC_ISSUER_ID`, `ASC_KEY_P8`.

The first upload needs an app record: App Store Connect → Apps → + → New App, using the bundle ID
that the workflow logs (`io.github.<owner>.DuoStarter`).
