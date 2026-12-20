"""Cleaning probe for the v2 sky map packs (framework: "Build framework: cleaned NSNS packs",
https://claude.ai/artifact/CXd7q6iqxLZd4HcQW8v4F7). Runs in GitHub Actions (sky-tiles.yml, stage clean-probe).

On the order-3 cells holding the Veil (NGC 6992), Sh2-240, the Squid (Ou 4), North America and a blank field, plus
one neighbouring cell in the same base face and one across a face edge (for seams):
  1. Fetch order-6 float tiles of the three lines (simg.de first, GAVO fallback) and time both hosts.
  2. Clean every cell with each setting in clean.SETTINGS.
  3. Acceptance tests: blank-field noise, flux in 64-pixel blocks, bright filaments (mean and width), seams across
     cell and face edges. Choose a setting (clean.PREFERENCE among those that pass).
  4. JPEG: lowest quality in 70..92 whose error stays under half the original noise on 95% of tile-lines; pack
     sizes from the mean bytes per tile and order.
  5. Before and after sheets at 3x zoom.
Writes tools/skymap/out/CLEANING.md, cleaning.json and sheets/clean-*.png.
"""
from __future__ import annotations

import argparse
import gc
import json
import logging
import time
from pathlib import Path

import healpy as hp
import numpy as np
from scipy import ndimage

import clean as C
import tilecodec as tc

log = logging.getLogger("clean_probe")
OUT = C.HERE / "out"
ENCODING = OUT / "encoding.json"

# (slug, title, RA, Dec, lines shown on the sheet)
FIELDS = [("veil", "Veil, east (NGC 6992)", 313.75, 31.6, ["halpha", "oiii"]),
          ("sh2-240", "Sh2-240", 84.75, 27.9, ["halpha", "sii"]),
          ("squid", "Squid (Ou 4)", 317.95, 59.98, ["oiii", "halpha"]),
          ("nan-sii", "North America", 314.7, 44.3, ["sii", "halpha"]),
          ("blank", "Blank field", 180.0, 50.0, ["halpha", "oiii", "sii"])]
LEVELS = [70, 75, 80, 85, 88, 90, 92]
CROP = 200                      # order-6 pixels a side on the sheets, shown 3x
NAMES = {"halpha": "Hydrogen-alpha", "oiii": "Oxygen III", "sii": "Sulfur II"}
COUNTS = {3: 528, 4: 2016, 5: 8000, 6: 31872}      # tiles in coverage per order (encoding.json)
BASE_TILES = 252


# ---------------------------------------------------------------- positions

def position(ra: float, dec: float) -> tuple[int, int, int, int]:
    """Order-3 cell holding a position, and its canvas index (axis 0, axis 1)."""
    ip = hp.ang2pix(C.NSIDE, ra, dec, nest=True, lonlat=True)
    x, y, f = hp.pix2xyf(C.NSIDE, ip, nest=True)
    cell = (int(f) << 6) | int(C.interleave(int(x) >> 12, int(y) >> 12, 3))
    _, x0, y0 = C.cell_origin(cell)
    return cell, int(x) - x0 + C.MARGIN, int(y) - y0 + C.MARGIN, int(f)


def neighbour_cell(cell: int, side: str) -> tuple[int, bool]:
    """The cell across one side (x-, x+, y-, y+) and whether it is on another base face."""
    face, x0, y0 = C.cell_origin(cell)
    mid = C.CELL // 2
    x, y = {"x-": (x0 - 1, y0 + mid), "x+": (x0 + C.CELL, y0 + mid),
            "y-": (x0 + mid, y0 - 1), "y+": (x0 + mid, y0 + C.CELL)}[side]
    xx, yy, ff = C.wrap_face(np.array([x]), np.array([y]), face, C.NSIDE)
    f = int(ff[0])
    if f < 0:
        return -1, True
    return (f << 6) | int(C.interleave(int(xx[0]) >> 12, int(yy[0]) >> 12, 3)), f != face


def cross_face_pair(start: int, coverage: set[int]) -> tuple[int, int, str]:
    """The pair of cells across a base-face edge nearest the start cell (both in coverage)."""
    v0 = np.array(hp.pix2vec(8, start, nest=True))
    best = None
    for c in coverage:
        for side in ("x-", "x+", "y-", "y+"):
            nb, other = neighbour_cell(c, side)
            if other and nb in coverage:
                d = float(np.arccos(np.clip(np.dot(v0, hp.pix2vec(8, c, nest=True)), -1, 1)))
                if best is None or d < best[0]:
                    best = (d, c, nb, side)
    return best[1], best[2], best[3]


# ---------------------------------------------------------------- tests

def hp_noise(a: np.ndarray, valid: np.ndarray) -> float:
    """Robust spread after removing structure larger than about 16 pixels."""
    fill = np.where(valid, a, np.nanmedian(a[valid]))
    hi = fill - ndimage.gaussian_filter(fill, 8)
    v = hi[valid]
    return float(1.4826 * np.median(np.abs(v - np.median(v))))


def flux_test(raw: np.ndarray, cl: np.ndarray) -> dict:
    n = C.CELL // 64
    A = np.nanmean(raw.reshape(n, 64, n, 64), axis=(1, 3))
    B = np.nanmean(cl.reshape(n, 64, n, 64), axis=(1, 3))
    ok = np.isfinite(A) & np.isfinite(B)
    if not ok.any():
        return {"blocks": 0}
    d = np.abs(B - A)[ok]
    tol = np.maximum(0.05, 0.02 * np.abs(A[ok]))
    return {"blocks": int(ok.sum()), "pass_fraction": float(np.mean(d <= tol)), "worst_R": float(d.max()),
            "worst_over_tol": float((d / tol).max())}


def local_floor(a: np.ndarray, block: int = 16) -> np.ndarray:
    """A smooth local background: the 20th percentile in 16-pixel blocks, interpolated."""
    n0, n1 = a.shape[0] // block, a.shape[1] // block
    b = a[:n0 * block, :n1 * block].reshape(n0, block, n1, block).transpose(0, 2, 1, 3).reshape(n0, n1, -1)
    p = np.percentile(b, 20, axis=2)
    full = ndimage.zoom(p, block, order=1, mode="nearest", grid_mode=True)
    return np.pad(full, [(0, a.shape[0] - full.shape[0]), (0, a.shape[1] - full.shape[1])], mode="edge")


def ridge_widths(raw: np.ndarray, cl: np.ndarray, bright: np.ndarray) -> np.ndarray:
    """Width of filaments at their ridge, from the Hessian of each image (Gaussian profile: s^2 = I / |l1|),
    as clean / raw per ridge pixel. Both images get the same light smoothing and the same background."""
    def prep(a):
        return ndimage.gaussian_filter(np.nan_to_num(a, nan=0.0), 0.7)
    r, c = prep(raw), prep(cl)
    bg = local_floor(r)

    def hess(a):
        axx = ndimage.gaussian_filter(a, 1.0, order=(2, 0))
        ayy = ndimage.gaussian_filter(a, 1.0, order=(0, 2))
        axy = ndimage.gaussian_filter(a, 1.0, order=(1, 1))
        tr, det = axx + ayy, axx * ayy - axy ** 2
        l1 = tr / 2 - np.sqrt(np.maximum(tr ** 2 / 4 - det, 0))       # most negative eigenvalue
        return l1, axx, axy, ayy
    l1r, axx, axy, ayy = hess(r)
    l1c = hess(c)[0]
    # Ridge: local maximum across the filament (along the l1 eigenvector), clearly curved.
    vx, vy = axy, l1r - axx
    nrm = np.hypot(vx, vy) + 1e-12
    dx, dy = np.rint(vx / nrm).astype(int), np.rint(vy / nrm).astype(int)
    ii, jj = np.indices(r.shape)
    a1 = r[np.clip(ii + dx, 0, r.shape[0] - 1), np.clip(jj + dy, 0, r.shape[1] - 1)]
    a2 = r[np.clip(ii - dx, 0, r.shape[0] - 1), np.clip(jj - dy, 0, r.shape[1] - 1)]
    ridge = bright & (r >= a1) & (r >= a2) & (l1r < 0) & (l1c < 0) & (r - bg > 0)
    ridge[:8], ridge[-8:], ridge[:, :8], ridge[:, -8:] = False, False, False, False
    if ridge.sum() < 20:
        return np.array([])
    sr = np.sqrt((r - bg)[ridge] / -l1r[ridge])
    sc = np.sqrt(np.clip(c - bg, 0, None)[ridge] / -l1c[ridge])
    ok = np.isfinite(sr) & np.isfinite(sc) & (sr > 0)
    return sc[ok] / sr[ok]


def bright_test(raw: np.ndarray, cl: np.ndarray, pix_noise: np.ndarray) -> dict:
    bright = np.isfinite(raw) & np.isfinite(cl) & (raw > 10 * pix_noise)
    n = int(bright.sum())
    if n < 500:
        return {"pixels": n}
    ratio = float(np.mean(cl[bright]) / np.mean(raw[bright]))
    w = ridge_widths(raw, cl, bright)
    out = {"pixels": n, "mean_ratio": ratio, "ridge_pixels": int(w.size)}
    if w.size:
        out["width_growth_median"] = float(np.median(w) - 1)
        out["width_growth_p90"] = float(np.percentile(w, 90) - 1)
    return out


def seam_test(a_cell: int, a_clean: np.ndarray, b_cell: int, b_clean: np.ndarray, side: str) -> dict:
    """Pixel differences across the shared edge (A's edge pixel against B's own cleaned pixel next to it) against
    the same differences one step inside A; and A's cleaned margin against B's own cleaning there."""
    face, x0, y0 = C.cell_origin(a_cell)
    _, bx0, by0 = C.cell_origin(b_cell)
    M, N = C.MARGIN, C.CELL
    rng = np.arange(M, M + N)
    if side in ("x-", "x+"):
        e = M if side == "x-" else M + N - 1
        o = -1 if side == "x-" else 1
        edge = (np.full(N, e), rng)
        inner = (np.full(N, e - o), rng)
        out = (np.full(N, e + o), rng)
        deep = [(np.full(N, e + o * k), rng) for k in range(1, 9)]
    else:
        e = M if side == "y-" else M + N - 1
        o = -1 if side == "y-" else 1
        edge = (rng, np.full(N, e))
        inner = (rng, np.full(N, e - o))
        out = (rng, np.full(N, e + o))
        deep = [(rng, np.full(N, e + o * k)) for k in range(1, 9)]

    def in_b(idx):
        x = x0 - M + idx[0]
        y = y0 - M + idx[1]
        xx, yy, ff = C.wrap_face(x, y, face, C.NSIDE)
        return xx - bx0 + M, yy - by0 + M

    av = a_clean[edge]
    across = np.abs(av - b_clean[in_b(out)])
    inside = np.abs(av - a_clean[inner])
    ok = np.isfinite(across) & np.isfinite(inside)
    if ok.sum() < 100:
        return {"pixels": int(ok.sum())}
    margin_a = np.concatenate([a_clean[d] for d in deep])
    margin_b = np.concatenate([b_clean[in_b(d)] for d in deep])
    m = np.isfinite(margin_a) & np.isfinite(margin_b)
    return {"pixels": int(ok.sum()), "across_median": float(np.median(across[ok])),
            "inside_median": float(np.median(inside[ok])),
            "ratio": float(np.median(across[ok]) / max(np.median(inside[ok]), 1e-9)),
            "offset_mean": float(np.mean((av - b_clean[in_b(out)])[ok])),
            "margin_rms_diff": float(np.sqrt(np.mean((margin_a[m] - margin_b[m]) ** 2))) if m.any() else None}


# ---------------------------------------------------------------- JPEG

def _blocks32(a):
    n = C.TILE // 32
    return a.reshape(n, 32, n, 32).transpose(0, 2, 1, 3).reshape(n, n, 1024)


def jpeg_score(raw: np.ndarray, cl: np.ndarray, codes: np.ndarray, dec: np.ndarray, line: str,
               reference: str = "removed") -> float | None:
    """Phase A's score against the original survey noise: RMS over 32-pixel blocks of (codec error / reference),
    reference = max(survey noise, the 8-bit curve's own rounding error). Survey noise "removed" is the robust spread
    of what cleaning took out (raw - clean), the grain the eye sees; "diff" is Phase A's neighbour-difference
    estimate, which reads low at order 6 because the survey's pixels there are correlated."""
    if reference == "diff":
        d = np.full_like(raw, np.nan)
        d[:, :-1] = raw[:, 1:] - raw[:, :-1]
        db = _blocks32(d)
        med = np.nanmedian(db, axis=2)
        sig = 1.4826 * np.nanmedian(np.abs(db - med[..., None]), axis=2) / np.sqrt(2.0)
    else:
        db = _blocks32(raw - cl)
        med = np.nanmedian(db, axis=2)
        sig = 1.4826 * np.nanmedian(np.abs(db - med[..., None]), axis=2)
    m = codes > 0
    rc = tc.decode_line(codes, line)
    q = np.sqrt(np.nanmean(_blocks32(np.where(m & (cl <= tc.TOP), (rc - cl) ** 2, np.nan)), axis=2))
    den = np.fmax(sig, q)
    rd = tc.decode_line(np.where(dec == 0, 1, dec), line)
    eb = np.sqrt(np.nanmean(_blocks32(np.where(m, (rd - rc) ** 2, np.nan)), axis=2))
    valid = (_blocks32(m.astype(np.float32)).mean(axis=2) >= 0.5) & np.isfinite(den) & (den > 0) & np.isfinite(eb)
    if not valid.any():
        return None
    return float(np.sqrt(np.mean((eb[valid] / den[valid]) ** 2)))


def jpeg_test(samples: list[dict], layout: C.Layout) -> dict:
    """samples: {order, raw: {line: xy}, clean: {line: xy}}. Per level: pass fraction, mean bytes per order."""
    out = {}
    for level in LEVELS:
        checks, checks_diff, sizes = [], [], {}
        for s in samples:
            codes = {ln: tc.encode_line(layout.xy_to_pack(s["clean"][ln]), ln) for ln in tc.LINES}
            img = tc.stack(codes)
            data = tc.encode_image(img, "jpeg", level)
            dec = tc.unstack(tc.decode_image(data, "jpeg"))
            sizes.setdefault(s["order"], []).append(len(data))
            for ln in tc.LINES:
                raw_p, cl_p = layout.xy_to_pack(s["raw"][ln]), layout.xy_to_pack(s["clean"][ln])
                sc = jpeg_score(raw_p, cl_p, codes[ln], dec[ln], ln)
                if sc is not None:
                    checks.append(sc)
                sd = jpeg_score(raw_p, cl_p, codes[ln], dec[ln], ln, reference="diff")
                if sd is not None:
                    checks_diff.append(sd)
        out[level] = {"pass_fraction": float(np.mean(np.array(checks) < 0.5)) if checks else 0.0,
                      "pass_fraction_diff": float(np.mean(np.array(checks_diff) < 0.5)) if checks_diff else 0.0,
                      "median_score": float(np.median(checks)) if checks else None, "checks": len(checks),
                      "mean_bytes": {o: float(np.mean(v)) for o, v in sorted(sizes.items())}}
        log.info("jpeg %d: pass %.3f, bytes %s", level, out[level]["pass_fraction"],
                 {o: round(v / 1024, 1) for o, v in out[level]["mean_bytes"].items()})
    return out


def size_estimate(mean_bytes: dict[int, float], worst6: float, worst5: float) -> dict:
    mb = 1024 ** 2
    first = (COUNTS[3] * mean_bytes[3] + COUNTS[4] * mean_bytes[4] + BASE_TILES * mean_bytes[3]) / mb
    return {"first_download_MB": first, "order5_MB": COUNTS[5] * mean_bytes[5] / mb,
            "order6_MB": COUNTS[6] * mean_bytes[6] / mb,
            "region_o5_o6_worst_MB": (256 * worst5 + 1024 * worst6) / mb,
            "region_o5_o6_mean_MB": (256 * mean_bytes[5] + 1024 * mean_bytes[6]) / mb}


# ---------------------------------------------------------------- sheets

def sheet(path: Path, title: str, cols: list[tuple[str, dict]], lines: list[str], centre: tuple[int, int]):
    from PIL import Image, ImageDraw
    Z = 3
    r0 = int(np.clip(centre[0] - CROP // 2, C.MARGIN, C.MARGIN + C.CELL - CROP))
    c0 = int(np.clip(centre[1] - CROP // 2, C.MARGIN, C.MARGIN + C.CELL - CROP))
    side, gap, label = CROP * Z, 6, 22
    W = 120 + len(cols) * (side + gap)
    Hh = 30 + label + len(lines) * (side + gap)
    im = Image.new("L", (W, Hh), 0)
    dr = ImageDraw.Draw(im)
    dr.text((6, 6), title + "  (order 6, 3x; same stretch in a row)", fill=255)
    for j, (name, _) in enumerate(cols):
        dr.text((120 + j * (side + gap) + 4, 30), name, fill=255)
    for i, ln in enumerate(lines):
        y = 30 + label + i * (side + gap)
        dr.text((6, y + 4), NAMES[ln], fill=255)
        ref = cols[0][1][ln][r0:r0 + CROP, c0:c0 + CROP]
        v = ref[np.isfinite(ref)]
        hi = float(np.percentile(v, 99.5)) if v.size else 1.0
        hi = max(hi, 0.5)
        soft = hi / 20
        for j, (_, planes) in enumerate(cols):
            a = planes[ln][r0:r0 + CROP, c0:c0 + CROP]
            u = np.arcsinh(np.clip(np.nan_to_num(a, nan=0.0), 0, None) / soft) / np.arcsinh(hi / soft)
            px = (np.clip(u, 0, 1) * 255).astype(np.uint8)
            px = np.kron(px, np.ones((Z, Z), np.uint8))
            im.paste(Image.fromarray(px), (120 + j * (side + gap), y))
    im.save(path)


# ---------------------------------------------------------------- main

def run(cache: Path, workers: int):
    enc = json.loads(ENCODING.read_text())
    layout = C.Layout(enc["tile_orientation"], enc["png_transform_from_fits"])
    coverage = set(json.loads(enc["order3_coverage"]) if isinstance(enc["order3_coverage"], str)
                   else enc["order3_coverage"])
    src = C.TileSource(layout, cache, connections=workers)
    t_start = time.time()

    # Host speed: 12 order-6 hydrogen-alpha tiles from each host on its own, four connections.
    speed = {}
    veil_cell = position(313.75, 31.6)[0]
    probe_tiles = C.cell_tiles(veil_cell)[:24]
    for k, host in enumerate(C.HOSTS):
        one = C.TileSource(layout, cache / f"speed{k}", connections=workers, hosts=[host])
        t0 = time.time()
        for fu in [one.pool.submit(one._fetch_line, t, "halpha") for t in probe_tiles[k * 12:(k + 1) * 12]]:
            try:
                fu.result()
            except Exception as e:      # a host that fails is reported, not fatal
                log.warning("speed test %s: %s", host, e)
        dt = time.time() - t0
        h = next(iter(one.stats["by_host"].values()), {"tiles": 0, "bytes": 0, "seconds": 0})
        speed[host.split("/")[2]] = {"tiles": h["tiles"], "MB": h["bytes"] / 1024 ** 2, "wall_s": dt,
                                     "MB_per_s": h["bytes"] / 1024 ** 2 / max(dt, 1e-6)}
        log.info("host %s: %s", host, speed[host.split("/")[2]])

    # Cells: the fields, a same-face neighbour of the Veil cell, and the face-edge pair nearest North America.
    jobs = []
    for slug, title, ra, dec, lines in FIELDS:
        cell, ci, cj, _ = position(ra, dec)
        jobs.append({"slug": slug, "title": title, "cell": cell, "centre": (ci, cj), "lines": lines})
    seam_pairs = []
    for side in ("x+", "x-", "y+", "y-"):
        nb, other = neighbour_cell(veil_cell, side)
        if not other and nb in coverage:
            seam_pairs.append(("same face", veil_cell, nb, side))
            break
    a, b, side = cross_face_pair(position(314.7, 44.3)[0], coverage)
    seam_pairs.append(("across a face edge", a, b, side))
    # Each seam pair is cleaned back to back, so only one pair's canvases are held at a time (memory: a cleaned
    # canvas is 76 MB per line and setting, 1.4 GB per cell).
    cells = []
    for _, a, b, _ in seam_pairs:
        cells += [a, b]
    for j in jobs:
        cells.append(j["cell"])
    cells = list(dict.fromkeys(cells))
    src.prefetch(C.cell_tiles(cells[0]))
    log.info("cells %s; seam pairs %s", cells, seam_pairs)

    results = {name: {"fields": {}, "seams": []} for name in C.SETTINGS}
    samples = {name: [] for name in C.SETTINGS}
    raw_samples = []
    kept_info = {name: {} for name in C.SETTINGS}
    seam_store: dict[tuple[str, int], dict] = {}
    seam_cells = {c for _, a, b, _ in seam_pairs for c in (a, b)}
    for n_cell, c in enumerate(cells):
        t0 = time.time()
        if n_cell + 1 < len(cells):
            src.prefetch(C.cell_tiles(cells[n_cell + 1]))
        canvas, missing = C.build_canvas(c, src)
        job = next((j for j in jobs if j["cell"] == c), None)
        planes = {"Survey": canvas}
        lv_raw, raw_tiles = None, {}
        for name, st in C.SETTINGS.items():
            cl = {}
            for ln in tc.LINES:
                r = C.clean(canvas[ln], st, want_noise=True)
                cl[ln] = r.image
                kept_info[name].setdefault(str(c), {})[ln] = {"noise": r.noise, "kept": r.kept}
                if job is not None:
                    raw_core, cl_core = C.core(canvas[ln]), C.core(r.image)
                    valid = np.isfinite(raw_core)
                    f = results[name]["fields"].setdefault(job["slug"], {})
                    entry = {"valid_fraction": float(valid.mean())}
                    if valid.mean() > 0.2:
                        entry["flux"] = flux_test(raw_core, cl_core)
                        entry["bright"] = bright_test(raw_core, cl_core, C.core(r.pixel_noise))
                        nr, nc = hp_noise(raw_core, valid), hp_noise(cl_core, valid)
                        entry["noise"] = {"raw": nr, "clean": nc, "ratio": nc / nr if nr > 0 else None}
                    f[ln] = entry
            planes[name] = cl
            if c in seam_cells:
                seam_store[(name, c)] = cl
            if job is not None and lv_raw is None:
                lv_raw = {ln: C.cell_levels(C.core(canvas[ln])) for ln in tc.LINES}
            if job is not None:
                # JPEG samples: the target's order-6 tile and seven more, four order-5, two order-4, one order-3.
                lv_cl = {ln: C.cell_levels(C.core(cl[ln])) for ln in tc.LINES}
                ti, tj = (job["centre"][0] - C.MARGIN) // C.TILE, (job["centre"][1] - C.MARGIN) // C.TILE
                picks = {6: [(ti, tj), (0, 0), (7, 7), (3, 4), (4, 3), (1, 6), (6, 1), (5, 5)],
                         5: [(ti // 2, tj // 2), (0, 3), (3, 0), (2, 2)], 4: [(ti // 4, tj // 4), (1 - ti // 4, tj // 4)],
                         3: [(0, 0)]}
                for o, ps in picks.items():
                    for (i, k) in dict.fromkeys(ps):
                        sl = (slice(i * C.TILE, (i + 1) * C.TILE), slice(k * C.TILE, (k + 1) * C.TILE))
                        key = (o, i, k)
                        if key not in raw_tiles:
                            raw_tiles[key] = {ln: lv_raw[ln][o][sl].copy() for ln in tc.LINES}
                        samples[name].append({"order": o, "field": job["slug"], "raw": raw_tiles[key],
                                              "clean": {ln: lv_cl[ln][o][sl].copy() for ln in tc.LINES}})
                del lv_cl
        if job is not None:
            sheet(OUT / "sheets" / f"clean-{job['slug']}.png", job["title"],
                  [(k, v) for k, v in planes.items()], job["lines"], job["centre"])
        log.info("cell %d cleaned in %.0f s (%s)", c, time.time() - t0, job["slug"] if job else "seam")
        src.forget(C.cell_tiles(c))
        del planes, cl, canvas, lv_raw, raw_tiles
        for label, a, b, side in seam_pairs:
            if c in (a, b) and all((n, x) in seam_store for n in C.SETTINGS for x in (a, b)):
                for name in C.SETTINGS:
                    per = {}
                    for ln in tc.LINES:
                        per[ln] = seam_test(a, seam_store[(name, a)][ln], b, seam_store[(name, b)][ln], side)
                    results[name]["seams"].append({"pair": label, "a": a, "b": b, "side": side, "lines": per})
                for name in C.SETTINGS:
                    seam_store.pop((name, a)), seam_store.pop((name, b))
        gc.collect()
    # Survey seams (no cleaning) as the reference for "matches inside tiles".
    seam_raw = []
    for label, a, b, side in seam_pairs:
        ca, _ = C.build_canvas(a, src)
        cb, _ = C.build_canvas(b, src)
        seam_raw.append({"pair": label, "lines": {ln: seam_test(a, ca[ln], b, cb[ln], side) for ln in tc.LINES}})

    verdicts = {name: verdict(results[name]) for name in C.SETTINGS}
    chosen = next((n for n in C.PREFERENCE if verdicts[n]["pass"]), None)
    jpeg = {}
    pick_level = None
    for name in ([chosen] if chosen else []) + [n for n in ("smooth", "support") if n != chosen and n in samples]:
        jpeg[name] = jpeg_test(samples[name], layout)
    if chosen:
        for level in LEVELS:
            if jpeg[chosen][level]["pass_fraction"] >= 0.95:
                pick_level = level
                break
    sizes = {}
    for name, per_level in jpeg.items():
        for level, v in per_level.items():
            mb_ = v["mean_bytes"]
            sizes.setdefault(name, {})[level] = size_estimate(mb_, mb_[6], mb_[5])
    # Worst field (largest mean tile) for the region limit, at the picked level.
    region_worst = None
    if chosen and pick_level:
        per_field = {}
        for s in samples[chosen]:
            per_field.setdefault((s["field"], s["order"]), []).append(s)
        worst = {}
        for (fld, o), ss in per_field.items():
            if o not in (5, 6):
                continue
            b = [len(tc.encode_image(tc.stack({ln: tc.encode_line(layout.xy_to_pack(s["clean"][ln]), ln)
                                                for ln in tc.LINES}), "jpeg", pick_level)) for s in ss]
            worst[o] = max(worst.get(o, 0), float(np.mean(b)))
        region_worst = (256 * worst.get(5, 0) + 1024 * worst.get(6, 0)) / 1024 ** 2

    report = {"created": time.strftime("%Y-%m-%dT%H:%MZ", time.gmtime()), "hosts": speed,
              "fetch": src.stats, "seam_pairs": seam_pairs, "settings": {n: vars(s) for n, s in C.SETTINGS.items()},
              "results": results, "seam_survey": seam_raw, "verdicts": verdicts, "chosen": chosen,
              "jpeg": {n: {str(k): v for k, v in d.items()} for n, d in jpeg.items()},
              "jpeg_level": pick_level, "sizes": {n: {str(k): v for k, v in d.items()} for n, d in sizes.items()},
              "region_o5_o6_worst_MB": region_worst, "kept": kept_info, "minutes": (time.time() - t_start) / 60}
    (OUT / "cleaning.json").write_text(json.dumps(report, indent=1, default=float))
    write_md(report)


def verdict(res: dict) -> dict:
    """Numeric pass marks from the framework. Lines with too little signal for a test are skipped."""
    fails = []
    blank = res["fields"].get("blank", {})
    for ln, e in blank.items():
        r = (e.get("noise") or {}).get("ratio")
        if r is not None and r > 0.25:
            fails.append(f"blank {ln} noise ratio {r:.2f} > 0.25")
    for slug, f in res["fields"].items():
        for ln, e in f.items():
            fl = e.get("flux", {})
            if fl.get("blocks", 0) and fl["pass_fraction"] < 0.99:
                fails.append(f"{slug} {ln} flux {fl['pass_fraction']:.3f} of blocks < 0.99")
            br = e.get("bright", {})
            if "mean_ratio" in br and abs(br["mean_ratio"] - 1) > 0.02:
                fails.append(f"{slug} {ln} bright mean {br['mean_ratio']:.3f}")
            if br.get("ridge_pixels", 0) >= 100 and br.get("width_growth_median", 0) > 0.10:
                fails.append(f"{slug} {ln} filament width +{100 * br['width_growth_median']:.0f}%")
    for s in res["seams"]:
        for ln, e in s["lines"].items():
            if e.get("pixels", 0) >= 100 and e["ratio"] > 1.25:
                fails.append(f"seam {s['pair']} {ln} across/inside {e['ratio']:.2f} > 1.25")
    return {"pass": not fails, "fails": fails}


def write_md(r: dict):
    L = []
    ch = r["chosen"]
    if ch:
        sz = r["sizes"][ch].get(str(r["jpeg_level"])) if r["jpeg_level"] else None
        head = f"**Cleaning passes with setting `{ch}`; JPEG quality {r['jpeg_level'] or 'none in 70-92 passes'}"
        if sz:
            head += (f"; first download {sz['first_download_MB']:.0f} MB, order 5 {sz['order5_MB']:.0f} MB, order 6 "
                     f"{sz['order6_MB']:.0f} MB, worst region order 5 + 6 {r['region_o5_o6_worst_MB']:.0f} MB")
        L.append(head + ".**")
    else:
        L.append("**No setting passes every numeric test; see the fails below.**")
    L += ["", "# Cleaning probe (v2 packs)", "",
          f"Built {r['created']} by `sky-tiles.yml` stage `clean-probe` ({r['minutes']:.0f} min). Method and pass marks: "
          "`tools/skymap/clean.py` and the framework doc. Sheets show the cell's order-6 data at 3x in face pixel "
          "order (not sky orientation).", "", "## Hosts", "", "| Host | Tiles | MB | MB/s (4 connections) |", "|---|---|---|---|"]
    for h, v in r["hosts"].items():
        L.append(f"| {h} | {v['tiles']} | {v['MB']:.1f} | {v['MB_per_s']:.2f} |")
    L += ["", "## Verdicts", "", "| Setting | Thresholds | Rule | Support fill | Residual passes | Pass | Fails |", "|---|---|---|---|---|---|---|"]
    for n, v in r["verdicts"].items():
        s = r["settings"][n]
        L.append(f"| {n} | {'/'.join(str(k) for k in s['k'])} | {s['rule']} | {s['parent_k'] or 'off'} | {s['iterations']} | "
                 f"{'yes' if v['pass'] else 'no'} | {'; '.join(v['fails'][:6])}{' …' if len(v['fails']) > 6 else ''} |")
    for n in r["results"]:
        L += ["", f"## Setting `{n}`", "", "| Field | Line | Noise ratio | Flux blocks passing | Worst block (R) | "
              "Bright mean | Width growth (median, p90) | Ridge px |", "|---|---|---|---|---|---|---|---|"]
        for slug, f in r["results"][n]["fields"].items():
            for ln, e in f.items():
                nz = (e.get("noise") or {}).get("ratio")
                fl = e.get("flux", {})
                br = e.get("bright", {})
                L.append(f"| {slug} | {ln} | {nz if nz is None else f'{nz:.3f}'} | "
                         f"{fl.get('pass_fraction', float('nan')):.3f} | {fl.get('worst_R', float('nan')):.3f} | "
                         f"{br.get('mean_ratio', float('nan')):.3f} | "
                         f"{100 * br.get('width_growth_median', float('nan')):+.0f}%, "
                         f"{100 * br.get('width_growth_p90', float('nan')):+.0f}% | {br.get('ridge_pixels', 0)} |")
        L += ["", "| Seam | Line | Across / inside | Offset (R) | Margin RMS diff (R) |", "|---|---|---|---|---|"]
        for s in r["results"][n]["seams"]:
            for ln, e in s["lines"].items():
                if "ratio" in e:
                    L.append(f"| {s['pair']} | {ln} | {e['ratio']:.2f} | {e['offset_mean']:+.3f} | "
                             f"{e['margin_rms_diff'] if e['margin_rms_diff'] is None else round(e['margin_rms_diff'], 3)} |")
    L += ["", "Survey seams before cleaning (reference):", ""]
    for s in r["seam_survey"]:
        L.append(f"- {s['pair']}: " + ", ".join(f"{ln} {e['ratio']:.2f}" for ln, e in s["lines"].items() if "ratio" in e))
    L += ["", "## JPEG", ""]
    for n, per in r["jpeg"].items():
        L += [f"Setting `{n}`. Passing = codec error under half the survey noise (what cleaning removed); the "
              "next column uses Phase A's neighbour-difference noise instead.", "",
              "| Quality | Tile-lines passing | Passing (Phase A noise) | Median score | KB order 6 | KB order 5 | "
              "KB order 4 | KB order 3 | First download MB | Order 6 MB |", "|---|---|---|---|---|---|---|---|---|---|"]
        for lv, v in per.items():
            b = v["mean_bytes"]
            sz = r["sizes"][n][lv]
            L.append(f"| {lv} | {v['pass_fraction']:.3f} | {v.get('pass_fraction_diff', 0):.3f} | "
                     f"{v['median_score']:.2f} | {b.get(6, 0) / 1024:.1f} | "
                     f"{b.get(5, 0) / 1024:.1f} | {b.get(4, 0) / 1024:.1f} | {b.get(3, 0) / 1024:.1f} | "
                     f"{sz['first_download_MB']:.0f} | {sz['order6_MB']:.0f} |")
        L.append("")
    L += ["## Sheets", ""] + [f"![{f[0]}](sheets/clean-{f[0]}.png)" for f in FIELDS]
    (OUT / "CLEANING.md").write_text("\n".join(L) + "\n")


def main():
    logging.basicConfig(level=logging.INFO, format="%(asctime)s %(name)s %(levelname)s %(message)s")
    ap = argparse.ArgumentParser()
    ap.add_argument("--cache", type=Path, default=Path("/tmp/o6cache"))
    ap.add_argument("--workers", type=int, default=4)
    a = ap.parse_args()
    (OUT / "sheets").mkdir(parents=True, exist_ok=True)
    run(a.cache, a.workers)


if __name__ == "__main__":
    main()
