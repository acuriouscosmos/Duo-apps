# Sky map data (Target Planner)

Phase A of the sky map (framework: https://claude.ai/artifact/QGoW2L3XF1AaTYF27zSM8B; handoff:
`apps/TargetPlanner/SKYMAP.md`). Kept apart from `tools/skydata/` so a tile change never triggers `sky-data.yml`,
which rebuilds the catalog.

Run in GitHub Actions (`.github/workflows/sky-tiles.yml`, by hand; the survey hosts are not reachable from the sandbox):
- `tilecodec.py` — the tile format: asinh curve per line, three lines stacked in one 512 x 1536 greyscale image,
  codecs (PNG, greyscale JPEG, AVIF 4:0:0, JPEG XL) through imagecodecs.
- `tiles_probe.py` — stage `probe`: encoding test on ~60 tiles, contact sheets, lookup tables for the survey's 8-bit
  PNG tiles, PNG orientation, the ohs8 check, coverage counts, on-demand survey properties. Stage `finish`: folds in
  the Mac decode check and picks the codec. Output in `out/` (ENCODING.md, encoding.json, lut.json, sheets/, ONDEMAND.md).
- `decode_check.swift` — ImageIO decode, exactness and time per tile on the Mac runner.
- `build_packs.py` — v2 (dot clip): `region` (one order-1 pixel: order 5 clipped per order-3 cell with real
  margins, orders 3–4 as means; order-2 means and probe cells saved for later stages), `base` (orders 0–2 from the
  regions' order-2 means, else the survey's order 2, Finkbeiner hydrogen-alpha south of the survey), `publish`
  (manifest.json, LICENSE-NSNS.txt, `out/PACKS.md`). JPEG 60.
- `dotclip.py` — the dot clip rule, the guard list and the order-3 cell geometry (margins across face edges).
- `dotclip_check.py` — `probe` (sandbox, on the star review's probe cells: tests and the Swift fixture
  `Fixtures/sky/dotclip.json`, `out/dotclip-probe.json`) and `build` (Actions: acceptance tests, sizes, sheets,
  `out/DOTCLIP.md`).

Run in the cloud sandbox (`pip install numpy astropy astropy-healpix`; sources on GitHub):
- `make_fixtures.py` — HEALPix, tile orientation, tangent plane and frame reference values for PlannerCore tests
  (`PlannerCoreTests/Fixtures/sky/`). Re-run after the probe if the pack orientation changes.
- `stars.py` — `Resources/Sky/sky-stars.bin` from HYG v4.1 (to magnitude 9).
- `constellations.py` — `Resources/Sky/sky-constellation-{lines,bounds}.json` from d3-celestial.

Workflow stages (`gh api -X POST repos/<owner>/Duo-apps/actions/workflows/sky-tiles.yml/dispatches -f ref=<branch>
-f inputs[stage]=build`): `probe` (also on a push of the probe's own files to a non-main branch), `build` (shards +
base as artifacts, PACKS.md committed), `publish` with `from_run=<build run id>` (creates the release).

Target pictures (`.github/workflows/target-images.yml`, plan https://claude.ai/artifact/HE6kwL1Dvf55SGaV6z4oE9):
- `target_images.py` — a thumbnail and a page picture for every catalog target north of -35 degrees: DSS2 colour, or
  line colours from the v2 packs where a photo barely shows the target. Stages `photos`, `order6`, `render`.
- `target_images_overrides.json` — corrections by hand: source, field_arcmin, ra, dec per target id.
- `out/TARGETIMAGES.md`, `out/sheets/targets-*.jpg` — sizes, counts per source and contact sheets of the last build.
