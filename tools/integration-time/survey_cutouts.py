"""Survey cutouts for the integration-time study (Phase 3): NSNS DR0.2 hydrogen-alpha, [OIII] and [SII]
in rayleighs, resampled onto the pixel grid of Jake's FRA400 drizzle stacks.

Runs only in GitHub Actions (`.github/workflows/survey-cutouts.yml`): the survey hosts are not reachable
from Claude's sandbox or from the device shell. Reads `fields.json` (one grid per field, from the plate
solution of that field's deepest stack) and `tools/skydata/out/orientation.json`. Writes
`out/<field>.npz` (float16 line maps, float32 noise maps) and `out/SUMMARY.md`.

Grid: sample (i, j) sits at stack pixel (x_first + step_px * (i - margin), y_first + step_px * (j - margin));
`step_px` 5.5 is half of the 11 pixel (30.4 arcsec) element. Each sample is the mean of sub x sub survey
readings (nearest order-6 pixel, 6.4 arcsec) spread over the sample. Pixel to sky: tangent-plane offsets
(xi, eta, degrees) = M (pixel - c0) + t about (ra0, dec0).

Data: Northern Sky Narrowband Survey DR0.2 (Ziegenbalg, simg.de; GAVO mirror), CC BY-NC-SA 4.0, personal use.
"""
from __future__ import annotations

import argparse
import json
import logging
import sys
import time
import urllib.error
import urllib.request
import zlib
from collections import Counter
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

import numpy as np

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE.parent / "skydata"))
import hips  # noqa: E402
from hips import Survey, inverse_gnomonic  # noqa: E402

log = logging.getLogger("cutouts")
LINES = ["halpha", "oiii", "sii"]
NOISE = {"halpha": "sn_halpha", "oiii": "sn_oiii", "sii": "sn_sii"}
NOISE_ORDER = 4
NOISE_EVERY = 4            # noise maps are sampled on every 4th grid sample


GAVO = "https://dc.g-vo.org/nsns/q/"
SIMG = "https://www.simg.de/nebulae3/dr0_2/"
STATS: Counter = Counter()


def mirror_urls(url: str) -> list[str]:
    """The same file on GAVO and on simg.de; which host is tried first alternates from file to file."""
    if not url.startswith(GAVO) or "/hips/" not in url:
        return [url]
    name, rest = url[len(GAVO):].split("/hips/", 1)
    pair = [url, f"{SIMG}{name}/{rest}"]
    return pair if zlib.crc32(url.encode()) % 2 == 0 else pair[::-1]


def fetch_any(url: str, retries: int = 3, timeout: int = 20, deadline: float = 45.0) -> bytes | None:
    """GET from either host, giving up on a transfer that takes longer than `deadline` seconds. None on 404."""
    for attempt in range(retries):
        for u in mirror_urls(url):
            host = u.split("/")[2]
            t0 = time.time()
            try:
                req = urllib.request.Request(u, headers={"User-Agent": hips.USER_AGENT})
                with urllib.request.urlopen(req, timeout=timeout) as r:
                    chunks = []
                    while True:
                        c = r.read(1 << 16)
                        if not c:
                            break
                        chunks.append(c)
                        if time.time() - t0 > deadline:
                            raise TimeoutError("transfer too slow")
                STATS[host + " files"] += 1
                STATS[host + " seconds"] += time.time() - t0
                return b"".join(chunks)
            except urllib.error.HTTPError as e:
                if e.code == 404:
                    return None
                STATS[host + " failures"] += 1
            except Exception:  # timeouts and network hiccups: try the other host
                STATS[host + " failures"] += 1
        time.sleep(2 ** attempt)
    raise RuntimeError(f"giving up on {url}")


hips.fetch = fetch_any     # Survey.download and Survey.properties look the function up at call time


def grid_sky(f: dict, every: int = 1, sub: int | None = None):
    """RA/Dec (degrees) of every reading: arrays shaped (ny, nx, sub, sub)."""
    sub = f["sub"] if sub is None else sub
    m = f["margin"]
    i = np.arange(-m, f["nx"] + m)[::every]
    j = np.arange(-m, f["ny"] + m)[::every]
    offs = (np.arange(sub) - (sub - 1) / 2) / sub * f["step_px"]
    x = f["x_first"] + f["step_px"] * i[None, :, None, None] + offs[None, None, None, :]
    y = f["y_first"] + f["step_px"] * j[:, None, None, None] + offs[None, None, :, None]
    x, y = np.broadcast_arrays(x, y)
    mat, t, c0 = np.array(f["M"]), np.array(f["t"]), np.array(f["c0"])
    dx, dy = x - c0[0], y - c0[1]
    xi = mat[0, 0] * dx + mat[0, 1] * dy + t[0]
    eta = mat[1, 0] * dx + mat[1, 1] * dy + t[1]
    ra, dec = inverse_gnomonic(f["ra0"], f["dec0"], xi.ravel(), eta.ravel())
    return ra.reshape(x.shape), dec.reshape(x.shape)


def prefetch(survey: Survey, order: int, ra, dec, pool: ThreadPoolExecutor) -> int:
    tiles, _ = survey.pixels(order, ra.ravel()[::7], dec.ravel()[::7])
    wanted = [int(t) for t in np.unique(tiles)]
    list(pool.map(lambda t: survey.download(order, t), wanted))
    return len(wanted)


def main() -> int:
    logging.basicConfig(level=logging.INFO, format="%(asctime)s %(name)s %(message)s", datefmt="%H:%M:%S")
    ap = argparse.ArgumentParser()
    ap.add_argument("--cache", type=Path, required=True)
    ap.add_argument("--fields", type=Path, default=HERE / "fields.json")
    ap.add_argument("--out", type=Path, default=HERE / "out")
    ap.add_argument("--order", type=int, help="tile order for the line maps (default: the survey's deepest, 6)")
    ap.add_argument("--only", help="one field name from fields.json; skipped when its cutout already exists")
    args = ap.parse_args()
    meta = json.loads((HERE.parent / "skydata" / "out" / "orientation.json").read_text())
    orientation = (meta["swap"], meta["flip_x"], meta["flip_y"])
    surveys = {n: Survey(n, meta["base"].format(name=n), args.cache) for n in LINES + list(NOISE.values())}
    for s in surveys.values():
        s.properties()
    fields = json.loads(args.fields.read_text())
    if args.only:
        if (args.out / f"{args.only}.npz").exists():
            log.info("%s: cutout exists, skipped", args.only)
            return 0
        fields = {args.only: fields[args.only]}
    args.out.mkdir(parents=True, exist_ok=True)
    rows = []
    with ThreadPoolExecutor(max_workers=8) as pool:
        for name, f in fields.items():
            t0 = time.time()
            ra, dec = grid_sky(f)
            arrays: dict[str, np.ndarray] = {}
            stats = []
            for line in LINES:
                s = surveys[line]
                order = min(args.order or s.max_order, s.max_order)
                n_tiles = prefetch(s, order, ra, dec, pool)
                log.info("%s %s: %d tiles after %.0f s", name, line, n_tiles, time.time() - t0)
                v = s.sample(order, ra.ravel(), dec.ravel(), orientation).reshape(ra.shape)
                with np.errstate(all="ignore"):
                    mean = np.nanmean(v.reshape(v.shape[0], v.shape[1], -1), axis=2)
                arrays[line] = mean.astype(np.float16)
                stats.append((line, n_tiles, float(np.nanmedian(mean)), float(np.nanpercentile(mean, 99)),
                              float(np.isnan(mean).mean())))
            ran, decn = grid_sky(f, every=NOISE_EVERY, sub=1)
            for line, nn in NOISE.items():
                s = surveys[nn]
                order = min(NOISE_ORDER, s.max_order)
                prefetch(s, order, ran, decn, pool)
                arrays[f"var30_{line}"] = s.sample(order, ran.ravel(), decn.ravel(), orientation).reshape(
                    ran.shape[:2]).astype(np.float32)
            arrays["order"] = np.array(min(args.order or 6, 6))
            arrays["centre_radec"] = np.array([ra[ra.shape[0] // 2, ra.shape[1] // 2, 1, 1],
                                               dec[ra.shape[0] // 2, ra.shape[1] // 2, 1, 1]])
            np.savez_compressed(args.out / f"{name}.npz", **arrays)
            log.info("%s: %s in %.0f s", name, arrays["halpha"].shape, time.time() - t0)
            for line, n_tiles, med, p99, nan in stats:
                var = arrays[f"var30_{line}"]
                rows.append(f"| {name} | {line} | {n_tiles} | {med:.2f} | {p99:.1f} | {nan:.3f} | "
                            f"{float(np.sqrt(np.nanmedian(var))):.2f} |")
    summary = args.out / (f"SUMMARY-{args.only}.md" if args.only else "SUMMARY.md")
    summary.write_text(
        "# Survey cutouts for the integration-time study\n\n"
        f"Written {time.strftime('%Y-%m-%d %H:%M UTC', time.gmtime())}. Tile order {args.order or 6}. Downloads: "
        + ", ".join(f"{k} {v:.0f}" for k, v in sorted(STATS.items())) + ". "
        "Line maps are rayleighs on half-element samples (15.2 arcsec).\n\n"
        "| Field | Line | Tiles | Median R | 99th percentile R | No data | Noise per 30 arcsec pixel, R |\n"
        "|---|---|---|---|---|---|---|\n" + "\n".join(rows) + "\n")
    return 0


if __name__ == "__main__":
    sys.exit(main())
