# Sky map — handoff (replaces SKYMAP-PHASE2.md, 2026-12-18)

**Framework (start here):** https://claude.ai/artifact/QGoW2L3XF1AaTYF27zSM8B (Fable 5.2 review, 2026-12-18). It
supersedes the plan doc's pipeline, rendering, filters, framing and phase sections; the plan
(https://claude.ai/artifact/8pbUypKQDpbdzNFUY9PWnU) still stands for survey research and licences. History of earlier
sky work: `NOTES.md` ("Sky map" entries). Each phase starts in a fresh thread from its section below and ends with a
dated NOTES.md entry and an update here.

## Where things stand
- Merged: PRs 8 and 9 (sky Phase 0/1, audit 0–2), PR 10 (audit 3–4, build 135.1).
- Merged: PR 11 (Phase A, tile data; release published), PR 12 (Phase B, map foundation + horizon mode).
- Merged: PR 13 (north-facing start view), PR 14 (Phase C, detail and layers).
- Merged: PR 15 (Phase D, targets on the map).
- Merged: PR 16 (Phase E, photo and dust); audit packages 5–8 (PRs 17, 18).
- Merged: PR 19 (Phase F, framing and mosaics on the map).
- PR 20: Phase G (time scrubber, dusk-or-now default, the Moon), the last framework phase.

## Decisions in force (don't re-ask)
- Jake, 2026-12-17 (framework "Answers"): (1) publish the re-tiled NSNS packs as a public GitHub release on Duo-apps
  with the CC BY-NC-SA notice and survey credit, once tiles pass the encoding check; (2) if order 5 will not fit
  about 700 MB, first download goes to order 4 and order 5 comes by region; (3) line-ratio filters, frame scores,
  custom targets from a pin and the discovery list stay out; (4) order: phases A–E, then audit packages 5–8, then F, G.
- Earlier, still in force: tiles fetched on demand from CDS/simg.de/GAVO and cached; DSS2 colour (default) and
  Pan-STARRS colour; Planck dust + LDN outlines; native Metal; HOO
  default palette, each line has a switch; HYG stars to magnitude 9. One Brightness slider until 2026-12-20, when
  Jake asked for a slider per line and switchable palettes: Brightness stays as the overall slider beside three line
  sliders, and four palettes (HOO default, SHO, Foraxx, "Red, teal, yellow"); see "Palettes and line sliders".
- Nothing is bundled but stars and constellation lines. The base pack (orders 0–2) downloads on first open of the
  Map tab; region packs once on first use; order 6, photos and dust on demand.
- Jake, 2026-12-18 (on build 144): horizon mode (alt-az, zenith up) is the default, "much easier for me to control";
  equatorial (north up) stays as the View switch. Meridian, compass points (spelled out), ground and horizon line,
  and switchable alt-az and equatorial grids came forward from Phase G into the Phase B PR.
- Jake, 2026-12-18 (on build 147): the map opens facing north with the equatorial grid on (`SkyCamera.start`,
  `SkyMapSettings.version` 2 applies it once to older saved maps). The orange line is his Settings horizon (minimum
  altitude, flat 30° by default); green is the true horizon.
- Jake, 2026-12-18, for Phase G (time scrubber): the map opens at the start of astronomical darkness when it is
  earlier than that, otherwise at the current time, with a scrubber to move backward or forward. Built in G
  (`SkyViewpoint.mapTime`, `MapTimeline`).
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

## Phase B — map foundation (PR 12, merged)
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
- Display stretch (rayleighs, black/white/soft) at mid Brightness: hydrogen-alpha 2/800/8, oxygen and sulfur 0.5/80/3, tuned on the
  base pack in Cygnus and Orion. Now `EmissionDisplay.base`; Phase C scales them with Brightness.

## Phase C — detail and layers (PR 14, merged)
What exists now (details in NOTES.md, "Sky map Phase C"):
- PlannerCore `Sky/SkyDetail.swift`: `PackCoverage` (deepest pack order on the phone per order-1 region; survey
  footprint at order 3), `DetailPlan` (detail = first-download region files, orders 3–4; fine = order-5 files; queue
  with the region under the view first, then by distance; `fineQueue` for a view at order ≥ 5), `DetailProgress`,
  `TileCache.victims` (oldest used first under a cap). `Sky/SurveyTiles.swift`: order-6 URLs (GAVO, simg.de),
  `SurveyLUT` (bundled `Resources/Sky/sky-survey-lut.json`, from Phase A's lut.json "rayleigh") remapping survey
  codes onto the pack curve, `EmissionDisplay` (palette per set of lines, Brightness → stretch).
- `SkyMapSettings` gains line switches, brightness, `detailDownload` (notAsked / accepted / everything / declined),
  `cellularPacks`, `surveyDetail`, `cacheCapMB` (fixture `saved/skymap-c.json`; Phase B's `showEmission` is read only).
- App: `TileLoader` keeps readers per region and fetches order 6 (three PNGs, remapped, one slice each);
  `SkyMapEngine.source(for:)` draws survey tile → deepest pack tile for the area → any loaded parent; at most 4
  order-6 tiles in flight, failures retry after 20 s. `SkyMapModel` runs the detail queue (NWPathMonitor: Wi-Fi unless
  cellular is allowed; zooming to order 5 queues that region's order-5 file at the front). `DetailOfferCard`,
  `PackStatusBadge` (detail progress, Wi-Fi wait, survey trouble), `SkyStorageView` (Settings, About, and Layers).
- Scenes: `nan-diag`, `nan-sho` (region packs), `veil`, `veil-oxygen`, `veil-diag` (order 6). Scenes fetch only the packs of the
  region under the camera.
- Left to tune on the Duo: `TileSelector.pixelRule` (1.5) and the Brightness range.

## Phase D — targets on the map (PR 15, merged)
What exists now (details in NOTES.md, "Sky map Phase D"):
- PlannerCore `Sky/MapOverlay.swift`: `MapTargetSet` (off, tonightsBest, all), `MapTargetTier` (selected, planned,
  ranked, other), `MapTargetIndex` (catalog vectors, largest first), `MapOverlay.candidates` (selected and active plan
  always; top 40 ranked; All = at least 24 points across, of `SkyMapSettings.targetKinds`, dark nebulae off by
  default; below the horizon hidden while the ground is on, except the selection; at most 300), `MapOverlay.outline`
  (ellipse on the tangent plane at the position angle, north through east; dashed circle at the major diameter without
  one), `MapOverlay.build` → `OverlayFrame` (items, label rects, star labels, constellation lines in screen points;
  labels greedy without overlap: selected, planned, rank, star names, then the rest by size; 60 names at most),
  `MapOverlay.lines` (great circles, broken behind the view), `NamedStar`, `ConstellationLines`, `MapHitTest` (label
  or marker within 22 points nearest first, then the smallest containing outline; repeat taps cycle; empty sky
  clears), `SkyCamera.showing(_:)` (a third of the narrow side, 1° to 60°). Tests: `MapOverlayTests`.
- `SkyMapSettings` gains `targetSet`, `targetKinds` (stored by name), `showConstellations`, `showStarNames`
  (fixture `saved/skymap-d.json`).
- Bundled: `Resources/Sky/sky-star-names.json` (144 HYG proper names to magnitude 3; `tools/skymap/stars.py`).
- App: `AppModel+SkyMap.swift` (overlay input from rows, the active plan and the catalog; `mapTapped`, `showOnMap`),
  `MapOverlayCanvas` (SwiftUI Canvas over the Metal view; the frame is built in the renderer with the same PlannerCore
  call the tap uses), `MapSelectionPanel` (card: name, kind, line summary, reason, coordinates with J2000/JNow and copy
  buttons, Open page, Plan as mosaic), `MapSearchPanel`, Layers "Targets" section, single-tap recogniser (waits for
  the double tap), `SkyMapModel.selectedID`/`keepVisible`/`show`, Show on map on the target page
  (`openMapRequest` switches tabs).
- Scenes: `nan-targets`, `orion-targets`, `veil-select` (ground off so the run time does not hide targets).
- Not built: Frame on the card (Phase F); favourites (the app has none). Left to tune on the Duo: label density
  (60), the 24-point rule, label width estimate (6.6 points a character, caption font).

## Phase E — photo and dust (PR 16)
What exists now (details in NOTES.md, "Sky map Phase E"):
- PlannerCore `Sky/ImageSurveys.swift`: `ImageSurvey` (`dss2`, `panSTARRS`, `planckDust`: CDS hosts with the
  alaskybis mirror, tile bits, orders drawn, frame, Pan-STARRS south limit −30°, `covers`, `wholeSky`, cache names),
  `SkyFrame` (equatorial, galactic), `PhotoLayer` (none, DSS2 colour, Pan-STARRS colour), `ImageDisplay` (dust
  stretch, tint, opacities). `SkyLayer` gains dss2, panSTARRS, dust. `TileSelector.order(tileBits:)` and
  `visible(toLayer:)` (cone in the survey's frame). `MapOverlay.Input.darkNebulae`. Tests: `SkyLayerTests`.
- `SkyMapSettings` gains `photo`, `photoOpacity` (0.8), `showDust`, `dustOpacity` (0.7), `darkNebulaOutlines`,
  `showsDarkNebulae` (fixture `saved/skymap-e.json`).
- App: `photoFragment` and `dustFragment` in Shaders.metal; `SkyMapEngine.drawImages` (photo, then dust, then emission
  with a max blend), per-layer texture budgets (96 / 64 / 32), meshes in each survey's frame; `TileLoader.loadImage`
  (JPEG → rgba8 through an sRGB context) and `prefetch`; `SurveyTileFetcher.fetch(_:key:)` (same cache);
  `SkyMapModel.imageTrouble` and dust prefetch on first use; Layers "Photo and dust" section; badge; Storage's
  cache section renamed "On-demand tiles"; credits (DSS2, Pan-STARRS, Planck, CDS, Lynds).
- Scenes: `m31-dss`, `m31-panstarrs`, `polaris-dust`, `taurus-photo`, `taurus-dust`, `orion-photo`.
- Dust survey picker (Jake on 160.1): Planck to order 3 (1.7′ pixels, ~5′ beam) or AKARI far-infrared (`akariDust`,
  layer `akari`, ~1′, grainy in faint cirrus); `SkyMapSettings.dustSurvey`. Only Planck is prefetched.
- Photo "NSNS true colour" (Jake, 2026-12-19): the survey's DR0.2 `rgb8` continuum colour tiles from simg.de
  (`ImageSurvey.nsnsColour`, PNG, order 5).
- Left to tune on the Duo: dust stretch and tint, default opacities, whether emission over the photo should be
  dimmer by default.

## Phase F — framing and mosaics on the map (PR 19)
What exists now (details in NOTES.md, "Sky map Phase F"):
- PlannerCore `Sky/Footprint.swift`: `Footprint` (true corners and edge rings of a frame at a long-side position angle
  against local north at its own centre; `frames` for a grid, numbered in shooting order; `fit` zoom),
  `MapFraming` (target, grid, tapped panel; `centre(view:anchor:)`, `offsetArcmin`, `savedCentre` past 0.1′,
  `planSpec`), `FramingOverlay` (screen polygons, `panel(at:)` nearest centre among containing frames),
  `SkyCamera.placing` (a position under any screen point, either view). `Mosaic.frameCorners` projects `Footprint`
  corners. `MosaicSpec.centreRA`/`centreDec` (optional; `centre`, `centre(for:)`), used for panels, numbers,
  schedules, logging and ASIAIR rows. `CoordinateFormat.position(_:jnow:)`. Tests `SkyFramingTests`, fixture
  `saved/userlog-skymap-f.json`.
- App: `SkyMapModel.framing`, `frameAnchor` (centre; a third down on compact width, above the card's 40% sheet),
  `compactLayout`, `placeFraming`, the framed sky kept under the anchor through resizes, layout changes and horizon
  time steps; preview hooks so fixed views redraw as tiles arrive. `AppModel+SkyMap`: `startFraming` (card, target
  page, mosaic editor; the active plan's grid and moved centre if any), `mapLongPressed` (frame here, or move the
  framing), `recentreFraming`, `addFramingToPlan`, taps pick panels while framing. `MapFramePanel` (+
  `CoordinateCopySection`), framing drawn in `MapOverlayCanvas` (cyan frames, numbers, centre cross).
  `SkySnapshotView` + `FramingSkyView`: real sky in the target page's framing preview and the mosaic editor's
  preview once the base pack is in (they start the map, which downloads it on first use); schematic before.
- Scenes: `frame-nan`, `frame-nan-horizon`, `mosaic-ngc7822` (map), `-framingScene NGC7000`, `-mosaicScene LBN522`.
- Choices Jake may revise: a single frame's moved centre is not saved (plans keep the target's centre; the card says
  copy it or make it a mosaic); while framing, taps inside a frame pick panels and a tap on another target moves the framing onto it; long press frames (no separate pin
  card) and takes the target pressed on, if any; framing isn't saved across launches; the frame colour (cyan).

## Phase G — tonight's sky (PR 20)
What exists now (details in NOTES.md, "Sky map Phase G"):
- PlannerCore `Sky/MapTime.swift`: `MapTimeline` (default = `SkyViewpoint.mapTime`: astronomical dusk while ahead,
  else now; fallbacks nautical dusk, sunset; span sunset → sunrise widened to the default, 12 h about it without
  crossings; `resolve` keeps a scrubbed time only inside the span; 5-minute snap, 15-minute steps; `bands` and
  `light(at:)` as `SkyLight`). `Sky/MapMoon.swift`: `MapMoon` (topocentric J2000 direction, altitude and azimuth,
  radius, illuminated fraction, Sun direction; of-date Meeus positions precessed back, nutation and aberration left
  out), `MoonDisc` (screen disc, bright limb from projecting a point toward the Sun, lit polygon with area k of the
  disc). `SkyMapSettings.showMoon` (default on). Tests `SkyTimeTests`.
- App: `SkyMapModel.timeline`, `scrubbedTime` (not saved), `scrub(to:)`, `moon`, `showTimeBar`; `MapTimeBar`
  (clock button in `MapControls`, track with light bands, Moon line, 15-minute steps, back to default); Moon in
  `MapOverlayCanvas` (hidden below the horizon with the ground on); Layers "Moon".
- The framework's "altitude 30° line" is the orange horizon-profile line (flat 30° by default); no second line.
- Scenes: `moon` (scrubbed to the Moon's highest time tonight, facing it, bar open), `moon-close` (disc at 2°).
- Choices Jake may revise: span sunset to sunrise only (no daytime); scrubbed time not saved across launches; Moon
  drawn at least 7 points across; the dark side faintly filled; no Sun or daylight sky.

## v2 packs — star specks removed (dot clip, 2026-12-20)
Review https://claude.ai/artifact/QXPoc9CLT13Fbhqiqv4ULL (section "Build framework for option B"); details in NOTES.md.
- NSNS subtracts stars only to Gaia G 16, so fainter stars stay as ~1 px dots (Halpha/SII). The dot clip
  (`tools/skymap/dotclip.py`, Swift `PlannerCore/Sky/SpikeClip.swift`): per pixel, the medians of the 4 neighbours
  at ±1, ±2 px along rows, columns and both diagonals; above the largest median by max(thr, 3 %) → that median;
  below the smallest → that one; 3 passes; thr 0.3 R Halpha/SII, 0.1 R OIII; NaN untouched and never a neighbour.
  Guard list: catalog targets under 1′ and planetary nebulae under 2′ (4,486), a disc of radius max(0.75 × size,
  30″) left alone.
- Packs: release `skytiles-nsns-dr0.2-v2`, same files and orders as v1. Clip at order 5 per order-3 cell with 8 px
  real neighbour margins (across face edges); orders 4–0 are means; JPEG 60. Acceptance report `out/DOTCLIP.md`.
- App: on-demand order-6 survey tiles clipped after the LUT, in a detached task (`SurveyTileClip.codes`, edges
  reflected per tile); Storage switch "Remove star specks from emission layers" (`removeStarSpecks`, on;
  settings version 3). v1 files stand in until the v2 file of the same name verifies, then are deleted
  (`PackMigration`, from draft PR 23). Scenes `dotclip-veil(-off)`, `dotclip-sh2-240`, `dotclip-blank`,
  `dotclip-corner`.
- Display: `SpeckTone` takes out the wider (30–40″) sulfur and oxygen star residues at orders 5–6 (SpikeClip with the
  ring at 3–4 px, high side, two passes, guard list; Storage switch "Tone down sulfur and oxygen specks", on).
  Reference `tools/skymap/speck_tone.py`.
- Not done: bright-star rings/discs (mostly OIII), the survey's mottled noise (not removable without flattening
  faint nebulosity), order 6 in packs.

## Palettes and line sliders (2026-12-20)
Framework https://claude.ai/artifact/1AXubeg3jqwagQSzofidpY (Jake: "Yes, build as framed"). No pack or tile change.
- Line sliders: `SkyMapSettings.hydrogenLevel/oxygenLevel/sulfurLevel` (0…1, middle 0.5), same law as Brightness;
  total gain = overall × line (1/16 to 16), `EmissionDisplay.stretch(_:brightness:level:)`. One set for all palettes.
  Row caption `EmissionDisplay.caption` ("×2.0, from 0.35 rayleighs"). Reset brightness puts all four at the middle.
- Palettes: `EmissionPalette` (hoo, sho, foraxx, redTealYellow) and `EmissionMixing` (PlannerCore,
  Sky/EmissionPalette.swift). Fixed palettes are matrices; Foraxx is the published PixelMath formula
  (p = O^(1−O), q = (OH)^(1−OH); R = pS + (1−p)H, G = qH + (1−q)O, B = O; sulfur off: R = H). Rules: picking a palette
  switches its lines on (HOO: sulfur off); one line alone keeps its own colour; HOO never draws sulfur; Foraxx without
  hydrogen-alpha or oxygen draws the two lines left in SHO channels. `EmissionMixing.colour` is the CPU twin.
- Shader: `EmissionUniforms.mode` (x: Foraxx, y: sulfur on) at the end of the struct in both Swift and Metal. In
  Foraxx mode the colour uniforms are one-hot selectors so the existing sum gives (H, O, S) in slice order.
- Layers: Emission lines first (palette 2 × 2 grid with dots, a row per line, Brightness (all lines), Reset
  brightness, footer in words). The outer-display sheet has `.presentationContentInteraction(.scrolls)` for Layers only.
- skymap.json: `palette`, `hydrogenLevel`, `oxygenLevel`, `sulfurLevel`; no palette saved → SHO if sulfur is on, else
  HOO; version stays 3. Tests `SkyPaletteTests`; scenes `palette-veil-*`, `levels-nan-sho`, `layers-emission`.
- Found in the framework: true Foraxx shows sulfur only where oxygen is bright (pink to white) on NSNS; the fixed
  "Red, teal, yellow" gives the yellow sulfur look. Its colours (hydrogen 1, 0.1, 0; oxygen 0, 0.65, 1; sulfur
  0.45, 0.6, 0) are constants to retune after a look on the phone.

## Working constraints
- The sandbox reaches GitHub (raw files, PyPI) but no survey host: survey work runs in `sky-tiles.yml`. HEALPix
  fixtures, stars and constellation files are made in the sandbox.
- `sky-data.yml` rebuilds the catalog; tile work must never trigger it (its push filter is `tools/skydata/*.py`).
- Tiles never go in git; packs live on the release. Keep logs filtered.
