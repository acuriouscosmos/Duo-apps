"""Acceptance tests for the dot clip (sky map packs v2; framework "Build framework for option B",
https://claude.ai/artifact/QXPoc9CLT13Fbhqiqv4ULL, section "Acceptance tests").

    probe  (sandbox or Actions) the review's five test cells (order 6 float tiles + Gaia DR3 stars, from
           tools/skymap/out/starprobe/ on the review branch claude/project-thread-km6m38): tests 1 to 3 for the app's
           route (order 6 through the survey's 8-bit lookup table, each tile clipped alone with mirrored edges) and for
           the pack route (order 5 as 2 x 2 means, clipped on the whole cell); tile-edge differences of the lone-tile
           clip; the Swift fixtures (test 4). Writes out/dotclip-probe.json and PlannerCoreTests/Fixtures/sky/dotclip.json.
    build  (Actions, after the pack build) tests 1 to 3 on the real order-5 tiles of the five cells as the build
           clipped them (probe5-*.npz from the region jobs), test 5 (sizes, from the manifest), the guard list, and
           test 6's sheets (v1 pack tile against v2 pack tile). Writes out/DOTCLIP.md and out/sheets/dotclip-*.png.

Test numbers:
  1. Stack peak at Gaia stars of magnitude 16 to 17 after the clip <= 1.5 x the peak at random positions, each line,
     with the review's two measures (tests_123 says which).
  2. Median change of 64-pixel block means < 1 rayleigh; the worst block is reported.
  3. Bright crests away from stars (the review's crest pixels, see tests_123): median ratio of clipped to survey
     between 0.98 and 1.02.
  4. Swift output equals Python output on the fixtures within 0.001 rayleighs (checked in PlannerCoreTests).
  5. First download at most 250 MB; order 5 at most 25 MB a region on average.
  6. Sheets for the five fields from the built tiles (here) and simulator scenes (sim_scenes.txt).
"""
from __future__ import annotations

import argparse
import io
import json
import logging
import sqlite3
import sys
import urllib.request
from pathlib import Path

import numpy as np

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE.parent / "skydata"))
sys.path.insert(0, str(HERE))

import dotclip as dc  # noqa: E402
import tilecodec as tc  # noqa: E402

log = logging.getLogger("dotclip_check")
REPO = HERE.parent.parent
FIXTURE = REPO / "apps/TargetPlanner/PlannerCore/Tests/PlannerCoreTests/Fixtures/sky/dotclip.json"
LUT = REPO / "apps/TargetPlanner/Resources/Sky/sky-survey-lut.json"
CATALOG = REPO / "apps/TargetPlanner/Resources/targets.sqlite"
FIELDS = {"veil": ("Veil, east (NGC 6992)", 3314), "sh2-240": ("Sh2-240", 6115), "squid": ("Squid (Ou 4) in Sh2-129", 3894),
          "nan": ("North America nebula", 3840), "blank": ("Blank field, high galactic latitude", 2747)}
# Sheet crop centres in the cell's face (x, y) at order 6 (the review's sheet centres, converted from its FITS rows).
CENTRES6 = {"veil": (273, 150), "sh2-240": (723, 620), "squid": (403, 250), "nan": (523, 600), "blank": (523, 500)}
GAIN = {"veil": 1.0, "sh2-240": 1.0, "squid": 3.0, "nan": 0.2, "blank": 1.0}
STRETCH = {"halpha": (2.0, 800.0, 8.0), "oiii": (0.5, 80.0, 3.0), "sii": (0.5, 80.0, 3.0)}   # EmissionDisplay.base
OWN = {"halpha": (1, 0.25, 0.2), "oiii": (0.25, 0.9, 1), "sii": (1, 0.6, 0.2)}               # ownColour
NAMES = {"halpha": "Hydrogen-alpha", "oiii": "Oxygen III", "sii": "Sulfur II"}
V1 = "https://github.com/acuriouscosmos/Duo-apps/releases/download/skytiles-nsns-dr0.2-v1/"


# ---------------------------------------------------------------- probe data

def _unzz(z, key):
    zz = z[key + "_zz"].astype(np.int64)
    d = np.where(zz % 2 == 0, zz // 2, -(zz + 1) // 2)
    a = (np.cumsum(d, axis=-1) * float(z[key + "_step"])).astype(np.float32)
    if key + "_bad" in z.files:
        bad = np.unpackbits(z[key + "_bad"])[:a.size].reshape(a.shape).astype(bool)
        a[bad] = np.nan
    return a


def load_probe(src: Path, slug: str) -> dict:
    """One probe cell at order 6 in face (x, y) layout (1024 x 1024) and its Gaia stars as (x, y, G) in order-6
    pixels. The review stored tiles in FITS orientation (row = 511 - x, col = y), children k at x = k & 1, y = k >> 1."""
    import healpy as hp
    meta = json.loads((src / "fetch.json").read_text())["fields"][slug]
    z = np.load(src / f"{slug}.npz")
    out = {"cell5": meta["cell5"]}
    for ln in tc.LINES:
        m = np.full((1024, 1024), np.nan, np.float32)
        for k, t in enumerate(meta["tiles6"]):
            fits = _unzz(z, f"{ln}_6_{t}")
            xk, yk = k & 1, (k >> 1) & 1
            m[xk * 512:(xk + 1) * 512, yk * 512:(yk + 1) * 512] = fits[::-1, :]
        out[ln] = m
    extra = 3
    bits = 10 + extra
    p = hp.ang2pix(1 << (5 + bits), z["gaia_ra"], z["gaia_dec"], nest=True, lonlat=True).astype(np.int64)
    inside = (p >> (2 * bits)) == meta["cell5"]
    inner = p[inside] & ((1 << (2 * bits)) - 1)
    x, y = dc.deinterleave(inner, bits)
    out["stars"] = np.c_[(x + 0.5) / (1 << extra), (y + 0.5) / (1 << extra), z["gaia_g"][inside]]
    return out


def cell_pixel_ids(cell5: int, order: int) -> np.ndarray:
    """HEALPix nested ids (order + 9) of an order-5 cell drawn at `order` (5 or 6), face (x, y) layout."""
    face = cell5 >> 10
    cx, cy = dc.deinterleave(np.array([cell5 & ((1 << 10) - 1)]), 5)
    n = 512 << (order - 5)
    x0, y0 = int(cx[0]) * n, int(cy[0]) * n
    X, Y = np.broadcast_arrays((x0 + np.arange(n))[:, None], (y0 + np.arange(n))[None, :])
    bits = order + 9
    return (np.int64(face) << (2 * bits)) + dc.interleave(X, Y, bits)


def guard_mask(cell5: int, order: int, guard: dc.Guard) -> np.ndarray:
    import healpy as hp
    near = guard.near(np.array(hp.pix2vec(32, cell5, nest=True)), np.radians(2.0))
    gp = guard.pixels(near)
    ids = cell_pixel_ids(cell5, order)
    return np.isin(ids, gp) if len(gp) else np.zeros(ids.shape, bool)


def survey_8bit(a: np.ndarray, line: str, lut: dict) -> np.ndarray:
    """What the app gets: the nearest code of the survey's 8-bit tiles, back through the lookup table."""
    table = np.asarray(lut[line], dtype=np.float64)
    mono = np.maximum.accumulate(table)
    idx = np.clip(np.searchsorted(mono, np.nan_to_num(a, nan=table[0])), 1, 255)
    lo, hi = mono[idx - 1], mono[idx]
    code = np.where(np.abs(a - lo) <= np.abs(hi - a), idx - 1, idx)
    return table[code].astype(np.float32)


# ---------------------------------------------------------------- tests

def _median7(a):
    from scipy import ndimage as ndi
    return ndi.median_filter(np.nan_to_num(a, nan=float(np.nanmedian(a))), 7)


def _fast_bg(img, k=4, size=9):
    """The review's coarse background: median of k x k block medians (about k * size px wide), bilinear back up."""
    from scipy import ndimage as ndi
    h, w = img.shape
    b = np.nanmedian(img.reshape(h // k, k, w // k, k), axis=(1, 3))
    b = ndi.median_filter(np.nan_to_num(b, nan=float(np.nanmedian(b))), size=size, mode="nearest")
    return ndi.zoom(b, k, order=1, mode="nearest", grid_mode=True)


def peak(hp_img: np.ndarray, r: np.ndarray, c: np.ndarray) -> float:
    """Median over positions of the 3 x 3 maximum (the review's peak_stat)."""
    h, w = hp_img.shape
    r = np.clip(r.astype(int), 1, h - 2)
    c = np.clip(c.astype(int), 1, w - 2)
    idx = np.arange(-1, 2)
    if not len(r):
        return float("nan")
    return float(np.nanmedian(hp_img[r[:, None, None] + idx[None, :, None], c[:, None, None] + idx[None, None, :]]
                              .max(axis=(1, 2))))


def stack_peak(hp_img: np.ndarray, r: np.ndarray, c: np.ndarray, half: int = 10) -> float:
    """Maximum of the central 3 x 3 of the median stack of cut-outs (the review's star stacks)."""
    h, w = hp_img.shape
    r, c = np.floor(r).astype(int), np.floor(c).astype(int)
    ok = (r >= half) & (r < h - half) & (c >= half) & (c < w - half)
    if not ok.any():
        return float("nan")
    idx = np.arange(-half, half + 1)
    cut = hp_img[r[ok][:, None, None] + idx[None, :, None], c[ok][:, None, None] + idx[None, None, :]]
    return float(np.nanmedian(cut, axis=0)[half - 1:half + 2, half - 1:half + 2].max())


def tests_123(raw: np.ndarray, clipped: np.ndarray, stars: np.ndarray, scale: float, border: int,
              rng: np.random.Generator, crests: bool = True) -> dict:
    """Tests 1 to 3 on one line of one cell, with the review's measures. stars: (x, y, G) in order-6 pixels;
    scale = pixels per order-6 pixel. Test 1 compares the stack peak at G 16-17 stars (median stack of cut-outs of
    the image less a coarse background, central 3 x 3 maximum) with the peak at random positions (median of the 3 x 3
    maximum of the image less a 7 px median). Test 3's crests: Gaussian-smoothed (2 order-6 px) image above its 95th
    percentile, more than 2 px from any Gaia star to magnitude 18. crests=False (the blank field, which has none):
    test 3 is reported but not counted."""
    from scipy import ndimage as ndi
    h, w = raw.shape
    sx, sy, g = stars[:, 0] * scale, stars[:, 1] * scale, stars[:, 2]
    sel = (g >= 16) & (g < 17) & (sx > border) & (sx < h - border) & (sy > border) & (sy < w - border)
    rr = rng.integers(border, h - border, 4000)
    cc = rng.integers(border, w - border, 4000)
    bg_raw, bg_clip = raw - _fast_bg(raw), clipped - _fast_bg(clipped)
    m7_raw, m7_clip = raw - _median7(raw), clipped - _median7(clipped)
    out = {"stars_16_17": int(sel.sum()),
           "stack_star_before": stack_peak(bg_raw, sx[sel], sy[sel]), "stack_star_after": stack_peak(bg_clip, sx[sel], sy[sel]),
           "peak_random_before": peak(m7_raw, rr, cc), "peak_random_after": peak(m7_clip, rr, cc),
           "peak_star_after": peak(m7_clip, sx[sel], sy[sel])}
    out["test1_ratio"] = out["stack_star_after"] / max(out["peak_random_after"], 1e-6)
    b = 64
    n = (h - 2 * border) // b
    inner = slice(border, border + n * b)
    bm0 = np.nanmean(raw[inner, inner].reshape(n, b, n, b), axis=(1, 3))
    bm1 = np.nanmean(clipped[inner, inner].reshape(n, b, n, b), axis=(1, 3))
    d = bm1 - bm0
    out["test2_median_block_change"] = float(np.nanmedian(d))
    out["test2_worst_block"] = float(d.ravel()[np.nanargmax(np.abs(d))])
    near = np.zeros((h, w), bool)
    near[np.clip(sx.astype(int), 0, h - 1), np.clip(sy.astype(int), 0, w - 1)] = True
    near = ndi.binary_dilation(near, iterations=2)
    region = np.zeros((h, w), bool)
    region[border:h - border, border:w - border] = True
    sm = ndi.gaussian_filter(np.nan_to_num(raw, nan=float(np.nanmedian(raw))), 2.0 * scale)
    bright = region & np.isfinite(raw) & (sm > np.percentile(sm[region], 95)) & ~near & (np.abs(raw) > 1e-6)
    ratio = clipped[bright] / raw[bright]
    out["test3_bright_ratio_median"] = float(np.median(ratio)) if bright.any() else float("nan")
    out["test3_bright_ratio_p1"] = float(np.percentile(ratio, 1)) if bright.any() else float("nan")
    out["changed_percent"] = float(np.mean((clipped != raw)[region & np.isfinite(raw)]) * 100)
    out["pass"] = bool(out["test1_ratio"] <= 1.5 and abs(out["test2_median_block_change"]) < 1.0
                       and (not crests or 0.98 <= out["test3_bright_ratio_median"] <= 1.02))
    out["test3_applies"] = crests
    return out


def lone_tiles(a: np.ndarray, line: str, guard: np.ndarray | None) -> np.ndarray:
    """Each 512 tile of a canvas clipped alone with mirrored edges (the app)."""
    out = np.empty_like(a)
    for i in range(0, a.shape[0], 512):
        for j in range(0, a.shape[1], 512):
            g = None if guard is None else guard[i:i + 512, j:j + 512]
            out[i:i + 512, j:j + 512] = dc.clip(a[i:i + 512, j:j + 512], line, g, edges="reflect")
    return out


def fixtures(cells: dict, guard_masks: dict) -> dict:
    """Swift fixtures: 64 x 64 crops (row-major), each clipped with mirrored edges (the app's lone-tile rule)."""
    rng = np.random.default_rng(7)
    picks = [("veil", "halpha", 260, 140, False, False), ("veil", "oiii", 260, 140, False, False),
             ("sh2-240", "sii", 700, 600, False, False), ("blank", "halpha", 500, 500, False, False),
             ("nan", "sii", 500, 580, True, False), ("squid", "oiii", 400, 240, False, True)]
    out = {"params": dc.params(), "note": "Generated by tools/skymap/dotclip_check.py probe; inputs are float32 "
           "values, NaN written as null; guard is a list of guarded pixel indices (row * 64 + col).", "cases": []}
    for slug, ln, r0, c0, with_nan, with_guard in picks:
        a = cells[slug][ln][r0:r0 + 64, c0:c0 + 64].astype(np.float32).copy()
        if with_nan:
            a[10:18, 40:52] = np.nan
            a[0, :5] = np.nan
        g = np.zeros_like(a, dtype=bool)
        if with_guard:
            g[20:34, 20:34] = True
            g |= guard_masks[slug][r0:r0 + 64, c0:c0 + 64]
        b = dc.clip(a, ln, g if g.any() else None, edges="reflect")
        one = dc.clip(a, ln, g if g.any() else None, edges="reflect", passes=1)
        enc = lambda v: [None if not np.isfinite(x) else float(str(np.float32(x))) for x in v.ravel()]  # noqa: E731
        out["cases"].append({"name": f"{slug}-{ln}-{r0}-{c0}", "line": ln, "width": 64, "input": enc(a),
                             "guard": [int(i) for i in np.flatnonzero(g)], "expected": enc(b),
                             "expected_one_pass": enc(one), "changed": int(np.sum(np.isfinite(a) & (a != b)))})
        _ = rng
    return out


def run_probe(src: Path, out_json: Path, fixture: Path):
    lut = json.loads(LUT.read_text())["rayleigh"]
    guard = dc.Guard(dc.guard_list(CATALOG), 6 + 9)
    guard5 = dc.Guard(dc.guard_list(CATALOG), 5 + 9)
    rng = np.random.default_rng(1)
    cells, gm6, res = {}, {}, {"order6_app_route": {}, "order5_pack_route": {}, "seams": {}, "guarded_pixels": {}}
    for slug in FIELDS:
        c = load_probe(src, slug)
        cells[slug] = c
        g6 = guard_mask(c["cell5"], 6, guard)
        g5 = guard_mask(c["cell5"], 5, guard5)
        gm6[slug] = g6
        res["guarded_pixels"][slug] = {"order6": int(g6.sum()), "order5": int(g5.sum())}
        for ln in tc.LINES:
            raw = c[ln]
            # App route: survey 8-bit values through the lookup table, each order-6 tile alone, mirrored edges.
            q = survey_8bit(raw, ln, lut)
            app = lone_tiles(q, ln, g6 if g6.any() else None)
            whole = dc.clip(q, ln, g6 if g6.any() else None, edges="nan")
            res["order6_app_route"][f"{slug}/{ln}"] = tests_123(q, app, c["stars"], 1.0, 8, rng, slug != "blank")
            inner8 = np.zeros(raw.shape, bool)
            inner8[8:-8, 8:-8] = True
            edge = np.zeros(raw.shape, bool)
            edge[506:518, :] = True
            edge[:, 506:518] = True
            dif = np.abs(app - whole)
            res["seams"][f"{slug}/{ln}"] = {
                "within_6px_of_inner_tile_edges_max": float(np.nanmax(dif[edge])),
                "within_6px_median_abs": float(np.nanmedian(dif[edge])),
                "pixels_differing_percent_near_edges": float(np.mean(dif[edge] > 1e-6) * 100),
                "elsewhere_max": float(np.nanmax(dif[~edge & inner8])),
            }
            # Pack route: order 5 = 2 x 2 means of order 6, clipped on the cell (edge pixels left out of the tests).
            r5 = dc.mean2(raw)
            c5 = dc.clip(r5, ln, g5 if g5.any() else None, edges="nan")
            res["order5_pack_route"][f"{slug}/{ln}"] = tests_123(r5, c5, c["stars"], 0.5, 8, rng, slug != "blank")
            log.info("%s %s: app %s, pack %s", slug, ln, res["order6_app_route"][f"{slug}/{ln}"]["pass"],
                     res["order5_pack_route"][f"{slug}/{ln}"]["pass"])
    res["all_pass"] = {k: all(v["pass"] for v in res[k].values()) for k in ("order6_app_route", "order5_pack_route")}
    out_json.write_text(json.dumps(res, indent=1))
    fixture.write_text(json.dumps(fixtures(cells, gm6)))
    log.info("wrote %s and %s", out_json, fixture)


# ---------------------------------------------------------------- build report

def _decode_pack_tile(path: Path, order: int, npix: int, layout: dc.Layout) -> dict[str, np.ndarray] | None:
    db = sqlite3.connect(f"file:{path}?mode=ro", uri=True)
    row = db.execute("SELECT data FROM tiles WHERE ord = ? AND ipix = ?", (order, npix)).fetchone()
    db.close()
    if row is None:
        return None
    img = tc.decode_image(row[0], "jpeg")
    return {ln: layout.pack_to_xy(tc.decode_line(p, ln).astype(np.float32)) for ln, p in tc.unstack(img).items()}


def _rgb(a: np.ndarray, ln: str, gain: float) -> np.ndarray:
    b, w, s = STRETCH[ln]
    b, w, s = b / np.sqrt(gain), w / gain, s / gain
    v = np.clip(np.arcsinh(np.maximum(np.nan_to_num(a) - b, 0) / s) / np.arcsinh((w - b) / s), 0, 1)
    return (np.clip(v[..., None] * np.array(OWN[ln])[None, None, :], 0, 1) * 255).astype(np.uint8)


def sheet(path: Path, title: str, grid: list[list[np.ndarray]], cols: list[str], rows: list[str], note: str):
    from PIL import Image, ImageDraw
    W = grid[0][0].shape[1]
    gap, top, head, left = 16, 70, 28, 14
    Wpx = left * 2 + len(cols) * W + (len(cols) - 1) * gap
    Hpx = top + len(rows) * (W + head) + 40
    im = Image.new("RGB", (Wpx, Hpx), "white")
    d = ImageDraw.Draw(im)
    d.text((left, 12), title, fill="black")
    for c, t in enumerate(cols):
        d.text((left + c * (W + gap), 44), t, fill=(50, 50, 50))
    for r, t in enumerate(rows):
        y = top + r * (W + head)
        d.text((left, y + 6), t, fill=(100, 100, 100))
        for c in range(len(cols)):
            im.paste(Image.fromarray(grid[r][c]), (left + c * (W + gap), y + head))
    d.text((left, Hpx - 26), note, fill=(100, 100, 100))
    im.save(path)


def run_build(artifacts: Path, starprobe: Path, release: Path, v1_dir: Path, out_md: Path, sheets: Path):
    st = json.loads((HERE / "out" / "encoding.json").read_text())
    layout = dc.Layout(tuple(st["tile_orientation"]), tuple(st["png_transform_from_fits"]))
    rng = np.random.default_rng(1)
    mb = 1024 ** 2
    m = json.loads((release / "manifest.json").read_text())
    v1 = json.loads((HERE / "out" / "manifest.json").read_text())
    probe_json = HERE / "out" / "dotclip-probe.json"
    probe = json.loads(probe_json.read_text()) if probe_json.exists() else None

    # Tests 1 to 3 on the build's own order-5 floats.
    t123, after_jpeg = {}, {}
    for slug, (title, cell5) in FIELDS.items():
        f = next(artifacts.rglob(f"probe5-{slug}.npz"), None)
        if f is None:
            log.warning("no probe5 file for %s", slug)
            continue
        z = np.load(f)
        stars = load_probe(starprobe, slug)["stars"] if (starprobe / f"{slug}.npz").exists() else np.zeros((0, 3))
        packed = None
        o5 = next((p for p in release.glob(f"region-{cell5 >> 8:02d}-o5.sqlite")), None)
        if o5 is not None:
            packed = _decode_pack_tile(o5, 5, cell5, layout)
        for ln in tc.LINES:
            t123[f"{slug}/{ln}"] = tests_123(z[f"raw_{ln}"], z[f"clip_{ln}"], stars, 0.5, 8, rng, slug != "blank")
            if packed is not None:
                raw = z[f"raw_{ln}"]
                sx, sy, g = stars[:, 0] * 0.5, stars[:, 1] * 0.5, stars[:, 2]
                sel = (g >= 16) & (g < 17) & (sx > 8) & (sx < 504) & (sy > 8) & (sy < 504)
                rr, cc = rng.integers(8, 504, 4000), rng.integers(8, 504, 4000)
                after_jpeg[f"{slug}/{ln}"] = stack_peak(packed[ln] - _fast_bg(packed[ln]), sx[sel], sy[sel]) / max(
                    peak(packed[ln] - _median7(packed[ln]), rr, cc), 1e-6)
                _ = raw

    # Test 5: sizes.
    first = sum(f["bytes"] for f in m["files"] if f["first_download"])
    o5 = [f["bytes"] for f in m["files"] if f["orders"] == [5]]
    v1_first = sum(f["bytes"] for f in v1["files"] if f["first_download"])
    v1_o5 = [f["bytes"] for f in v1["files"] if f["orders"] == [5]]
    o5_avg = (sum(o5) / len(o5)) if o5 else 0
    test5 = first <= 250 * mb and o5_avg <= 25 * mb

    # Guard list and clip numbers from the region jobs.
    guards, guarded, secs, changed, fetched, hosts = set(), 0, 0.0, {ln: [] for ln in tc.LINES}, 0, {}
    for j in artifacts.rglob("region-*.json"):
        s = json.loads(j.read_text()).get("dot_clip", {})
        guards.update(s.get("guards_in_region", []))
        guarded += s.get("guarded_pixels", 0)
        secs += s.get("clip_seconds", 0)
        fetched += s.get("tiles_fetched", 0)
        for ln in tc.LINES:
            if ln in s.get("changed_percent", {}):
                changed[ln].append(s["changed_percent"][ln])
        for h, v in s.get("fetch", {}).get("by_host", {}).items():
            agg = hosts.setdefault(h, {"tiles": 0, "bytes": 0, "seconds": 0.0})
            for k in agg:
                agg[k] += v[k]

    # Test 6: sheets, v1 pack tile (JPEG 45, dots in) against the v2 pack tile (JPEG 60, dots removed).
    sheets.mkdir(parents=True, exist_ok=True)
    made = []
    for slug, (title, cell5) in FIELDS.items():
        region = cell5 >> 8
        new = _decode_pack_tile(release / f"region-{region:02d}-o5.sqlite", 5, cell5, layout) \
            if (release / f"region-{region:02d}-o5.sqlite").exists() else None
        old_path = v1_dir / f"region-{region:02d}-o5.sqlite"
        if not old_path.exists():
            try:
                v1_dir.mkdir(parents=True, exist_ok=True)
                urllib.request.urlretrieve(V1 + old_path.name, old_path)
            except OSError as e:
                log.warning("v1 pack %s: %s", old_path.name, e)
        old = _decode_pack_tile(old_path, 5, cell5, layout) if old_path.exists() else None
        if new is None or old is None:
            continue
        cx, cy = CENTRES6[slug]
        x0 = int(np.clip(cx // 2 - 128, 0, 256))
        y0 = int(np.clip(cy // 2 - 128, 0, 256))
        grid = []
        for ln in tc.LINES:
            row = []
            for t in (old, new):
                crop = t[ln][x0:x0 + 256, y0:y0 + 256]
                row.append(np.kron(_rgb(crop, ln, GAIN[slug]), np.ones((2, 2, 1), np.uint8)))
            grid.append(row)
        p = sheets / f"dotclip-{slug}.png"
        sheet(p, f"{title}: order 5 pack tile {cell5}, 55 arcmin across, drawn 2x, tile orientation (not north up)",
              grid, ["v1 pack (dots in, JPEG 45)", "v2 pack (dots removed, JPEG 60)"], [NAMES[ln] for ln in tc.LINES],
              f"App stretch and colours, brightness x{GAIN[slug]:g}. Both from the packs as the app reads them.")
        made.append(p.name)

    # Report.
    ok123 = t123 and all(v["pass"] for v in t123.values())
    L = [f"**Dot clip build check: tests 1-3 {'pass' if ok123 else 'FAIL'} on the build's order-5 tiles; sizes "
         f"{'pass' if test5 else 'OVER'} (first download {first / mb:.0f} MB, order 5 {o5_avg / mb:.1f} MB a region).**",
         "", f"# Dot clip acceptance tests ({m['tag']})", "",
         "Framework: https://claude.ai/artifact/QXPoc9CLT13Fbhqiqv4ULL (Build framework for option B). Rule and "
         "numbers: `tools/skymap/dotclip.py`; this report: `tools/skymap/dotclip_check.py build`.", "",
         "## Tests 1-3: the build's own order-5 tiles of the five probe cells (floats before JPEG)", "",
         "Test 1 = star stack peak after / random peak after (pass at most 1.5). Test 2 = median change of 64 px block means "
         "(pass under 1 R) and worst block. Test 3 = bright crests away from stars, median clipped / survey "
         "(pass 0.98 to 1.02) and 1st percentile.", "",
         "| Field / line | Stars G16-17 | Star stack peak before → after (R) | Random peak after | Test 1 | After JPEG 60 | "
         "Test 2 median / worst (R) | Test 3 median / p1 | Changed % | Pass |", "|---|---|---|---|---|---|---|---|---|---|"]
    for k, v in t123.items():
        L.append(f"| {k} | {v['stars_16_17']} | {v['stack_star_before']:.2f} → {v['stack_star_after']:.2f} | "
                 f"{v['peak_random_after']:.2f} | {v['test1_ratio']:.2f} | {after_jpeg.get(k, float('nan')):.2f} | "
                 f"{v['test2_median_block_change']:+.3f} / {v['test2_worst_block']:+.2f} | "
                 f"{v['test3_bright_ratio_median']:.3f} / {v['test3_bright_ratio_p1']:.2f}{'' if v['test3_applies'] else ' (no crests, not counted)'} | {v['changed_percent']:.1f} | "
                 f"{'yes' if v['pass'] else 'NO'} |")
    if probe:
        L += ["", "## Tests 1-3 on the review's order-6 tiles (sandbox, `dotclip_check.py probe`)", "",
              f"App route (survey 8-bit values through the lookup table, each order-6 tile clipped alone with mirrored "
              f"edges): {'all pass' if probe['all_pass']['order6_app_route'] else 'NOT all pass'}. Pack route "
              f"(order 5 as means of order 6, clipped on the cell): "
              f"{'all pass' if probe['all_pass']['order5_pack_route'] else 'NOT all pass'}. Full numbers in "
              "`out/dotclip-probe.json`.", "",
              "| Field / line | App route test 1 / 2 / 3 | Pack route test 1 / 2 / 3 | Lone-tile edge: max / median diff (R), % px differing |",
              "|---|---|---|---|"]
        for k in probe["order6_app_route"]:
            a, b, s = probe["order6_app_route"][k], probe["order5_pack_route"][k], probe["seams"][k]
            L.append(f"| {k} | {a['test1_ratio']:.2f} / {a['test2_median_block_change']:+.3f} / "
                     f"{a['test3_bright_ratio_median']:.3f} | {b['test1_ratio']:.2f} / "
                     f"{b['test2_median_block_change']:+.3f} / {b['test3_bright_ratio_median']:.3f} | "
                     f"{s['within_6px_of_inner_tile_edges_max']:.2f} / {s['within_6px_median_abs']:.3f}, "
                     f"{s['pixels_differing_percent_near_edges']:.1f} % |")
    L += ["", "## Test 4", "", "Swift `SpikeClip` against `PlannerCoreTests/Fixtures/sky/dotclip.json` within 0.001 R: "
          "`SkyDotClipTests` in the Mac CI run.", "",
          "## Test 5: sizes", "",
          f"| | v2 (dots removed, JPEG {m['level']}) | v1 (JPEG {v1['level']}) |", "|---|---|---|",
          f"| First download (to order {m['first_download_to_order']}) | {first / mb:.1f} MB | {v1_first / mb:.1f} MB |",
          f"| Order 5, all regions | {sum(o5) / mb:.0f} MB | {sum(v1_o5) / mb:.0f} MB |",
          f"| Order 5, average a region ({len(o5)} regions) | {o5_avg / mb:.1f} MB | "
          f"{(sum(v1_o5) / max(1, len(v1_o5))) / mb:.1f} MB |",
          f"| Largest order-5 region file | {max(o5, default=0) / mb:.1f} MB | {max(v1_o5, default=0) / mb:.1f} MB |",
          f"| Everything to order 5 | {m['bytes_to_order']['5'] / mb:.0f} MB | {v1['bytes_to_order']['5'] / mb:.0f} MB |",
          "", f"Limits: first download at most 250 MB, order 5 at most 25 MB a region on average: "
              f"**{'pass' if test5 else 'over, stop and ask'}**.", "",
          "## Guard list and clip numbers", "",
          f"Guard rule: catalog targets under 1 arcminute, and planetary nebulae under 2, get a disc 1.5 times their "
          f"size across (at least 30 arcseconds radius) where the clip is off. {len(guards)} targets fall in the built "
          f"cells; {guarded:,} order-5 pixels guarded in all.", "",
          f"Pixels changed per line (median over regions): " + ", ".join(
              f"{NAMES[ln]} {np.median(v):.1f} %" for ln, v in changed.items() if v) + ".",
          f"Clip time over all regions: {secs / 60:.0f} min. Order-5 tiles fetched (with neighbour margins): {fetched:,}.",
          "Hosts: " + ", ".join(f"{h} {v['tiles']:,} files, {v['bytes'] / 1e9:.1f} GB" for h, v in hosts.items()) + ".",
          "", "Guarded targets (first 200): " + ", ".join(sorted(guards)[:200]), "",
          "## Sheets", ""] + [f"- `out/sheets/{p}`" for p in made]
    out_md.write_text("\n".join(L) + "\n")
    log.info("wrote %s", out_md)
    return ok123 and test5


def main():
    logging.basicConfig(level=logging.INFO, format="%(asctime)s %(name)s %(levelname)s %(message)s")
    ap = argparse.ArgumentParser()
    ap.add_argument("stage", choices=["probe", "build"])
    ap.add_argument("--starprobe", type=Path, default=HERE / "out" / "starprobe")
    ap.add_argument("--artifacts", type=Path)
    ap.add_argument("--release", type=Path, default=Path("/tmp/release"))
    ap.add_argument("--v1", type=Path, default=Path("/tmp/v1packs"))
    a = ap.parse_args()
    if a.stage == "probe":
        run_probe(a.starprobe, HERE / "out" / "dotclip-probe.json", FIXTURE)
    else:
        run_build(a.artifacts, a.starprobe, a.release, a.v1, HERE / "out" / "DOTCLIP.md", HERE / "out" / "sheets")


if __name__ == "__main__":
    main()
