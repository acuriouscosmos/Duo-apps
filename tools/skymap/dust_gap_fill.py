"""Reference for PlannerCore DustGapFill: fills AKARI's no-data strips from Planck, per AKARI tile.

From the framework prototype (project files sky-map/elnath-bands/fill_prototype.py) with the build's tuning:
both margins 6 pixels, and strips missing both red and blue are filled from Planck (their green runs about 11% low).
Writes the Swift fixture apps/TargetPlanner/PlannerCore/Tests/PlannerCoreTests/Fixtures/sky/dust-gap-fill.json.

Tiles: CDS AKARI-FIS/ColorLSN60 order 4 pixel 1530 and Planck HFI colour order 3, as fetched to the check-only
branch claude/project-thread-mlp1fd (tools/skymap/elnath_probe/tiles). Usage:
    python dust_gap_fill.py <tiles dir> <fixture out>
Needs numpy, scipy, pillow, astropy, astropy-healpix.
"""
from __future__ import annotations

import base64
import json
import logging
import sys
from pathlib import Path

import numpy as np
from PIL import Image
from scipy.ndimage import binary_dilation, gaussian_filter, uniform_filter

log = logging.getLogger("dust_gap_fill")

WT = np.array([0.3, 0.5, 0.2])
AK = (0.12, 0.6, 0.85)      # ImageDisplay.akariDust
PL = (0.06, 1.0, 0.6)       # ImageDisplay.dust (Planck)
MISSING = 8
GAP_GROW = 6
PARTIAL_GROW = 6
RING = 48
RATIO_WINDOWS = (8, 32, 128)
RATIO_COVER = 0.15
LEVEL_WINDOWS = (16, 64, 256)
LEVEL_COVER = 0.08
ATTENUATED = 0.5
ORI = (True, False, False)  # TileOrientation.pack


def alpha(l, s):
    return np.clip((l - s[0]) / (s[1] - s[0]), 0, 1) ** s[2]


def inv_alpha(a, s):
    return s[0] + (s[1] - s[0]) * a ** (1 / s[2])


def brightness(rgb):
    return (rgb / 255.0 * WT).sum(-1)


def deinterleave(inner, bits):
    inner = np.asarray(inner, dtype=np.int64)
    x = np.zeros_like(inner)
    y = np.zeros_like(inner)
    for b in range(bits):
        x |= ((inner >> (2 * b)) & 1) << b
        y |= ((inner >> (2 * b + 1)) & 1) << b
    return x, y


def tile_rc(inner, bits):
    x, y = deinterleave(inner, bits)
    return x, y  # swap, no flips: row = x, col = y


def masks(rgb):
    """gap (bool), partial (0 none, 1 red missing, 2 blue missing), ring (bool)."""
    R, G, B = [rgb[..., k].astype(int) for k in range(3)]
    gap = binary_dilation(G < MISSING, iterations=GAP_GROW)
    r0 = binary_dilation((R < MISSING) & (G >= MISSING), iterations=PARTIAL_GROW)
    b0 = binary_dilation((B < MISSING) & (G >= MISSING), iterations=PARTIAL_GROW)
    gap = gap | (r0 & b0)
    partial = np.zeros(G.shape, np.uint8)
    partial[r0 & ~b0 & ~gap] = 1
    partial[b0 & ~r0 & ~gap] = 2
    valid = ~gap & (partial == 0)
    ring = binary_dilation(gap, iterations=RING) & valid if gap.any() else np.zeros_like(gap)
    return gap, partial, ring


def box(v, w, rad):
    k = 2 * rad + 1
    return uniform_filter(v * w, k, mode="constant"), uniform_filter(w.astype(float), k, mode="constant")


def fill(rgb, planck_l, planck_pixel_width):
    """rgb: uint8 (w, w, 3). planck_l: Planck brightness per pixel (NaN where none) or None.
    Returns (rgb out, report dict)."""
    gap, partial, ring = masks(rgb)
    l = brightness(rgb)
    out = l.copy()
    write = np.zeros(l.shape, bool)
    valid = ~gap & (partial == 0)
    v = rgb / 255.0
    present = {1: WT[1] * v[..., 1] + WT[2] * v[..., 2], 2: WT[0] * v[..., 0] + WT[1] * v[..., 1]}
    other = {1: 2, 2: 0}        # the second band that is there beside green
    green_only = WT[1] * v[..., 1]
    rep = {"gap": int(gap.sum()), "filled": 0, "repaired": 0}
    for kind in (1, 2):
        m = partial == kind
        if not m.any():
            continue
        # Beside a strip the second band can be there but faint (smeared toward the gap): where it is under
        # ATTENUATED of what green predicts from whole pixels nearby, green alone carries the pixel.
        o = v[..., other[kind]]
        ratio = np.full(l.shape, np.nan)
        ratio_g = np.full(l.shape, np.nan)
        expect = np.full(l.shape, np.nan)
        for rad in RATIO_WINDOWS:
            n, w = box(l, valid, rad)
            d, _ = box(present[kind], valid, rad)
            dg, _ = box(green_only, valid, rad)
            do, _ = box(o, valid, rad)
            ok = np.isnan(ratio) & (w > RATIO_COVER) & (d > 0) & (dg > 0)
            ratio[ok] = n[ok] / d[ok]
            ratio_g[ok] = n[ok] / dg[ok]
            expect[ok] = do[ok] / dg[ok]
        mm = m & ~np.isnan(ratio)
        faint = mm & (o < ATTENUATED * np.nan_to_num(expect) * green_only)
        p = np.where(faint, green_only, present[kind])
        r_ = np.where(faint, ratio_g, ratio)
        val = np.where(mm, p * np.nan_to_num(r_), 0)
        up = mm & (val > l)
        out[up] = val[up]
        write |= up
        rep["repaired"] += int(up.sum())
    if gap.any() and planck_l is not None:
        pl = np.where(gap | ring, planck_l, np.nan)
        have = ~np.isnan(pl)
        apl = np.where(have, alpha(np.nan_to_num(pl), PL), 0.0)
        sig = planck_pixel_width / 2
        s = gaussian_filter(apl, sig) / np.maximum(gaussian_filter(have.astype(float), sig), 1e-6)
        wr = ring & have
        diff = np.where(wr, alpha(out, AK) - s, 0.0)
        off = np.full(l.shape, np.nan)
        for rad in LEVEL_WINDOWS:
            n, w = box(diff, wr, rad)
            ok = np.isnan(off) & (w > LEVEL_COVER)
            off[ok] = n[ok] / w[ok]
        off = np.nan_to_num(off, nan=(diff[wr].mean() if wr.any() else 0.0))
        m = gap & have
        a = s + off
        out[m] = np.where(a[m] <= 0, 0.0, inv_alpha(np.clip(a[m], 0, 1), AK))
        write |= m
        rep["filled"] = int(m.sum())
    res = rgb.copy()
    grey = np.floor(np.clip(out, 0, 1) * 255 + 0.5).astype(np.uint8)
    for k in range(3):
        res[..., k][write] = grey[write]
    return res, rep


def planck_lookup(order, ipix, rows, cols):
    """Planck order-3 tile and offset (row * 256 + col) for AKARI pixels (rows, cols) of tile order/ipix."""
    from astropy.coordinates import SkyCoord
    from astropy_healpix import HEALPix
    inner = np.zeros(len(rows), np.int64)
    for b in range(9):  # sub-pixel (x, y) = (row, col); nested index interleaves x (even) and y (odd)
        inner |= ((rows >> b) & 1) << (2 * b)
        inner |= ((cols >> b) & 1) << (2 * b + 1)
    hp = HEALPix(nside=2 ** order * 512, order="nested", frame="icrs")
    lon, lat = hp.healpix_to_lonlat((np.int64(ipix) << 18) | inner)
    hpg = HEALPix(nside=8 * 256, order="nested", frame="galactic")
    idx = hpg.skycoord_to_healpix(SkyCoord(lon, lat, frame="icrs"))
    r, c = tile_rc(idx & 0xFFFF, 8)
    return idx >> 16, r * 256 + c


def main(tiles: Path, out: Path) -> None:
    logging.basicConfig(level=logging.INFO, format="%(message)s")
    order, ipix = 4, 1530
    full = np.array(Image.open(tiles / f"akari-o{order}-{ipix}.jpg").convert("RGB"))
    planck_tiles = {}

    def planck_rgb(tile_ids, offs):
        res = np.zeros((len(tile_ids), 3), np.uint8)
        ok = np.zeros(len(tile_ids), bool)
        for t in np.unique(tile_ids):
            if t not in planck_tiles:
                p = tiles / f"planck-o3-{int(t)}.jpg"
                planck_tiles[t] = np.array(Image.open(p).convert("RGB")).reshape(-1, 3) if p.exists() else None
            if planck_tiles[t] is None:
                continue
            m = tile_ids == t
            res[m] = planck_tiles[t][offs[m]]
            ok[m] = True
        return res, ok

    # Whole tile: the Planck tiles it needs, and a run of the fill for the log.
    gap, partial, ring = masks(full)
    rr, cc = np.nonzero(gap | ring)
    tids, offs = planck_lookup(order, ipix, rr, cc)
    needed = sorted(int(t) for t in np.unique(tids))
    log.info("tile %d/%d: gap %d, partial %d, ring %d pixels; Planck tiles %s",
             order, ipix, gap.sum(), (partial > 0).sum(), ring.sum(), needed)
    rng = np.random.default_rng(7)
    pick = rng.choice(len(rr), 300, replace=False)
    samples = [[int(rr[i]), int(cc[i]), int(tids[i]), int(offs[i])] for i in pick]

    # The patch: 128 x 128 across a gap, a both-missing strip and blue-missing pixels.
    r0, c0, w = 40, 280, 128
    patch = full[r0:r0 + w, c0:c0 + w].copy()
    pr, pc = np.mgrid[r0:r0 + w, c0:c0 + w]
    t2, o2 = planck_lookup(order, ipix, pr.ravel(), pc.ravel())
    prgb, ok = planck_rgb(t2, o2)
    pl = np.where(ok, brightness(prgb.astype(float)), np.nan).reshape(w, w)
    ppw = 2.0 ** (order + 9 - 11)
    filled, rep = fill(patch, pl, ppw)
    bare, rep0 = fill(patch, None, ppw)
    gp, pp, _ = masks(patch)
    log.info("patch: %s; without Planck %s; partial kinds %s", rep, rep0, np.bincount(pp.ravel(), minlength=3))

    def b64(a):
        return base64.b64encode(np.ascontiguousarray(a, np.uint8).tobytes()).decode()

    fixture = {
        "params": {"missing_below": MISSING, "gap_grow": GAP_GROW, "partial_grow": PARTIAL_GROW, "ring": RING,
                   "ratio_windows": list(RATIO_WINDOWS), "ratio_cover": RATIO_COVER,
                   "level_windows": list(LEVEL_WINDOWS), "level_cover": LEVEL_COVER,
                   "attenuated": ATTENUATED},
        "patch": {"source": f"AKARI order {order} pixel {ipix}, rows {r0}-{r0 + w - 1}, columns {c0}-{c0 + w - 1}",
                  "width": w, "planck_pixel_width": ppw, "rgb": b64(patch), "planck_rgb": b64(prgb),
                  "planck_ok": b64(ok.astype(np.uint8)), "expected": b64(filled),
                  "expected_no_planck": b64(bare), "report": rep, "report_no_planck": rep0},
        "lookup": {"order": order, "pixel": ipix, "tiles": needed, "samples": samples},
    }
    out.write_text(json.dumps(fixture, separators=(",", ":")))
    log.info("wrote %s (%d bytes)", out, out.stat().st_size)


if __name__ == "__main__":
    main(Path(sys.argv[1]), Path(sys.argv[2]))
