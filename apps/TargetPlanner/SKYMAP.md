# Sky map — handoff (replaces SKYMAP-PHASE2.md, 2026-12-18)

**Framework (start here):** https://claude.ai/artifact/QGoW2L3XF1AaTYF27zSM8B (Fable 5.2 review, 2026-12-18). It
supersedes the plan doc's pipeline, rendering, filters, framing and phase sections; the plan
(https://claude.ai/artifact/8pbUypKQDpbdzNFUY9PWnU) still stands for survey research and licences. History of earlier
sky work: `NOTES.md` ("Sky map" entries). Each phase starts in a fresh thread from its section below and ends with a
dated NOTES.md entry and an update here.

## Where things stand
- Merged: PRs 8 and 9 (sky Phase 0/1, audit 0–2), PR 10 (audit 3–4, build 135.1).
- Merged: PR 11 (Phase A, tile data; release published).
- Phase B (map foundation) is its own PR. See its section. Phases C to G follow, one PR each.

## Decisions in force (don't re-ask)
- Jake, 2026-12-17 (framework "Answers"): (1) publish the re-tiled NSNS packs as a public GitHub release on Duo-apps
  with the CC BY-NC-SA notice and survey credit, once tiles pass the encoding check; (2) if order 5 will not fit
  about 700 MB, first download goes to order 4 and order 5 comes by region; (3) line-ratio filters, frame scores,
  custom targets from a pin and the discovery list stay out; (4) order: phases A–E, then audit packages 5–8, then F, G.
- Earlier, still in force: tiles fetched on demand from CDS/simg.de/GAVO and cached; DSS2 colour (default) and
  Pan-STARRS colour; Planck dust + LDN outlines; native Metal; HOO
  default palette, each line has a switch and there is one Brightness slider; HYG stars to magnitude 9.
- Nothing is bundled but stars and constellation lines. The base pack (orders 0–2) downloads on first open of the
  Map tab; region packs once on first use; order 6, photos and dust on demand.
- Jake, 2026-12-18 (on build 144): horizon mode (alt-az, zenith up) is the default, "much easier for me to control";
  equatorial (north up) stays as the View switch. Meridian, compass points (spelled out), ground and horizon line,
  and switchable alt-az and equatorial grids came forward from Phase G into the Phase B PR.
- Jake, 2026-12-18 (on build 147): the map opens facing north with the equatorial grid on (`SkyCamera.start`,
  `SkyMapSettings.version` 2 applies it once to older saved maps). The orange line is his Settings horizon (minimum
  altitude, flat 30° by default); green is the true horizon.
- Jake, 2026-12-18, for Phase G (time scrubber): the map opens at the start of astronomical darkness when it is
  earlier than that, otherwise at the current time, with a scrubber to move backward or forward. Until G the
  framework rule stays (now from sunset to sunrise, else the middle of tonight's dark window), which he said is fine
  for now. Change `SkyViewpoint.mapTime` and its test when G lands.
- Stereographic projection only; no map rotation (north or zenith up). Inner display: full-window map across the
  hinge, a panel takes the other half only while something is selected. The tap rule lives in PlannerCore.

## Phase A — tile data (PR 11, merged)
Workflow `sky-tiles.yml` (by hand; also runs the probe on a push of its own files), scripts in `tools/skymap/`
(README there). Results in `tools/skymap/out/`: `ENCODING.md` (first line = the size), `encoding.json`,
`lut.json`, `sheets/*.png`, `ONDEMAND.md`, `PACKS.md`, `manifest.json` (after publishing).
- Tile format: one greyscale 8-bit image 512 wide × 1536 tall, hydrogen-alpha / [OIII] / [SII] stacked top to
  bottom; each line on `code = 16 + 239·asinh(R/knee)/asinh(5000/knee)`, clamped 1–255, 0 = no data, knee 2 R
  hydrogen-alpha and 1 R the others (manifest "curve"). Pixel order = the survey's 8-bit PNG tiles (measured; see
  ENCODING.md "Format facts"), so one orientation serves packs and order-6 PNG tiles.
- Codec and level: see ENCODING.md and the Phase A entry in NOTES.md (the measured outcome and why).
- Packs: SQLite `tiles(ord, ipix, data)` + `meta(key, value)`; `base.sqlite` (orders 0–2, Finkbeiner
  hydrogen-alpha south of the survey), `region-NN.sqlite` (orders 3–4) and `region-NN-o5.sqlite` (order 5) per
  order-1 pixel in coverage. `manifest.json`: curve, codec, orientation, coverage (order-3 pixels), each file's
  bytes and SHA-256, `first_download` per file and `first_download_to_order`.
- Release `skytiles-nsns-dr0.2-v1` (published 2026-12-18; a survey DR1 becomes a new tag, the app changes one
  constant): greyscale JPEG quality 45 (Jake's pick). 780 MB to order 5, 175 MB to order 4; first download = order 4
  (decision 2), order 5 by region. Download URL: `https://github.com/acuriouscosmos/Duo-apps/releases/download/<tag>/<file>`.
- Order 6: the survey's own 8-bit PNG tiles (`dc.g-vo.org/nsns/q/{halpha8,oiii8,sii8}/hips`, simg.de fallback)
  through `lut.json` (rayleighs per code, per line). ohs8 check in ENCODING.md.
- Bundled files (in `Resources/Sky/`, not yet used by code): `sky-stars.bin` (format in `tools/skymap/stars.py`;
  83,479 HYG stars to magnitude 9, 1.0 MB), `sky-constellation-lines.json`, `sky-constellation-bounds.json`,
  `SKY-CREDITS.md`.
- Fixtures for Phase B (`PlannerCoreTests/Fixtures/sky/`): `healpix.json` (astropy-healpix; healpy agrees on all 500
  points), `tiles.json` (tile, x/y, FITS and pack row/col), `tangent.json` (astropy TAN, matches Mosaic.deproject to
  1e-10°; frame corners at declination 0/60/85/−30), `frames.json` (galactic, precession to date).

## Phase B — map foundation (this PR)
What exists now (details and decisions in NOTES.md, "Sky map Phase B"):
- PlannerCore `Sky/`: `SkyFrames` (unit vectors, `SkyMatrix`, galactic, precession and horizon matrices),
  `TangentPlane` (Mosaic.deproject now calls it), `HEALPix` (nested; continuous face position → vector, pixel of a
  vector, boundary, caps), `HiPS` (`TileKey`, `TileOrientation`, `TextureRect` for the ancestor fallback, survey path),
  `SkyProjection` (`Stereographic`, `ViewState`), `SkyCamera` (north up, east left; pan/pinch/zoom solves, limits
  0.25° to 180°), `TileSelector` (1.5-pixel rule, minimum order 1, cone descent, fallback), `EmissionCurve` (manifest
  curve; reuses the app's `EmissionLine` with `packKey`), `TilePack` (`SkyTileRelease`, `PackManifest`,
  `TilePackReader`, `PackStore.install` with resume and SHA-256), `StarCatalog`, `SkyMapSettings` (own file
  `skymap.json`, not PlannerSettings: settings changes re-rank). Not yet: Footprint (F), MapOverlay and MapHitTest (D),
  survey lookup tables for order 6 (C; `lut.json` is in `tools/skymap/out/`), cache eviction (C).
- App `Sources/App/SkyMap/`: `Shaders.metal` (tile pass: r8 texture array, a slice per line, curve and asinh stretch
  in the fragment shader, HOO palette; star points), `SkyMapEngine` (one per process; 96-texture LRU, 17 × 17 meshes,
  draws on demand with presentsWithTransaction), `TileLoader` actor (pack → ImageIO raw grey bytes → texture),
  `TileDownloader` (URLSession transport with Range resume; manifest cached beside the packs), `SkyMapModel` (owned
  by AppModel), `SkyMapView` (MTKView + gestures, flick), `SkyMapScreen` (Map tab; one map view under every layout;
  inner display splits on the hinge only while Layers is open; compact uses a sheet), `MapDiagnosticsCanvas`.
- Settings: Debug, "Map alignment diagnostic"; About, "Sky map credits" (SKY-CREDITS.md).
- Horizon mode (pulled forward from G on Jake's ask): `SkyCamera.mode` (horizon or equatorial; centre is azimuth and
  altitude or J2000 right ascension and declination; every solve takes a `SkyViewpoint`), `SkyViewpoint` (site + map
  time → J2000-to-horizon matrix with precession, no refraction; `mapTime` = now from sunset to sunrise, else the
  middle of tonight's dark window), `SkyGrid` steps, `Compass` words. A Phase B `skymap.json` (no camera mode) resets
  to the start view (facing south, 35° up). App: one full-screen overlay pass (`overlayFragment`) draws ground,
  horizon profile (Settings, Site; shaded band and orange line), horizon line, meridian and both grids per pixel;
  `MapLabelsCanvas` writes North/East/South/West. Readout: azimuth, altitude, J2000 centre, field and map time.
- Screenshot scenes: `-skymapScene whole | nan | nan-diag | orion | south | south-grids | east`;
  `apps/TargetPlanner/sim_scenes.txt`.
- Display stretch (rayleighs, black/white/soft): hydrogen-alpha 2/800/8, oxygen and sulfur 0.5/80/3, tuned on the
  base pack in Cygnus and Orion. Phase C replaces the fixed values with the Brightness slider.

## Phase C — detail and layers (next)
Framework "Phases" row C. Start from: `PackStore.install` (already resumes and verifies one file; add the region
card, progress across files, nearest-first order and the Storage screen), `SkyMapModel.loadPacks` (opens every
verified file; the engine's `maxOrder` follows), `TileSelector` + `PackManifest.covers` (pass `covers` as the
`covered` filter once orders 3+ draw, so tiles outside the survey are not requested), `EmissionCurve` (add the survey
lookup tables from `tools/skymap/out/lut.json` for order 6), `SkyMapEngine.emissionUniforms` (line switches and
Brightness replace `stretch` and `hoo`). On-demand order 6 needs a cache folder (Library/Caches/SkyTiles/) and the
host rules in the framework. Tune `TileSelector.pixelRule` on the Duo.

## Phases D to G
See the framework's "Phases" table. Phase G already has horizon mode, the horizon profile, the meridian and the map
time rule (above); left for G: the altitude 30° line, the time scrubber across tonight and the Moon. Notes: Phase D carries the audit's gate (outlines line up with nebulae); Phase F
absorbs audit B17 (true mosaic frames); Dobashi joins E only if a source is reachable from CI.

## Working constraints
- The sandbox reaches GitHub (raw files, PyPI) but no survey host: survey work runs in `sky-tiles.yml`. HEALPix
  fixtures, stars and constellation files are made in the sandbox.
- `sky-data.yml` rebuilds the catalog; tile work must never trigger it (its push filter is `tools/skydata/*.py`).
- Tiles never go in git; packs live on the release. Keep logs filtered.
