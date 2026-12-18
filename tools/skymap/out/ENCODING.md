**Pack size to order 5: about 653 MB with JPEG level 45 (58 KB a tile; ImageIO decodes a tile in 4.7 ms on the Mac runner). Framework noise test: NOT met (median score 2.23).**

- To order 4 with the same setting: 162 MB.
- Too slow to decode on the Mac runner (over 10 ms a tile): AVIF 121 ms, JXL 94 ms.
- Levels that pass the framework's noise test on every tile and line: none, lossless PNG aside.

# Tile encoding test (sky map Phase A)

Written 2026-12-18 04:32 UTC by `.github/workflows/sky-tiles.yml`. 61 NSNS DR0.2 tiles with data (orders 3 to 6; galactic plane, high latitude, ecliptic band), three lines each, stacked 512 x 1536 greyscale on the asinh curve (knee 2 R hydrogen-alpha, 1 R oxygen and sulfur, top 5000 R).

Acceptance (framework): mean size 60 KB a tile or less; codec error in rayleighs under half the tile's own noise on every tile and line; no visible loss on the contact sheets; ImageIO decodes it in under 10 ms a tile on the Mac runner.

How the codec is chosen here: among codecs ImageIO decodes within one code of the encoder's own decoder in under 10 ms a tile, the best-quality level whose packs to order 5 fit about 700 MB (else order 4, Jake's decision 2). The noise test is reported for every level, and the contact sheets are the check by eye.

How the noise test works: each line of each tile is cut into 32 x 32 pixel blocks. In each block the reference is the survey's own noise there (robust spread of neighbour-pixel differences in its float tile, so it follows the brightness) or, where the 8-bit curve's rounding is coarser, that rounding. The codec's error is the RMS difference in rayleighs between the lossy and the lossless 8-bit tile. A tile-line passes when the RMS over its blocks of error / reference is under 0.5. The columns 'Median' and 'Worst' give that score over all tile-lines.

## Every codec level

| Codec level | Mean KB | Order 3 | 4 | 5 | 6 | Tile-lines passing | Median score | Worst | To order 5 | To order 4 |
|---|---|---|---|---|---|---|---|---|---|---|
| png None | 468 | 519 | 515 | 464 | 379 | 183/183 | 0.00 | 0.00 | 5,002 MB | 1,376 MB |
| jpeg 40 | 52 | 47 | 56 | 56 | 48 | 0/183 | 2.34 | 25.84 | 584 MB | 143 MB |
| jpeg 45 **(chosen)** | 58 | 54 | 63 | 63 | 54 | 0/183 | 2.23 | 24.78 | 653 MB | 162 MB |
| jpeg 50 | 64 | 60 | 69 | 68 | 58 | 0/183 | 2.19 | 23.84 | 712 MB | 178 MB |
| jpeg 55 | 69 | 66 | 76 | 74 | 62 | 0/183 | 2.09 | 22.99 | 772 MB | 194 MB |
| jpeg 60 | 76 | 73 | 84 | 81 | 68 | 0/183 | 2.00 | 21.59 | 847 MB | 215 MB |
| jpeg 70 | 96 | 95 | 106 | 100 | 83 | 0/183 | 1.80 | 19.13 | 1,060 MB | 275 MB |
| jpeg 80 | 128 | 132 | 144 | 132 | 106 | 0/183 | 1.52 | 15.56 | 1,403 MB | 375 MB |
| jpeg 90 | 202 | 219 | 229 | 204 | 160 | 0/183 | 1.07 | 9.75 | 2,197 MB | 603 MB |
| jpeg 94 | 267 | 292 | 300 | 269 | 209 | 29/183 | 0.79 | 6.64 | 2,893 MB | 794 MB |
| jpeg 97 | 355 | 387 | 396 | 360 | 284 | 96/183 | 0.48 | 3.66 | 3,860 MB | 1,047 MB |
| avif 40 | 29 | 25 | 31 | 32 | 28 | 0/183 | 2.42 | 23.46 | 328 MB | 77 MB |
| avif 50 | 54 | 55 | 62 | 57 | 44 | 0/183 | 1.90 | 15.98 | 607 MB | 160 MB |
| avif 60 | 86 | 94 | 100 | 87 | 63 | 0/183 | 1.54 | 11.72 | 944 MB | 263 MB |
| avif 70 | 121 | 138 | 144 | 121 | 84 | 2/183 | 1.15 | 8.23 | 1,323 MB | 379 MB |
| avif 80 | 160 | 185 | 190 | 159 | 110 | 26/183 | 0.88 | 5.91 | 1,745 MB | 502 MB |
| avif 88 | 222 | 258 | 261 | 220 | 153 | 75/183 | 0.56 | 3.92 | 2,409 MB | 694 MB |
| avif 94 | 278 | 322 | 324 | 276 | 196 | 118/183 | 0.38 | 2.63 | 3,018 MB | 861 MB |
| jxl 4.0 | 35 | 25 | 34 | 40 | 39 | 0/183 | 2.28 | 22.21 | 396 MB | 85 MB |
| jxl 3.0 | 48 | 38 | 49 | 54 | 50 | 0/183 | 1.98 | 16.34 | 548 MB | 123 MB |
| jxl 2.0 | 78 | 68 | 83 | 87 | 73 | 0/183 | 1.63 | 10.81 | 893 MB | 211 MB |
| jxl 1.5 | 106 | 98 | 118 | 117 | 92 | 0/183 | 1.28 | 8.05 | 1,216 MB | 300 MB |
| jxl 1.0 | 157 | 159 | 181 | 166 | 125 | 10/183 | 0.93 | 5.18 | 1,761 MB | 466 MB |
| jxl 0.6 | 228 | 245 | 259 | 234 | 176 | 68/183 | 0.58 | 3.11 | 2,509 MB | 681 MB |
| jxl 0.3 | 323 | 344 | 358 | 332 | 261 | 129/183 | 0.37 | 1.81 | 3,535 MB | 945 MB |

## ImageIO decode on the Mac runner

| Codec | Decodes | Median ms a tile | Max code diff vs Python | Format |
|---|---|---|---|---|
| png | yes | 13.7 | 0 | 8 bpc, 8 bpp, grey, raw |
| jpeg | yes | 4.7 | 1 | 8 bpc, 8 bpp, grey, raw |
| avif | yes | 121.1 | 1 | 8 bpc, 32 bpp, colour, drawn |
| jxl | yes | 94.1 | 1 | 8 bpc, 8 bpp, grey, raw |

## Format facts

- Tile counts in coverage by order (MOC): 0: 12, 1: 36, 2: 136, 3: 528, 4: 2,016, 5: 8,000, 6: 31,872.
- Survey PNG tiles = FITS tile transformed by (swap, flip columns, flip rows) = (False, False, True); packs are stored the same way, so one orientation serves both: (True, False, False) (hips.tile_rc semantics: swap axes, flip columns, flip rows).
- Curve rounding alone (lossless 8-bit against float), median block score over tiles, in units of noise: halpha nan, oiii nan, sii 0.11.
- Pixels clipped at the bottom code (value below the curve's floor): halpha 0.00%, oiii 0.46%, sii 2.90%.
- ohs8: 0 of 61 tiles exactly equal (R, G, B) = (oiii8, halpha8, sii8); largest difference per line {'oiii': 254, 'halpha': 254, 'sii': 254}.

## Contact sheets

![veil](sheets/veil.png)
![veil-detail](sheets/veil-detail.png)
![sh2-240](sheets/sh2-240.png)
![squid](sheets/squid.png)
![blank](sheets/blank.png)

Lookup tables for the survey's 8-bit tiles: `lut.json`. On-demand survey properties: `ONDEMAND.md`.
