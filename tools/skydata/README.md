# Sky data jobs

Data work for TargetPlanner's emission-line sky map (plan: https://claude.ai/artifact/8pbUypKQDpbdzNFUY9PWnU).
Runs only in GitHub Actions (`.github/workflows/sky-data.yml`); the survey hosts are not reachable from
Claude's sandbox.

- `hips.py` — HiPS tile fetch/cache, sky position to tile pixel, Finkbeiner map reader.
- `probe.py` — Phase 0 check: servers, tile formats/sizes, tile pixel orientation, NSNS vs Finkbeiner Hα.
- `measure.py` — Hα, [OIII], [SII] inside every emission-type catalog target →
  `tools/catalog/sources/emission-measured.csv` (rayleighs), report in `out/MEASURE.md`.
- `measure_dust.py` — audit D5: Planck 857 GHz dust (CDS FITS HiPS, MJy/sr) inside every dark and reflection
  nebula, with visual extinction on the SFD reddening map's scale → `tools/catalog/sources/dust-measured.csv`,
  report in `out/DUST.md` (tile orientation scores, Lynds class against measured dust).

Sky map tile packs, the encoding test and the bundled star/line files live in `tools/skymap/`
(workflow `sky-tiles.yml`), so that tile work never triggers this catalog workflow.

Data: Northern Sky Narrowband Survey DR0.2 (Ziegenbalg, simg.de; GAVO mirror), CC BY-NC-SA 4.0 —
personal use only. Finkbeiner (2003) Hα composite, ApJS 146, 407. Planck PR2 HFI 857 GHz map (ESA and the Planck
Collaboration) via CDS HiPS; SFD (1998) reddening map via LAMBDA.
