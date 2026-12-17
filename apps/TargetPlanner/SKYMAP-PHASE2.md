# Sky map Phase 2 — handoff (written 2026-12-17)

Start here for the Metal sky map. Plan doc (decisions table, layer list, renderer design):
https://claude.ai/artifact/8pbUypKQDpbdzNFUY9PWnU . History of earlier phases: `NOTES.md` ("Sky map" onward).
Don't re-read the whole plan doc; the parts that matter are summarised below.

## Where things stand
- PR 8 (Phase 0/1) is open on `claude/project-thread-sdmj8o`; Jake merges. Phase 2 starts from main after the merge,
  on a new PR. Last Phase 1 TestFlight: build 120 (one "Brightness" section on the target page).
- Done in Phase 0/1: survey access from CI (GAVO mirror `https://dc.g-vo.org/nsns/q/{halpha,oiii,sii,sn_*}/hips`),
  NSNS FITS tiles are 512² BITPIX −32 in rayleighs, order ≤ 6 (noise maps ≤ 5), equatorial; tile pixel order is
  swap x/y + flip y (`tools/skydata/out/orientation.json`). Per-target measurement is in `targets.sqlite`.
- Python HEALPix helpers exist only for CI (`tools/skydata/hips.py`, healpy). **No Swift HEALPix yet.**
- **Not done from Phase 0:** the tile-encoding comparison (lossless PNG vs HEIC 4:4:4 vs JPEG XL for the packed
  Hα/OIII/SII tile) and real per-tile sizes. `out/REPORT.md` has raw FITS sizes only. Do this first; it sets the
  bundle budget.

## Jake's decisions in force (2026-12-17 cards; don't re-ask)
1. App may fetch survey tiles on demand (CDS, simg.de/GAVO) and cache them.
2. Broadband: DSS2 colour (default) + Pan-STARRS colour, on demand.
3. Dust: Planck layer + LDN/Dobashi outlines (Phase 3, not 2).
4. Bundle emission tiles to order 5 (~400 MB estimate); order 6 + broadband on demand. Tiles stay out of git:
   CI builds them into a GitHub release asset that the app build pulls in.
5. Native Metal renderer (MTKView in SwiftUI, own shaders).
6. Equatorial, north up by default (like the ASIAIR planetarium); alt-az toggle.
Also mine (accepted): HOO default palette, each line switchable with its own opacity; HYG stars to mag 9.
Jake's asks that land on the map: switchable Hα / SII / OIII / broadband layers with visible targets; tap a target to
open its page / copy RA/Dec for manual ASIAIR entry; NSNS order-6 detail as in Stellarium.

## Phase 2 scope and gate (from the plan)
HEALPix module in PlannerCore (tested against astropy-healpix values from CI, as Mosaic was tested against astropy
TAN), Metal renderer, switchable Hα/OIII/SII/broadband layers, stars, constellation lines, catalog outlines,
horizon and visible-tonight markers, pan/pinch/rotate, tap a target → its page. Duo layouts via HingeSplit.
**Gate:** smooth on both displays; labels line up with stars.
Not in Phase 2: line-threshold/ratio filters, dust, time slider (Phase 3); FOV/mosaic frames, framing images
(Phase 4); discovery list (Phase 5).

## Renderer design (plan summary)
- Tile selection (PlannerCore, CPU): view centre/field/rotation → HiPS order with ~1 survey px per screen px →
  visible HEALPix tiles. Pure Swift: ang2pix (nested), tile corners, neighbours.
- Geometry: each tile a 16×16 mesh on its true HEALPix boundary in RA/Dec; vertex shader projects stereographic
  when zoomed out, gnomonic when zoomed in, blended near 20° field.
- Tiles: 512² RGBA, R/G/B = Hα/OIII/SII asinh-encoded from rayleighs with a fixed documented curve (shader decodes
  back to rayleighs so later filters are physical). South of −16°: Hα from Finkbeiner, G/B flagged empty.
  No lossy JPEG (chroma subsampling mixes lines).
- Fragment: decode → palette (HOO default, SHO, Hα only). Lines blend additively, each with its own switch/opacity.
- Stars: instanced point sprites by magnitude, B−V colour (HYG, CC BY-SA 4.0, ~120k to mag 9, ~2 MB binary).
- Overlays (outlines, labels, horizon) in a SwiftUI Canvas on top, using a PlannerCore projection shared with the
  shader so they align and stay tappable.
- Texture cache: fixed texture array (~256 × 512² slots) with LRU, filled on a background Task; disk order:
  bundle → on-demand cache (LRU cap setting, default 500 MB).
- Camera state (centre, field, rotation) lives in the model so the map survives display switches and the brief
  size-class flip while folding.
- Duo: inner display = map on one hinge half, panel on the other (portrait: map top; landscape: map left);
  outer/book posture = full map + bottom sheet; controls inside the safe area (side bar 84 pt).
- Constellation lines / IAU boundaries: source not chosen yet; needs a permissive licence.
- Credit NSNS (CC BY-NC-SA 4.0) and HYG in an About screen; re-tiled tiles stay CC BY-NC-SA.

## Suggested slicing (one PR, several TestFlight checks)
1. CI: `emission-tiles` job in `sky-data.yml` — encoding comparison on real tiles, then build packed tiles to order
   5 as a release asset; record sizes in `tools/skydata/out/`. Check the ~400 MB estimate before bundling it.
2. PlannerCore `HEALPix` + projection + tile selection, with astropy-healpix reference values generated in CI.
3. Metal map tab with Hα only from bundled low orders; pan/pinch; equatorial north-up. First device check.
4. All three lines + palettes, stars, outlines/labels, tap-to-open, horizon, alt-az toggle, on-demand order 6 and
   DSS2/Pan-STARRS with the cache.

## Working constraints
- The sandbox can't reach any survey host; all fetching runs in GitHub Actions. Keep logs filtered (tail/grep).
- Tiles never go in git. App bundle size matters: check the IPA size after the first bundled build.
- Metal shaders compile in the Xcode build on the runner; unit-test the math in PlannerCore, not the shaders.
