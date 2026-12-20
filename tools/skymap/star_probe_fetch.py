"""Star removal review (2026-12-20): fetch a small set of survey tiles for study in the sandbox.

Read-only review tool, not part of the pack build. For each test field it takes the order-5 HiPS cell
holding the field centre and saves, under out/starprobe/:
  - the four order-6 FITS tiles of each emission line (halpha, oiii, sii), quantised to a small step,
  - the order-5 variance tiles (sn_*), the continuum (vc, sn_vc) and the survey's rgb8 PNG,
  - DSS2 colour JPEG tiles of the same four order-6 cells (same HEALPix grid, for a visual star check),
  - Gaia DR3 stars to G 18 around the cell (VizieR, with fallbacks).
The survey hosts are not reachable from the sandbox, so this runs in GitHub Actions (sky-tiles.yml,
stage starprobe) and the output is committed to the review branch.

    python tools/skymap/star_probe_fetch.py --cache /tmp/starprobe
"""
from __future__ import annotations

import argparse
import io
import json
import logging
import sys
import time
import urllib.parse
import urllib.request
from pathlib import Path

import healpy as hp
import numpy as np

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE.parent / "skydata"))
from hips import USER_AGENT, Survey  # noqa: E402

log = logging.getLogger("star_probe_fetch")
OUT = HERE / "out" / "starprobe"
SIMG = "https://www.simg.de/nebulae3/dr0_2/{name}"
GAVO = "https://dc.g-vo.org/nsns/q/{name}/hips"
DSS = "https://alasky.cds.unistra.fr/DSS/DSSColor"
LINES = ["halpha", "oiii", "sii"]
ORDER5 = ["sn_halpha", "sn_oiii", "sn_sii", "vc", "sn_vc"]
# Same centres as the cleaning probe, so sheets can be compared.
FIELDS = [("veil", "Veil, east (NGC 6992)", 313.75, 31.6),
          ("sh2-240", "Sh2-240", 84.75, 27.9),
          ("squid", "Squid (Ou 4)", 317.95, 59.98),
          ("nan", "North America", 314.7, 44.3),
          ("blank", "Blank field", 180.0, 50.0)]
GAIA_LIMIT = 18.0


def get(url: str, timeout: int = 600, data: bytes | None = None) -> bytes:
    req = urllib.request.Request(url, data=data, headers={"User-Agent": USER_AGENT})
    with urllib.request.urlopen(req, timeout=timeout) as r:
        return r.read()


def download(name: str, order: int, npix: int, ext: str, cache: Path) -> tuple[Path | None, str]:
    """One survey tile, simg.de first (fast for FITS), then GAVO. Returns the path and the host used."""
    for host, base in (("simg", SIMG), ("gavo", GAVO)):
        try:
            p = Survey(name, base.format(name=name), cache / host).download(order, npix, ext)
            if p is not None:
                return p, host
        except RuntimeError:
            log.warning("%s failed for %s %d/%d.%s", host, name, order, npix, ext)
    return None, ""


def read_fits(path: Path) -> np.ndarray:
    from astropy.io import fits
    with fits.open(path, memmap=False) as hdul:
        return np.asarray(hdul[0].data, dtype=np.float32)


def quantise(a: np.ndarray) -> dict[str, np.ndarray]:
    """Round to 1/8 of the neighbour-difference spread, then store zigzag row differences (small numbers)."""
    bad = ~np.isfinite(a)
    filled = np.where(bad, 0.0, a).astype(np.float64)
    d = np.abs(np.diff(filled, axis=-1))
    spread = 1.4826 * float(np.median(d[d > 0])) / np.sqrt(2) if np.any(d > 0) else 1.0
    step = 2.0 ** np.floor(np.log2(max(spread, 1e-12) / 8))
    q = np.round(filled / step).astype(np.int64)
    diff = np.diff(q, axis=-1, prepend=0)
    zz = np.where(diff >= 0, 2 * diff, -2 * diff - 1)
    dtype = np.uint16 if zz.max() < 65536 else np.uint32
    out = {"zz": zz.astype(dtype), "step": np.float64(step)}
    if bad.any():
        out["bad"] = np.packbits(bad)
        out["shape"] = np.array(a.shape)
    return out


def gaia(ra: float, dec: float, radius_deg: float) -> tuple[np.ndarray, str]:
    """Gaia DR3 (RA, Dec, G) to GAIA_LIMIT in a cone. Tries VizieR (two mirrors), then two TAP services."""
    sign = "+" if dec >= 0 else "-"
    asu = ("/viz-bin/asu-tsv?-source=I/355/gaiadr3&-c=" + urllib.parse.quote(f"{ra:.5f}{sign}{abs(dec):.5f}")
           + f"&-c.rm={radius_deg * 60:.1f}&-out=RA_ICRS,DE_ICRS,Gmag&Gmag=%3C{GAIA_LIMIT}&-out.max=unlimited")
    adql = ("SELECT ra, dec, phot_g_mean_mag FROM {table} WHERE phot_g_mean_mag < %s AND "
            "1=CONTAINS(POINT('ICRS', ra, dec), CIRCLE('ICRS', %.5f, %.5f, %.3f))" % (GAIA_LIMIT, ra, dec, radius_deg))
    viz_adql = ('SELECT RA_ICRS, DE_ICRS, Gmag FROM "I/355/gaiadr3" WHERE Gmag < %s AND '
                "1=CONTAINS(POINT('ICRS', RA_ICRS, DE_ICRS), CIRCLE('ICRS', %.5f, %.5f, %.3f))"
                % (GAIA_LIMIT, ra, dec, radius_deg))

    def tap(base: str, query: str) -> bytes:
        body = urllib.parse.urlencode({"REQUEST": "doQuery", "LANG": "ADQL", "FORMAT": "csv",
                                       "MAXREC": "2000000", "QUERY": query}).encode()
        return get(base + "/sync", data=body)

    routes = [
        ("vizier.cds", lambda: get("https://vizier.cds.unistra.fr" + asu)),
        ("vizier.cfa", lambda: get("https://vizier.cfa.harvard.edu" + asu)),
        ("tapvizier", lambda: tap("https://tapvizier.cds.unistra.fr/TAPVizieR/tap", viz_adql)),
        ("ari", lambda: tap("https://gaia.ari.uni-heidelberg.de/tap", adql.format(table="gaiadr3.gaia_source_lite"))),
    ]
    for name, call in routes:
        t0 = time.time()
        try:
            raw = call()
        except Exception as e:  # any failure moves on to the next route
            log.warning("Gaia via %s failed: %s", name, e)
            continue
        rows = []
        for line in raw.decode("utf-8", "replace").splitlines():
            parts = line.replace(",", "\t").replace(";", "\t").split("\t") if ("\t" in line or "," in line) else line.split()
            if len(parts) < 3:
                continue
            try:
                rows.append((float(parts[0]), float(parts[1]), float(parts[2])))
            except ValueError:
                continue
        log.info("Gaia via %s: %d stars, %.1f MB, %.0f s", name, len(rows), len(raw) / 1e6, time.time() - t0)
        if len(rows) >= 50:
            return np.array(rows, dtype=np.float64), name
        log.warning("Gaia via %s gave %d rows; first 300 bytes: %r", name, len(rows), raw[:300])
    return np.zeros((0, 3)), ""


def run(cache: Path):
    OUT.mkdir(parents=True, exist_ok=True)
    meta: dict = {"fields": {}, "properties": {}}
    for name in LINES + ORDER5 + ["rgb8"]:
        for host, base in (("simg", SIMG), ("gavo", GAVO)):
            try:
                meta["properties"][f"{host}-{name}"] = get(base.format(name=name) + "/properties", 60).decode("utf-8", "replace")
                break
            except Exception as e:
                log.warning("properties %s %s: %s", host, name, e)
    for slug, title, ra, dec in FIELDS:
        cell = int(hp.ang2pix(1 << 5, ra, dec, nest=True, lonlat=True))
        tiles6 = [cell * 4 + k for k in range(4)]
        arrays: dict[str, np.ndarray] = {}
        info = {"title": title, "ra": ra, "dec": dec, "cell5": cell, "tiles6": tiles6, "hosts": {}, "missing": []}
        t0 = time.time()
        for ln in LINES:
            for t in tiles6:
                p, host = download(ln, 6, t, "fits", cache)
                if p is None:
                    info["missing"].append(f"{ln}/6/{t}")
                    continue
                info["hosts"][f"{ln}/6/{t}"] = host
                for k, v in quantise(read_fits(p)).items():
                    arrays[f"{ln}_6_{t}_{k}"] = v
        for name in ORDER5:
            p, host = download(name, 5, cell, "fits", cache)
            if p is None:
                info["missing"].append(f"{name}/5/{cell}")
                continue
            a = read_fits(p)
            info["hosts"][f"{name}/5/{cell}"] = host
            info[f"shape_{name}"] = list(a.shape)
            arrays[f"{name}_5_{cell}"] = a.astype(np.float16) if name.startswith("sn_") else a
        p, host = download("rgb8", 5, cell, "png", cache)
        if p is not None:
            (OUT / f"{slug}-rgb8-5-{cell}.png").write_bytes(p.read_bytes())
        for t in tiles6:
            try:
                d = (t // 10000) * 10000
                (OUT / f"{slug}-dss-6-{t}.jpg").write_bytes(get(f"{DSS}/Norder6/Dir{d}/Npix{t}.jpg", 120))
            except Exception as e:
                log.warning("DSS2 tile %d: %s", t, e)
                info["missing"].append(f"dss/6/{t}")
        stars, route = gaia(ra, dec, 1.45)
        info["gaia_route"], info["gaia_count"] = route, int(len(stars))
        if len(stars):
            arrays["gaia_ra"], arrays["gaia_dec"] = stars[:, 0], stars[:, 1]
            arrays["gaia_g"] = stars[:, 2].astype(np.float32)
        buf = io.BytesIO()
        np.savez_compressed(buf, **arrays)
        (OUT / f"{slug}.npz").write_bytes(buf.getvalue())
        info["npz_mb"] = round(len(buf.getvalue()) / 1e6, 2)
        info["seconds"] = round(time.time() - t0)
        meta["fields"][slug] = info
        log.info("%s: cell %d, %.1f MB, %d Gaia stars (%s), missing %s, %d s", slug, cell, info["npz_mb"],
                 info["gaia_count"], route, info["missing"], info["seconds"])
    (OUT / "fetch.json").write_text(json.dumps(meta, indent=1))


def main():
    logging.basicConfig(level=logging.INFO, format="%(asctime)s %(name)s %(levelname)s %(message)s")
    ap = argparse.ArgumentParser()
    ap.add_argument("--cache", type=Path, default=Path("/tmp/starprobe"))
    run(ap.parse_args().cache)


if __name__ == "__main__":
    main()
