"""Measure dust inside every dark and reflection nebula of the catalog (audit D5), for TargetPlanner's ranking of
dark nebulae (Jake, 2026-12-19: measured dust ranks them) and the dust lines on their target pages.

The map is Planck's 857 GHz sky (PR2 HFI, MJy/sr, about 5' beam on 1.7' pixels), the same Planck data the sky map's
dust layer draws, read as linear FITS HiPS tiles from CDS (galactic, order 3, 256-pixel tiles). Each target gets the
mean, median and 90th percentile inside its outline and the median of a ring 1.25 to 1.75 times the outline, as
measure.py does for hydrogen-alpha.

Visual extinction: A_V = 3.1 E(B-V), with E(B-V) per MJy/sr at 857 GHz fitted against the SFD (1998) reddening map
over the rings, where SFD is reliable (E(B-V) 0.02 to 0.5); without SFD, 0.020 mag per MJy/sr (SFD's 0.0184 per
MJy/sr at 100 um, and 857 GHz about 0.9 times 100 um for 18-20 K dust). It is approximate and low in cold cores.

The tile orientation (the eight ways a tile's x, y can sit in the FITS array) is scored, not assumed: by the contrast
of compact far-infrared peaks (Orion KL, W51, Sgr B2, M17, NGC 7538, W3) and, with SFD, by correlation over Taurus.

Writes tools/catalog/sources/dust-measured.csv and tools/skydata/out/DUST.md. Run on a GitHub runner:
    python tools/skydata/measure_dust.py --cache /tmp/hips [--sfd /tmp/sfd/lambda_sfd_ebv.fits]
"""
from __future__ import annotations

import argparse
import csv
import functools
import logging
import math
import sqlite3
import time
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

import numpy as np

from hips import ORIENTATIONS, Finkbeiner, Survey, tangent_grid, tile_rc
from measure import Target, footprint

log = logging.getLogger("measure_dust")
HERE = Path(__file__).resolve().parent
REPO = HERE.parents[1]
OUT = HERE / "out"
DEFAULT_DB = REPO / "apps/TargetPlanner/Resources/targets.sqlite"
DEFAULT_CSV = REPO / "tools/catalog/sources/dust-measured.csv"
PLANCK_857 = "https://alasky.cds.unistra.fr/PLANCK/R2/HFI_SkyMap_857_2048_R2.00"
PLANCK_857_MIRROR = "https://alaskybis.cds.unistra.fr/PLANCK/R2/HFI_SkyMap_857_2048_R2.00"
KINDS = ("dark", "reflection")
RV = 3.1
FALLBACK_EBV_PER_MJYSR = 0.020
# Compact far-infrared peaks (J2000) for the orientation check: the right orientation puts each far above its
# surroundings.
PEAKS = {"Orion KL": (83.809, -5.373), "W51": (290.924, 14.509), "Sgr B2": (266.835, -28.385),
         "M17": (275.110, -16.180), "NGC 7538": (348.440, 61.470), "W3": (36.400, 61.870)}
TAURUS = (68.0, 26.5)


def outline_key(t: Target) -> str:
    return t.outline


def main() -> None:
    ap = argparse.ArgumentParser()
    ap.add_argument("--cache", type=Path, required=True)
    ap.add_argument("--sfd", type=Path, help="SFD E(B-V) HEALPix map (LAMBDA), for the A_V scale and orientation")
    ap.add_argument("--db", type=Path, default=DEFAULT_DB)
    ap.add_argument("--out", type=Path, default=DEFAULT_CSV)
    ap.add_argument("--limit", type=int, default=0)
    args = ap.parse_args()
    logging.basicConfig(level=logging.INFO, format="%(asctime)s %(name)s %(levelname)s %(message)s")

    survey = Survey("planck857", PLANCK_857, args.cache)
    try:
        survey.properties()
    except Exception as e:  # noqa: BLE001
        log.warning("%s; trying the mirror", e)
        survey = Survey("planck857", PLANCK_857_MIRROR, args.cache)
        survey.properties()
    order = survey.max_order
    pixel_order = order + survey.tile_bits - 9  # measure.footprint counts orders of 512-pixel tiles
    log.info("Planck 857: frame %s, order %d, %d-pixel tiles", survey.frame, order, 1 << survey.tile_bits)
    sfd = None
    if args.sfd and args.sfd.exists():
        try:
            sfd = Finkbeiner(args.sfd)
            log.info("SFD map: nside %d", sfd.nside)
        except Exception as e:  # noqa: BLE001
            log.warning("SFD map unreadable: %s", e)

    con = sqlite3.connect(args.db)
    rows = con.execute(
        f"select id, kind, ra_deg, dec_deg, maj_arcmin, min_arcmin, pa_deg, bright_class from target "
        f"where kind in ({','.join('?' * len(KINDS))}) order by id", KINDS).fetchall()
    targets = [Target(r) for r in rows][: args.limit or None]
    kinds = {r[0]: r[1] for r in rows}
    log.info("%d targets", len(targets))

    plan, needed = [], set()
    for t in targets:
        ra, dec, inside, ring, _ = footprint(t, pixel_order)
        plan.append((t, ra, dec, inside, ring))
        tiles, _ = survey.pixels(order, ra, dec)
        needed.update(int(x) for x in np.unique(tiles))
    # Orientation check fields.
    checks = {name: tangent_grid(ra, dec, 0.6, 0.02)[:2] for name, (ra, dec) in PEAKS.items()}
    checks["Taurus"] = tangent_grid(*TAURUS, 3.0, 0.05)[:2]
    for ra, dec in checks.values():
        needed.update(int(x) for x in np.unique(survey.pixels(order, ra, dec)[0]))
    log.info("%d tiles to fetch or reuse", len(needed))
    t0 = time.time()
    with ThreadPoolExecutor(max_workers=6) as pool:
        for i, _ in enumerate(pool.map(lambda n: survey.download(order, n), sorted(needed))):
            if i % 200 == 0:
                log.info("tiles %d / %d (%.0f s)", i, len(needed), time.time() - t0)

    @functools.lru_cache(maxsize=128)
    def tile(npix: int):
        return survey.load(order, npix)

    def sample(ra, dec, orient) -> np.ndarray:
        tiles, inner = survey.pixels(order, ra, dec)
        r, c = tile_rc(inner, orient, survey.tile_bits)
        out = np.full(tiles.shape, np.nan, dtype=np.float32)
        for tt in np.unique(tiles):
            data = tile(int(tt))
            if data is not None:
                m = tiles == tt
                out[m] = data[r[m], c[m]]
        return out

    # Score every orientation: each peak should stand far above its field's median (log10 of the ratio), and the
    # Taurus field should correlate with SFD (a cross-check).
    scores = []
    for o in ORIENTATIONS:
        peak = []
        for name in PEAKS:
            ra, dec = checks[name]
            v = sample(ra, dec, o)
            centre = sample(np.array([PEAKS[name][0]]), np.array([PEAKS[name][1]]), o)[0]
            floor = np.nanmedian(v) if np.isfinite(v).any() else math.nan
            peak.append(math.log10(centre / floor) if centre > 0 and floor > 0 else math.nan)
        corr = math.nan
        if sfd is not None:
            ra, dec = checks["Taurus"]
            a, b = sample(ra, dec, o), sfd.sample(ra, dec)
            ok = np.isfinite(a) & np.isfinite(b)
            if ok.sum() > 50:
                corr = float(np.corrcoef(np.log(np.clip(a[ok], 1e-3, None)), np.log(np.clip(b[ok], 1e-4, None)))[0, 1])
        scores.append((o, float(np.nanmean(peak)), corr))
        log.info("orientation %s: peaks %.3f, SFD correlation %.3f", o, scores[-1][1], corr)
    orient = max(scores, key=lambda s: s[1] if math.isfinite(s[1]) else -9)[0]
    by_sfd = max(scores, key=lambda s: s[2] if math.isfinite(s[2]) else -9)
    if sfd is not None and by_sfd[0] != orient:
        log.warning("SFD prefers orientation %s over the peaks' %s", by_sfd[0], orient)
    log.info("using orientation %s", orient)

    # A_V scale from the rings, where SFD is reliable.
    ebv_per, fit_n = FALLBACK_EBV_PER_MJYSR, 0
    results = []
    for i, (t, ra, dec, inside, ring) in enumerate(plan):
        v = sample(ra, dec, orient)
        vin, vring = v[inside], v[ring]
        vin = vin[np.isfinite(vin)]
        row = {"id": t.id, "kind": kinds[t.id], "outline": outline_key(t)}
        if vin.size == 0:
            continue
        clip = vin[vin <= np.percentile(vin, 99)] if vin.size > 20 else vin
        row.update(dust_mean=float(clip.mean()), dust_median=float(np.median(vin)), dust_p90=float(np.percentile(vin, 90)),
                   dust_bg=float(np.nanmedian(vring)) if np.isfinite(vring).any() else math.nan)
        if sfd is not None:
            e_in, e_ring = sfd.sample(ra[inside], dec[inside]), sfd.sample(ra[ring], dec[ring])
            row["sfd_mean"] = float(np.nanmean(e_in)) if np.isfinite(e_in).any() else math.nan
            row["sfd_bg"] = float(np.nanmedian(e_ring)) if np.isfinite(e_ring).any() else math.nan
        results.append(row)
        if i % 250 == 0:
            log.info("measured %d / %d", i, len(plan))
    if sfd is not None:
        pairs = np.array([(r["sfd_bg"], r["dust_bg"]) for r in results
                          if math.isfinite(r.get("sfd_bg", math.nan)) and math.isfinite(r["dust_bg"])
                          and 0.02 <= r["sfd_bg"] <= 0.5 and r["dust_bg"] > 1], dtype=float)
        if len(pairs) >= 50:
            ebv_per, fit_n = float(np.median(pairs[:, 0] / pairs[:, 1])), len(pairs)
    log.info("E(B-V) per MJy/sr at 857 GHz: %.4f (%s)", ebv_per, f"fitted on {fit_n} rings" if fit_n else "fallback")
    for r in results:
        for k in ("mean", "bg", "p90"):
            r[f"av_{k}"] = RV * ebv_per * max(r[f"dust_{k}"], 0.0) if math.isfinite(r[f"dust_{k}"]) else math.nan

    fields = ["id", "kind", "outline", "dust_mean", "dust_median", "dust_p90", "dust_bg", "av_mean", "av_bg", "av_p90",
              "sfd_mean", "sfd_bg"]
    args.out.parent.mkdir(parents=True, exist_ok=True)
    with args.out.open("w", newline="") as f:
        w = csv.DictWriter(f, fieldnames=fields, extrasaction="ignore")
        w.writeheader()
        for r in sorted(results, key=lambda r: r["id"]):
            w.writerow({k: (f"{v:.4g}" if isinstance(v, float) and math.isfinite(v) else ("" if isinstance(v, float) else v))
                        for k, v in r.items()})
    write_report(results, {t.id: t for t in targets}, scores, orient, ebv_per, fit_n, len(needed), time.time() - t0)


def write_report(results, by_id, scores, orient, ebv_per, fit_n, ntiles, seconds) -> None:
    lines = ["# Dust measurements (audit D5)", "",
             f"{len(results)} dark and reflection nebulae measured on Planck 857 GHz from {ntiles} tiles in "
             f"{seconds / 60:.1f} min.", "",
             "## Tile orientation", "", "| Orientation (swap, flip x, flip y) | Peak contrast (log10) | SFD correlation (Taurus) |",
             "|---|---|---|"]
    lines += [f"| {o}{' (used)' if o == orient else ''} | {p:.3f} | {c:.3f} |" for o, p, c in scores]
    lines += ["", f"Visual extinction: A_V = {RV} x {ebv_per:.4f} x I(857 GHz, MJy/sr)"
              + (f", the E(B-V) scale fitted on {fit_n} rings against SFD." if fit_n else ", the fallback scale (no SFD fit)."), ""]

    dark = [r for r in results if r["kind"] == "dark"]
    lines += ["## Lynds opacity class against measured dust (dark nebulae)", "",
              "The Lynds class (1 faintest to 6 darkest) is what ranking used before; it should rise with the dust.", "",
              "| Class | Targets | Median A_V in outline | 16th to 84th | Median above ring |", "|---|---|---|---|---|"]
    for c in range(1, 7):
        v = np.array([r["av_mean"] for r in dark if by_id[r["id"]].bright_class == c], dtype=float)
        x = np.array([r["av_mean"] - r["av_bg"] for r in dark if by_id[r["id"]].bright_class == c], dtype=float)
        v, x = v[np.isfinite(v)], x[np.isfinite(x)]
        if v.size:
            lines.append(f"| {c} | {v.size} | {np.median(v):.2f} | {np.percentile(v, 16):.2f} to {np.percentile(v, 84):.2f} "
                         f"| {np.median(x):.2f} |")
    av = np.array([r["av_mean"] for r in dark], dtype=float)
    av = av[np.isfinite(av)]
    if av.size:
        pct = np.percentile(av, [5, 25, 50, 75, 95]).round(2).tolist()
        lines += ["", f"Dark nebula A_V percentiles 5/25/50/75/95: {pct}", ""]
    lines += ["## Densest dark nebulae", "", "| Target | Size | A_V outline | A_V ring | 857 GHz MJy/sr |", "|---|---|---|---|---|"]
    for r in sorted(dark, key=lambda r: -r["av_mean"])[:20]:
        lines.append(f"| {r['id']} | {by_id[r['id']].maj:.0f}' | {r['av_mean']:.2f} | {r['av_bg']:.2f} | {r['dust_mean']:.0f} |")
    named = ["LDN1622", "LDN673", "LDN1251", "LDN1235", "LDN1495", "LDN1521", "LDN43", "LDN134", "LDN183", "LDN1228"]
    lines += ["", "## Known dark nebulae", "", "| Target | Lynds class | A_V outline | A_V ring |", "|---|---|---|---|"]
    for r in dark:
        if r["id"] in named:
            lines.append(f"| {r['id']} | {by_id[r['id']].bright_class} | {r['av_mean']:.2f} | {r['av_bg']:.2f} |")
    refl = np.array([r["av_mean"] for r in results if r["kind"] == "reflection"], dtype=float)
    refl = refl[np.isfinite(refl)]
    if refl.size:
        lines += ["", f"Reflection nebulae: {refl.size}, median A_V {np.median(refl):.2f} (shown on their pages only)."]
    (OUT / "DUST.md").write_text("\n".join(lines) + "\n")


if __name__ == "__main__":
    main()
