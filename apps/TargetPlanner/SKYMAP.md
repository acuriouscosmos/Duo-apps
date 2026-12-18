# Sky map — handoff (replaces SKYMAP-PHASE2.md, 2026-12-18)

**Framework (start here):** https://claude.ai/artifact/QGoW2L3XF1AaTYF27zSM8B (Fable 5.2 review, 2026-12-18). It
supersedes the plan doc's pipeline, rendering, filters, framing and phase sections; the plan
(https://claude.ai/artifact/8pbUypKQDpbdzNFUY9PWnU) still stands for survey research and licences. History of earlier
sky work: `NOTES.md` ("Sky map" entries). Each phase starts in a fresh thread from its section below and ends with a
dated NOTES.md entry and an update here.

## Where things stand
- Merged: PRs 8 and 9 (sky Phase 0/1, audit 0–2), PR 10 (audit 3–4, build 135.1).
- Phase A (tile data) is PR 11; release published. See its section. Phases B to G follow, one PR each.

## Decisions in force (don't re-ask)
- Jake, 2026-12-17 (framework "Answers"): (1) publish the re-tiled NSNS packs as a public GitHub release on Duo-apps
  with the CC BY-NC-SA notice and survey credit, once tiles pass the encoding check; (2) if order 5 will not fit
  about 700 MB, first download goes to order 4 and order 5 comes by region; (3) line-ratio filters, frame scores,
  custom targets from a pin and the discovery list stay out; (4) order: phases A–E, then audit packages 5–8, then F, G.
- Earlier, still in force: tiles fetched on demand from CDS/simg.de/GAVO and cached; DSS2 colour (default) and
  Pan-STARRS colour; Planck dust + LDN outlines; native Metal; equatorial north-up default with an alt-az toggle; HOO
  default palette, each line has a switch and there is one Brightness slider; HYG stars to magnitude 9.
- Nothing is bundled but stars and constellation lines. The base pack (orders 0–2) downloads on first open of the
  Map tab; region packs once on first use; order 6, photos and dust on demand.
- Stereographic projection only; no map rotation (north or zenith up). Inner display: full-window map across the
  hinge, a panel takes the other half only while something is selected. The tap rule lives in PlannerCore.

## Phase A — tile data (this PR)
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

## Phase B — map foundation (next)
Framework "Module structure", "Renderer design", "Phases" row B and "Test strategy". Read the Phase A facts above
first (tile format, orientation, curve, pack schema, manifest). The codec test (ImageIO decodes one sample of the
chosen codec) moves into PlannerCore tests with a sample tile from `tools/skymap/out/`.

## Phases C to G
See the framework's "Phases" table. Notes: Phase D carries the audit's gate (outlines line up with nebulae); Phase F
absorbs audit B17 (true mosaic frames); Dobashi joins E only if a source is reachable from CI.

## Working constraints
- The sandbox reaches GitHub (raw files, PyPI) but no survey host: survey work runs in `sky-tiles.yml`. HEALPix
  fixtures, stars and constellation files are made in the sandbox.
- `sky-data.yml` rebuilds the catalog; tile work must never trigger it (its push filter is `tools/skydata/*.py`).
- Tiles never go in git; packs live on the release. Keep logs filtered.
