"""Measure Hα, [OIII] and [SII] inside every emission-type catalog target from the NSNS survey
(Finkbeiner Hα where NSNS has no data), for TargetPlanner's ranking and per-filter hours.

Reads apps/TargetPlanner/Resources/targets.sqlite and out/orientation.json (from probe.py).
Writes tools/catalog/sources/emission-measured.csv and tools/skydata/out/MEASURE.md.
Values are rayleighs. Run on a GitHub runner:
    python tools/skydata/measure.py --cache /tmp/hips --finkbeiner /tmp/Halpha_fwhm06_1024.fits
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
from pathlib import Path

import numpy as np

from hips import Finkbeiner, Survey, inverse_gnomonic, tile_rc

log = logging.getLogger("measure")
HERE = Path(__file__).resolve().parent
REPO = HERE.parents[1]
OUT = HERE / "out"
DEFAULT_DB = REPO / "apps/TargetPlanner/Resources/targets.sqlite"
DEFAULT_CSV = REPO / "tools/catalog/sources/emission-measured.csv"

LINES = ["halpha", "oiii", "sii"]
NOISE = {"halpha": "sn_halpha", "oiii": "sn_oiii", "sii": "sn_sii"}
KINDS = ("emission", "snr", "pn", "cluster_neb")
TILE_PIXEL_ARCSEC = 412.3          # pixel size at tile order 0 for 512-pixel tiles
NOISE_ORDER = 3
NOISE_PIXEL_ARCSEC2 = 900.0        # NSNS variance maps are normalised to 30" pixels
FILL_LEVEL_R = 5.0
LITERATURE_SII = {"IC443": 1.0, "Sh2-240": 1.1, "NGC6960": 0.6, "NGC6992": 0.6, "NGC2237": 0.15,
                  "NGC6888": 0.15, "NGC7635": 0.08, "Sh2-308": 0.07}
SHARPLESS_HA = {1: 40.0, 2: 120.0, 3: 300.0}


class Target:
    def __init__(self, row):
        (self.id, self.kind, self.ra, self.dec, maj, mn, pa, self.bright_class) = row
        self.outline = outline_key(maj, mn, pa)
        self.maj = maj or 2.0
        self.min = mn or self.maj
        self.pa = pa or 0.0


def outline_key(maj, mn, pa) -> str:
    """The catalog outline a row was measured with, as stored in the CSV (maj/min/pa, arcmin and degrees)."""
    f = lambda v: "" if v in (None, "") else f"{float(v):.4g}"
    return f"{f(maj)}/{f(mn)}/{f(pa)}"


def choose_order(t: Target, max_order: int) -> int:
    """Smallest pixel that still puts about 20 pixels across the major axis, between orders 3 and max."""
    want = max(t.maj * 60 / 20, 1e-3)
    k = math.ceil(math.log2(TILE_PIXEL_ARCSEC / want))
    return max(3, min(max_order, k))


def footprint(t: Target, order: int):
    """Sample points inside the ellipse and inside a background ring (1.25 to 1.75 times the ellipse)."""
    pix = TILE_PIXEL_ARCSEC / (1 << order) / 3600
    a = max(t.maj / 120, 2 * pix)
    b = max(t.min / 120, 2 * pix)
    step = max(pix / 2, a / 40)
    half = 1.75 * a
    n = int(math.ceil(half / step))
    offs = np.arange(-n, n + 1) * step
    xi, eta = (g.ravel() for g in np.meshgrid(offs, offs))
    pa = math.radians(t.pa)
    along = xi * math.sin(pa) + eta * math.cos(pa)
    across = xi * math.cos(pa) - eta * math.sin(pa)
    r = np.hypot(along / a, across / b)
    inside, ring = r <= 1, (r >= 1.25) & (r <= 1.75)
    ra, dec = inverse_gnomonic(t.ra, t.dec, xi, eta)
    area = math.pi * a * b * 3600 ** 2
    return ra, dec, inside, ring, area


def stats(v: np.ndarray) -> dict[str, float]:
    v = v[np.isfinite(v)]
    if v.size == 0:
        return {"mean": math.nan, "median": math.nan, "p90": math.nan}
    clip = v[v <= np.percentile(v, 99)] if v.size > 20 else v
    return {"mean": float(clip.mean()), "median": float(np.median(v)), "p90": float(np.percentile(v, 90))}


def main() -> None:
    ap = argparse.ArgumentParser()
    ap.add_argument("--cache", type=Path, required=True)
    ap.add_argument("--finkbeiner", type=Path, required=True)
    ap.add_argument("--db", type=Path, default=DEFAULT_DB)
    ap.add_argument("--out", type=Path, default=DEFAULT_CSV)
    ap.add_argument("--limit", type=int, default=0, help="measure only the first N targets (testing)")
    ap.add_argument("--all", action="store_true", help="re-measure targets already in the CSV")
    ap.add_argument("--baseline-db", type=Path, help="catalog the CSV rows without an outline were measured from")
    args = ap.parse_args()
    logging.basicConfig(level=logging.INFO, format="%(asctime)s %(name)s %(levelname)s %(message)s")

    meta = json.loads((OUT / "orientation.json").read_text())
    orient = (meta["swap"], meta["flip_x"], meta["flip_y"])
    cache = args.cache / meta["server"]
    surveys = {n: Survey(n, meta["base"].format(name=n), cache) for n in LINES + list(NOISE.values())}
    for s in surveys.values():
        s.properties()
    max_order = min(surveys[n].max_order for n in LINES)
    noise_order = min(NOISE_ORDER, *(surveys[n].max_order for n in NOISE.values()))
    fink = Finkbeiner(args.finkbeiner)

    con = sqlite3.connect(args.db)
    rows = con.execute(
        f"select id, kind, ra_deg, dec_deg, maj_arcmin, min_arcmin, pa_deg, bright_class from target "
        f"where kind in ({','.join('?' * len(KINDS))}) or ha_R is not null order by id", KINDS).fetchall()
    all_targets = [Target(r) for r in rows]
    previous: dict[str, dict] = {}
    if args.out.exists() and not args.all:
        with args.out.open() as f:
            previous = {r["id"]: r for r in csv.DictReader(f)}
    # Rows written before the outline was recorded take it from the catalog they were measured with.
    if args.baseline_db and args.baseline_db.exists():
        old = {r[0]: outline_key(*r[1:]) for r in sqlite3.connect(args.baseline_db).execute(
            "select id, maj_arcmin, min_arcmin, pa_deg from target")}
        for k, r in previous.items():
            if not r.get("outline") and k in old:
                r["outline"] = old[k]
    # Audit D1/B9/B16: a target whose outline changed since it was measured is measured again.
    changed = [t for t in all_targets if t.id in previous and previous[t.id].get("outline")
               and previous[t.id]["outline"] != t.outline]
    targets = [t for t in all_targets if t.id not in previous or t in changed][: args.limit or None]
    log.info("%d already measured (%d with a changed outline); measuring %d", len(previous), len(changed), len(targets))
    log.info("%d targets, max order %d, orientation %s", len(targets), max_order, orient)

    # Work out every tile first, then download them in parallel (politely: 6 at a time).
    plan, needed = [], set()
    for t in targets:
        order = choose_order(t, max_order)
        ra, dec, inside, ring, area = footprint(t, order)
        if t.dec < -20:  # NSNS stops at -16 deg; skip tile lookups well south of it
            plan.append((t, order, ra, dec, inside, ring, area, False))
            continue
        plan.append((t, order, ra, dec, inside, ring, area, True))
        for n in LINES:
            tiles, _ = surveys[n].pixels(order, ra, dec)
            needed.update((n, order, int(x)) for x in np.unique(tiles))
        for n in NOISE.values():
            tiles, _ = surveys[n].pixels(noise_order, ra[inside], dec[inside])
            needed.update((n, noise_order, int(x)) for x in np.unique(tiles))
    log.info("%d tiles to fetch or reuse", len(needed))
    t0 = time.time()
    with ThreadPoolExecutor(max_workers=6) as pool:
        for i, _ in enumerate(pool.map(lambda k: surveys[k[0]].download(k[1], k[2]), sorted(needed))):
            if i % 500 == 0:
                log.info("tiles %d / %d (%.0f s)", i, len(needed), time.time() - t0)

    @functools.lru_cache(maxsize=96)
    def tile(name: str, order: int, npix: int):
        return surveys[name].load(order, npix)

    def sample(name: str, order: int, ra, dec) -> np.ndarray:
        tiles, inner = surveys[name].pixels(order, ra, dec)
        rows_, cols = tile_rc(inner, orient)
        out = np.full(tiles.shape, np.nan, dtype=np.float32)
        for tt in np.unique(tiles):
            data = tile(name, order, int(tt))
            if data is not None:
                m = tiles == tt
                out[m] = data[rows_[m], cols[m]]
        return out

    fields = ["id", "source", "order", "coverage", "outline"]
    for n in LINES:
        fields += [f"{n}_mean", f"{n}_median", f"{n}_p90", f"{n}_bg", f"{n}_snr"]
    fields += ["halpha_fill5", "finkbeiner_mean"]
    results = []
    for i, (t, order, ra, dec, inside, ring, area, use_nsns) in enumerate(plan):
        row = {"id": t.id, "order": order, "outline": t.outline}
        fk = fink.sample(ra[inside], dec[inside])
        row["finkbeiner_mean"] = float(np.nanmean(fk)) if np.isfinite(fk).any() else math.nan
        coverage = 0.0
        if use_nsns:
            for n in LINES:
                v = sample(n, order, ra, dec)
                s = stats(v[inside])
                if n == "halpha":
                    coverage = float(np.isfinite(v[inside]).mean())
                    vin = v[inside][np.isfinite(v[inside])]
                    row["halpha_fill5"] = float((vin >= FILL_LEVEL_R).mean()) if vin.size else math.nan
                row[f"{n}_mean"], row[f"{n}_median"], row[f"{n}_p90"] = s["mean"], s["median"], s["p90"]
                bg = v[ring]
                row[f"{n}_bg"] = float(np.nanmedian(bg)) if np.isfinite(bg).any() else math.nan
                var = sample(NOISE[n], noise_order, ra[inside], dec[inside])
                var = var[np.isfinite(var) & (var > 0)]
                sigma = math.sqrt(float(np.median(var)) * NOISE_PIXEL_ARCSEC2 / area) if var.size else math.nan
                row[f"{n}_snr"] = s["mean"] / sigma if sigma and sigma > 0 else math.nan
        row["coverage"] = coverage
        row["source"] = "nsns" if coverage >= 0.8 else ("finkbeiner" if math.isfinite(row["finkbeiner_mean"]) else "none")
        results.append(row)
        if i % 100 == 0:
            log.info("measured %d / %d", i, len(plan))

    args.out.parent.mkdir(parents=True, exist_ok=True)
    merged = dict(previous)
    for r in results:
        merged[r["id"]] = {k: (f"{v:.4g}" if isinstance(v, float) and math.isfinite(v) else ("" if isinstance(v, float) else v))
                           for k, v in r.items()}
    with args.out.open("w", newline="") as f:
        w = csv.DictWriter(f, fieldnames=fields, extrasaction="ignore")
        w.writeheader()
        for key in sorted(merged):
            w.writerow(merged[key])
    full = [{k: (v if k in ("id", "source", "outline") else (float(v) if v not in ("", None) else math.nan)) for k, v in r.items()}
            for r in merged.values()]
    write_report(full, all_targets, len(needed), time.time() - t0, new=len(results))


def write_report(results, targets, ntiles, seconds, new: int) -> None:
    by_id = {t.id: t for t in targets}
    results = [r for r in results if r["id"] in by_id]
    lines = ["# Emission measurements (Phase 1)", "",
             f"{len(results)} targets in the CSV; this run measured {new} from {ntiles} tiles in {seconds / 60:.1f} min.", ""]
    src = {}
    for r in results:
        src[r["source"]] = src.get(r["source"], 0) + 1
    lines += ["| Source | Targets |", "|---|---|"] + [f"| {k} | {v} |" for k, v in sorted(src.items())] + [""]

    lines += ["## Sharpless brightness class against measured Hα (mean, R)", "",
              "| Class | Class value | Targets | Median measured | 16th to 84th |", "|---|---|---|---|---|"]
    for c, val in SHARPLESS_HA.items():
        v = np.array([r["halpha_mean"] for r in results if r["source"] == "nsns" and by_id[r["id"]].bright_class == c
                      and r["id"].startswith("Sh2")], dtype=float)
        v = v[np.isfinite(v)]
        if v.size:
            lines.append(f"| {c} | {val:.0f} | {v.size} | {np.median(v):.0f} | {np.percentile(v, 16):.0f} to {np.percentile(v, 84):.0f} |")
    lines.append("")

    lines += ["## [SII]/Hα against the literature values", "",
              "Audit D3: the excess ratio takes each line's ring background off first, so the sight line's own "
              "emission doesn't pull every ratio toward the Galactic average.", "",
              "| Target | Literature | Survey mean ratio | Excess ratio | Hα mean (R) | [SII] S/N |",
              "|---|---|---|---|---|---|"]
    for r in results:
        if r["id"] in LITERATURE_SII and r["source"] == "nsns":
            ratio = r["sii_mean"] / r["halpha_mean"] if r["halpha_mean"] else math.nan
            ha_x, sii_x = r["halpha_mean"] - r.get("halpha_bg", math.nan), r["sii_mean"] - r.get("sii_bg", math.nan)
            excess = sii_x / ha_x if ha_x and ha_x > 0 else math.nan
            lines.append(f"| {r['id']} | {LITERATURE_SII[r['id']]} | {ratio:.2f} | {excess:.2f} | "
                         f"{r['halpha_mean']:.0f} | {r['sii_snr']:.0f} |")
    lines.append("")

    lines += ["## NSNS against Finkbeiner for large targets (major axis ≥ 30′)", ""]
    v = np.array([r["halpha_mean"] / r["finkbeiner_mean"] for r in results
                  if r["source"] == "nsns" and by_id[r["id"]].maj >= 30 and r.get("finkbeiner_mean", 0) > 5], dtype=float)
    v = v[np.isfinite(v)]
    lines.append(f"Median ratio {np.median(v):.2f} over {v.size} targets." if v.size else "No large targets to compare.")
    (OUT / "MEASURE.md").write_text("\n".join(lines) + "\n")


if __name__ == "__main__":
    main()
