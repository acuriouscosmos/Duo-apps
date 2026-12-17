"""Phase 0 data check for the sky map: can the runner reach the NSNS HiPS servers, what do the tiles
look like, which pixel orientation the FITS tiles use, and how NSNS Hα compares with Finkbeiner.

Writes tools/skydata/out/: REPORT.md, orientation.json, properties/<server>-<survey>.txt.
Run on a GitHub runner (the hosts are not reachable from Claude's sandbox):
    python tools/skydata/probe.py --cache /tmp/hips --finkbeiner /tmp/Halpha_fwhm06_1024.fits
"""
from __future__ import annotations

import argparse
import json
import logging
import time
from pathlib import Path

import numpy as np

from hips import ORIENTATIONS, Finkbeiner, Survey, fetch, parse_properties, tangent_grid

log = logging.getLogger("probe")
HERE = Path(__file__).resolve().parent
OUT = HERE / "out"

SERVERS = {
    "gavo": "https://dc.g-vo.org/nsns/q/{name}/hips",
    "simg": "https://www.simg.de/nebulae3/dr0_2/{name}",
}
SURVEYS = ["halpha", "oiii", "sii", "sn_halpha", "sn_oiii", "sn_sii", "halpha8", "oiii8", "sii8", "ohs8"]
KEYS = ["obs_title", "hips_order", "hips_tile_format", "hips_tile_width", "hips_frame", "hips_pixel_cut",
        "hips_data_range", "hips_pixel_bitpix", "data_bunit", "hips_estsize", "moc_sky_fraction",
        "obs_copyright", "obs_copyright_url", "hips_release_date", "hips_pixel_scale"]

# Regions for the orientation check: (name, RA, Dec, half width in degrees).
REGIONS = [("Cygnus", 310.0, 42.0, 8.0), ("Cepheus-Cassiopeia", 345.0, 60.0, 8.0)]
FINE = 0.025      # degrees between NSNS samples
BLOCK = 10        # samples per side averaged into one comparison bin (0.25 deg)


def check_servers(report: list[str]) -> dict[str, dict[str, dict[str, str]]]:
    found: dict[str, dict[str, dict[str, str]]] = {}
    (OUT / "properties").mkdir(parents=True, exist_ok=True)
    report += ["## Servers and surveys", "", "| Server | Survey | Reached | Order | Format | Frame | Size estimate (KB) |",
               "|---|---|---|---|---|---|---|"]
    for server, pattern in SERVERS.items():
        found[server] = {}
        for name in SURVEYS:
            base = pattern.format(name=name)
            t0 = time.time()
            try:
                data = fetch(f"{base}/properties", retries=2, timeout=30)
            except Exception as e:  # unreachable host
                log.warning("%s %s: %s", server, name, e)
                data = None
            if data is None:
                report.append(f"| {server} | {name} | no | | | | |")
                continue
            props = parse_properties(data.decode(errors="replace"))
            found[server][name] = props
            (OUT / "properties" / f"{server}-{name}.txt").write_bytes(data)
            report.append(f"| {server} | {name} | yes ({time.time() - t0:.1f} s) | {props.get('hips_order', '')} | "
                          f"{props.get('hips_tile_format', '')} | {props.get('hips_frame', '')} | {props.get('hips_estsize', '')} |")
    report.append("")
    for server, surveys in found.items():
        for name, props in surveys.items():
            if name in ("halpha", "halpha8"):
                report.append(f"**{server} {name}:** " + "; ".join(f"{k}={props[k]}" for k in KEYS if k in props))
                report.append("")
    return found


def tile_sizes(surveys: dict[str, Survey], report: list[str]) -> None:
    report += ["## Tile sizes at NGC 7000 (bytes)", "", "| Survey | Order | Bytes | Notes |", "|---|---|---|---|"]
    ra, dec = np.array([314.75]), np.array([44.5])
    for name, s in surveys.items():
        ext = "fits" if not name.endswith("8") else "png"
        for order in range(3, s.max_order + 1):
            t, _ = s.pixels(order, ra, dec)
            path = s.download(order, int(t[0]), ext)
            note = ""
            if path is not None and ext == "fits":
                from astropy.io import fits
                with fits.open(path) as h:
                    hd = h[0].header
                    note = f"BITPIX {hd.get('BITPIX')}, BUNIT {hd.get('BUNIT', '')}, BSCALE {hd.get('BSCALE', 1)}"
            report.append(f"| {name} | {order} | {path.stat().st_size if path else 'missing'} | {note} |")
    report.append("")


def binned(values: np.ndarray, n: int) -> np.ndarray:
    v = values.reshape(n, n)
    m = n // BLOCK
    v = v[: m * BLOCK, : m * BLOCK].reshape(m, BLOCK, m, BLOCK)
    return np.nanmean(v, axis=(1, 3)).ravel()


def orientation(ha: Survey, fink: Finkbeiner, report: list[str]) -> dict:
    """Score each axis convention by how well order-3 NSNS Hα, binned to 0.25 deg, tracks Finkbeiner."""
    scores = np.zeros(len(ORIENTATIONS))
    ratios = []
    best_vals = {}
    for name, ra0, dec0, half in REGIONS:
        ra, dec, _, _ = tangent_grid(ra0, dec0, half, FINE)
        n = int(round(np.sqrt(ra.size)))
        bra, bdec, _, _ = tangent_grid(ra0, dec0, half, FINE)  # same grid; bin centres from block means
        f = binned(fink.sample(bra, bdec), n)
        for i, o in enumerate(ORIENTATIONS):
            v = binned(ha.sample(3, ra, dec, o), n)
            ok = np.isfinite(v) & np.isfinite(f) & (f > 0)
            r = np.corrcoef(np.log1p(np.clip(v[ok], 0, None)), np.log1p(f[ok]))[0, 1] if ok.sum() > 50 else np.nan
            scores[i] += np.nan_to_num(r)
            best_vals[(name, i)] = (v, f)
        log.info("%s scores %s", name, np.round(scores, 3))
    best = int(np.argmax(scores))
    order_sorted = np.sort(scores)[::-1]
    for name, *_ in REGIONS:
        v, f = best_vals[(name, best)]
        ok = np.isfinite(v) & np.isfinite(f) & (f > 10)
        ratios += list(v[ok] / f[ok])
    o = ORIENTATIONS[best]
    report += ["## Tile pixel orientation", "",
               "Score = summed correlation of log(1 + Hα) between NSNS order 3 (binned to 0.25°) and Finkbeiner, over "
               + ", ".join(r[0] for r in REGIONS) + ".", "",
               "| Swap axes | Flip columns | Flip rows | Score |", "|---|---|---|---|"]
    for i, (s, fx, fy) in enumerate(ORIENTATIONS):
        mark = " **(best)**" if i == best else ""
        report.append(f"| {s} | {fx} | {fy} | {scores[i]:.3f}{mark} |")
    report += ["", f"Margin over the next best: {order_sorted[0] - order_sorted[1]:.3f}.", ""]
    ratios = np.array(ratios)
    calib = {"bins": int(ratios.size), "median": float(np.median(ratios)) if ratios.size else None,
             "p16": float(np.percentile(ratios, 16)) if ratios.size else None,
             "p84": float(np.percentile(ratios, 84)) if ratios.size else None}
    report += ["## NSNS Hα against Finkbeiner", "",
               f"NSNS / Finkbeiner in 0.25° bins where Finkbeiner > 10 R: median {calib['median']:.2f} "
               f"(16th to 84th percentile {calib['p16']:.2f} to {calib['p84']:.2f}, {calib['bins']} bins).", ""] \
        if ratios.size else ["No overlapping bins for calibration.", ""]
    return {"swap": o[0], "flip_x": o[1], "flip_y": o[2], "scores": scores.tolist(), "calibration": calib}


def cross_order(ha: Survey, o, report: list[str]) -> None:
    """With the chosen orientation, every order should agree with order 3 at the same positions."""
    ra, dec, _, _ = tangent_grid(314.0, 44.0, 1.5, 0.01)
    n = int(round(np.sqrt(ra.size)))
    ref = binned(ha.sample(3, ra, dec, o), n)
    report += ["## Cross-order check (North America Nebula, 0.1° bins)", "", "| Order | Correlation with order 3 |", "|---|---|"]
    for order in range(4, ha.max_order + 1):
        v = binned(ha.sample(order, ra, dec, o), n)
        ok = np.isfinite(v) & np.isfinite(ref)
        r = np.corrcoef(v[ok], ref[ok])[0, 1] if ok.sum() > 10 else float("nan")
        report.append(f"| {order} | {r:.3f} |")
    report.append("")


def main() -> None:
    ap = argparse.ArgumentParser()
    ap.add_argument("--cache", type=Path, required=True)
    ap.add_argument("--finkbeiner", type=Path, required=True)
    args = ap.parse_args()
    logging.basicConfig(level=logging.INFO, format="%(asctime)s %(name)s %(levelname)s %(message)s")
    OUT.mkdir(parents=True, exist_ok=True)

    report = ["# Sky data check (Phase 0)", "", f"Run {time.strftime('%Y-%m-%d %H:%M UTC', time.gmtime())} by "
              ".github/workflows/sky-data.yml.", ""]
    found = check_servers(report)
    server = "gavo" if "halpha" in found.get("gavo", {}) else "simg"
    if "halpha" not in found.get(server, {}):
        report.append("**No server answered for linear Hα; stopping.**")
        (OUT / "REPORT.md").write_text("\n".join(report) + "\n")
        raise SystemExit(1)
    report += [f"Using **{server}** for tiles.", ""]

    surveys = {}
    for name in ("halpha", "oiii", "sii", "halpha8"):
        if name in found[server]:
            s = Survey(name, SERVERS[server].format(name=name), args.cache / server)
            s.properties()
            surveys[name] = s
    tile_sizes(surveys, report)

    fink = Finkbeiner(args.finkbeiner)
    result = orientation(surveys["halpha"], fink, report)
    o = (result["swap"], result["flip_x"], result["flip_y"])
    cross_order(surveys["halpha"], o, report)

    result.update({"server": server, "base": SERVERS[server], "frame": surveys["halpha"].frame,
                   "max_order": surveys["halpha"].max_order})
    (OUT / "orientation.json").write_text(json.dumps(result, indent=2) + "\n")
    (OUT / "REPORT.md").write_text("\n".join(report) + "\n")
    log.info("report written")


if __name__ == "__main__":
    main()
