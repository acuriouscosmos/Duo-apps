"""Fit each large line-emitting target's outline to the NSNS hydrogen-alpha survey (audit D1).

The catalogs give many nebulae a circle or an axis pair with no angle, and some sizes are off by a large
factor. This script samples NSNS Hα on a tangent-plane grid around every emission, supernova remnant and
cluster-with-nebula target of at least MIN_SIZE arcminutes north of the survey's limit, finds the connected
region above the local background that overlaps the catalog outline most, and measures it by its second
moments: centre, major and minor axes (4 sqrt of each eigenvalue, the full axes of a uniform ellipse) and the
angle of the major axis, north through east.

Every fit is written with a quality flag. "good" needs enough pixels, a centre within half the catalog major
axis, a size within a factor of three of the catalog's and a region that does not run off the sampled window.
The angle is left blank unless the axis ratio is at least MIN_RATIO. build_catalog.py stores every fit and
uses a good fit's angle only for an elongated target the catalogs left without one; catalog sizes are kept and
tools/catalog/review.py flags a factor of two between catalog and fit.

Reads apps/TargetPlanner/Resources/targets.sqlite and out/orientation.json. Writes
tools/catalog/sources/outline-fits.csv and out/FITS.md. Runs on a GitHub runner (the survey hosts are not
reachable from Claude's sandbox):
    python tools/skydata/fit_outlines.py --cache /tmp/hips
"""
from __future__ import annotations

import argparse
import csv
import functools
import json
import logging
import math
import sqlite3
import time
from concurrent.futures import ThreadPoolExecutor
from dataclasses import dataclass
from pathlib import Path

import numpy as np
from scipy import ndimage

from hips import Survey, inverse_gnomonic, tile_rc

log = logging.getLogger("fit_outlines")

HERE = Path(__file__).resolve().parent
REPO = HERE.parents[1]
OUT = HERE / "out"
DEFAULT_DB = REPO / "apps/TargetPlanner/Resources/targets.sqlite"
DEFAULT_CSV = REPO / "tools/catalog/sources/outline-fits.csv"

KINDS = ("emission", "snr", "cluster_neb")
MIN_SIZE = 10.0             # arcmin; smaller targets are a few survey pixels across
MIN_DEC = -16.0             # NSNS southern limit
TILE_PIXEL_ARCSEC = 412.3   # pixel size at tile order 0 for 512-pixel tiles
GRID = 96                   # samples across the window
WINDOW = 1.5                # window half-width in catalog major axes
MIN_PIXELS = 30
MIN_RATIO = 1.3
SIZE_FACTOR = 3.0
FIELDS = ["id", "maj", "min", "pa", "quality", "reason", "ra", "dec", "pixels", "catalog_maj"]


@dataclass
class Fit:
    maj: float          # arcmin, full axis
    minor: float
    pa: float | None    # degrees north through east, None when the shape is too round to say
    xi: float           # centre offset east, arcmin
    eta: float          # centre offset north, arcmin
    pixels: int
    touches_edge: bool


def fit_region(img: np.ndarray, step_arcmin: float, inside: np.ndarray) -> Fit | None:
    """Moments of the connected region above background that overlaps `inside` (the catalog outline) most.

    img: GRID x GRID samples, row index = north (eta) increasing, column = east (xi) increasing.
    """
    finite = np.isfinite(img)
    if finite.mean() < 0.8:
        return None
    filled = np.where(finite, img, np.nanmedian(img))
    smooth = ndimage.gaussian_filter(filled, 1.5)
    outside = finite & ~ndimage.binary_dilation(inside, iterations=max(2, img.shape[0] // 16))
    if outside.sum() < 50:
        return None
    bg = float(np.median(smooth[outside]))
    sigma = 1.4826 * float(np.median(np.abs(smooth[outside] - bg)))
    peak = float(np.percentile(smooth[inside], 95)) if inside.any() else bg
    level = bg + max(3 * sigma, 0.25 * (peak - bg))
    if peak <= level:
        return None
    labels, n = ndimage.label(smooth > level)
    if n == 0:
        return None
    overlap = np.bincount(labels[inside], minlength=n + 1)
    overlap[0] = 0
    best = int(overlap.argmax())
    if overlap[best] == 0:
        return None
    mask = labels == best
    ys, xs = np.nonzero(mask)
    w = np.clip(smooth[mask] - bg, 0, None)
    w = w / w.sum() if w.sum() > 0 else np.full(w.size, 1 / w.size)
    c = (GRID - 1) / 2
    x = (xs - c) * step_arcmin   # east
    y = (ys - c) * step_arcmin   # north
    # Shape from the unweighted mask (a uniform ellipse); centre from the brightness-weighted one.
    mx, my = x.mean(), y.mean()
    cov = np.cov(np.vstack([x - mx, y - my]))
    vals, vecs = np.linalg.eigh(cov)
    l2, l1 = max(vals[0], 0.0), max(vals[1], 0.0)
    major = 4 * math.sqrt(l1)
    minor = 4 * math.sqrt(l2)
    vx, vy = vecs[0, 1], vecs[1, 1]
    pa = math.degrees(math.atan2(vx, vy)) % 180
    edge = mask[0, :].any() or mask[-1, :].any() or mask[:, 0].any() or mask[:, -1].any()
    return Fit(major, minor, pa if minor > 0 and major / minor >= MIN_RATIO else None,
               float((x * w).sum()), float((y * w).sum()), int(mask.sum()), bool(edge))


def judge(fit: Fit | None, catalog_maj: float) -> tuple[str, str]:
    if fit is None:
        return "poor", "no region above background"
    if fit.pixels < MIN_PIXELS:
        return "poor", f"only {fit.pixels} pixels"
    if fit.touches_edge:
        return "poor", "region runs off the window (part of a larger complex)"
    if math.hypot(fit.xi, fit.eta) > 0.5 * catalog_maj:
        return "poor", "centre more than half the catalog size away"
    if not (1 / SIZE_FACTOR <= fit.maj / catalog_maj <= SIZE_FACTOR):
        return "poor", f"size {fit.maj:.0f}' vs catalog {catalog_maj:.0f}'"
    return "good", ""


def grid(ra0: float, dec0: float, maj: float, mn: float, pa: float | None):
    """Tangent-plane grid around a target: positions, step in arcmin and the catalog ellipse mask."""
    half = WINDOW * maj  # arcmin
    step = 2 * half / (GRID - 1)
    offs = (np.arange(GRID) - (GRID - 1) / 2) * step
    xi, eta = np.meshgrid(offs, offs)  # rows = eta (north), cols = xi (east)
    p = math.radians(pa or 0.0)
    along = xi * math.sin(p) + eta * math.cos(p)
    across = xi * math.cos(p) - eta * math.sin(p)
    inside = np.hypot(along / (maj / 2), across / (mn / 2)) <= 1
    ra, dec = inverse_gnomonic(ra0, dec0, xi.ravel() / 60, eta.ravel() / 60)
    return ra, dec, step, inside


def choose_order(step_arcmin: float, max_order: int) -> int:
    """Coarsest tile order whose pixel is no larger than the grid step."""
    k = math.ceil(math.log2(TILE_PIXEL_ARCSEC / (step_arcmin * 60)))
    return max(3, min(max_order, k))


def main() -> None:
    ap = argparse.ArgumentParser()
    ap.add_argument("--cache", type=Path, required=True)
    ap.add_argument("--db", type=Path, default=DEFAULT_DB)
    ap.add_argument("--out", type=Path, default=DEFAULT_CSV)
    args = ap.parse_args()
    logging.basicConfig(level=logging.INFO, format="%(asctime)s %(name)s %(levelname)s %(message)s")

    meta = json.loads((OUT / "orientation.json").read_text())
    orient = (meta["swap"], meta["flip_x"], meta["flip_y"])
    survey = Survey("halpha", meta["base"].format(name="halpha"), args.cache / meta["server"])
    survey.properties()

    con = sqlite3.connect(args.db)
    rows = con.execute(
        f"select id, ra_deg, dec_deg, maj_arcmin, min_arcmin, pa_deg from target where kind in "
        f"({','.join('?' * len(KINDS))}) and maj_arcmin >= ? and dec_deg > ? order by id",
        (*KINDS, MIN_SIZE, MIN_DEC)).fetchall()
    log.info("%d targets to fit", len(rows))

    plan, needed = [], set()
    for (tid, ra0, dec0, maj, mn, pa) in rows:
        mn = mn or maj
        ra, dec, step, inside = grid(ra0, dec0, maj, mn, pa)
        order = choose_order(step, survey.max_order)
        tiles, _ = survey.pixels(order, ra, dec)
        needed.update((order, int(t)) for t in np.unique(tiles))
        plan.append((tid, ra0, dec0, maj, ra, dec, step, inside, order))
    t0 = time.time()
    with ThreadPoolExecutor(max_workers=6) as pool:
        list(pool.map(lambda k: survey.download(*k), sorted(needed)))
    log.info("%d tiles ready in %.0f s", len(needed), time.time() - t0)

    @functools.lru_cache(maxsize=64)
    def tile(order: int, npix: int):
        return survey.load(order, npix)

    out_rows = []
    for (tid, ra0, dec0, maj, ra, dec, step, inside, order) in plan:
        tiles, inner = survey.pixels(order, ra, dec)
        r_, c_ = tile_rc(inner, orient)
        v = np.full(tiles.shape, np.nan, dtype=np.float32)
        for t in np.unique(tiles):
            data = tile(order, int(t))
            if data is not None:
                m = tiles == t
                v[m] = data[r_[m], c_[m]]
        fit = fit_region(v.reshape(GRID, GRID), step, inside)
        quality, reason = judge(fit, maj)
        row = {"id": tid, "quality": quality, "reason": reason, "catalog_maj": f"{maj:.4g}"}
        if fit:
            cra, cdec = inverse_gnomonic(ra0, dec0, np.array([fit.xi / 60]), np.array([fit.eta / 60]))
            row.update(maj=f"{fit.maj:.3g}", min=f"{fit.minor:.3g}",
                       pa="" if fit.pa is None else f"{fit.pa:.0f}", ra=f"{float(cra[0]):.4f}",
                       dec=f"{float(cdec[0]):.4f}", pixels=fit.pixels)
        out_rows.append(row)

    args.out.parent.mkdir(parents=True, exist_ok=True)
    with args.out.open("w", newline="") as f:
        w = csv.DictWriter(f, fieldnames=FIELDS, extrasaction="ignore")
        w.writeheader()
        w.writerows(out_rows)
    write_report(out_rows, len(needed), time.time() - t0)


def write_report(rows: list[dict], ntiles: int, seconds: float) -> None:
    good = [r for r in rows if r["quality"] == "good"]
    reasons: dict[str, int] = {}
    for r in rows:
        if r["quality"] != "good":
            key = r["reason"].split(" ")[0] if r["reason"].startswith(("only", "size")) else r["reason"]
            reasons[key] = reasons.get(key, 0) + 1
    lines = ["# Outline fits (audit D1)", "",
             f"{len(rows)} targets fitted from {ntiles} tiles in {seconds / 60:.1f} min; {len(good)} good.", "",
             "| Poor fit reason | Targets |", "|---|---|"] + [f"| {k} | {v} |" for k, v in sorted(reasons.items())]
    far = sorted((r for r in good if r.get("maj")), key=lambda r: -abs(math.log(float(r["maj"]) / float(r["catalog_maj"]))))
    lines += ["", "Good fits furthest from the catalog size:", "", "| Target | Catalog | Fit | Angle |", "|---|---|---|---|"]
    lines += [f"| {r['id']} | {r['catalog_maj']}' | {r['maj']}' x {r['min']}' | {r['pa'] or 'round'} |" for r in far[:25]]
    (OUT / "FITS.md").write_text("\n".join(lines) + "\n")
    print("\n".join(lines))


if __name__ == "__main__":
    main()
