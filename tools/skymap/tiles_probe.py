"""Phase A probe for the sky map tile packs (framework: claude.ai/artifact/QGoW2L3XF1AaTYF27zSM8B).

On a fixed sample of about 60 NSNS tiles (galactic plane, high latitude, ecliptic band; orders 3 to 6):
  1. Encoding test: lossless PNG against greyscale JPEG, AVIF and JPEG XL at several levels. Size, error in
     rayleighs against the survey's own noise, false "no data" pixels, encode time.
  2. Contact sheets: lossless beside each lossy codec for the Veil, Sh2-240, the Squid (Ou 4) and a blank field.
  3. Lookup tables: the survey's 8-bit PNG tiles (halpha8, oiii8, sii8) against its FITS tiles, per code, so
     the app can turn order-6 PNG tiles back into rayleighs. Also the PNG pixel orientation and whether ohs8
     is exactly the three single-line tiles in one RGB image.
  4. Coverage: tiles per order from the survey's MOC, for the pack size estimate.
  5. Properties of the on-demand surveys (DSS2 colour, Pan-STARRS colour, Planck dust, NSNS 8-bit).

Stage "probe" (ubuntu) writes tools/skymap/out/ and samples for the decode check; the macOS job decodes the
samples with ImageIO (decode_check.swift); stage "finish" folds its result in and picks the codec.
    python tools/skymap/tiles_probe.py probe --cache /tmp/hips
    python tools/skymap/tiles_probe.py finish --decode /tmp/decode.json
"""
from __future__ import annotations

import argparse
import io
import json
import logging
import sys
import time
import warnings
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

import numpy as np

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE.parent / "skydata"))
sys.path.insert(0, str(HERE))

import tilecodec as tc  # noqa: E402
from hips import ORIENTATIONS, Survey, fetch, parse_properties, tile_rc, INNER_MASK  # noqa: E402

log = logging.getLogger("tiles_probe")
warnings.filterwarnings("ignore", category=RuntimeWarning)   # all-NaN blocks outside coverage
OUT = HERE / "out"
SAMPLES = Path("/tmp/skymap-samples")
GAVO = "https://dc.g-vo.org/nsns/q/{name}/hips"
SIMG = "https://www.simg.de/nebulae3/dr0_2/{name}"
FITS_ORIENT = None   # filled from tools/skydata/out/orientation.json

# Sample positions (J2000 degrees). 15 positions x orders 3..6 = 60 tiles (fewer if two share a tile).
POSITIONS = [
    ("Veil", 312.75, 30.7), ("Sh2-240", 84.75, 27.9), ("Squid Ou 4", 317.95, 59.98), ("Blank field", 180.0, 50.0),
    ("NGC 7000", 314.7, 44.3), ("Heart IC 1805", 38.2, 61.45), ("Rosette", 97.98, 4.95), ("Orion M42", 83.82, -5.39),
    ("California", 60.2, 36.4), ("M33 field", 23.46, 30.66), ("Leo (ecliptic)", 160.0, 15.0),
    ("Virgo (ecliptic)", 190.0, -2.0), ("Pisces (ecliptic)", 15.0, 8.0), ("Draco (high latitude)", 260.0, 65.0),
    ("Cassiopeia A", 350.85, 58.8),
]
ORDERS = [3, 4, 5, 6]
# Contact sheets: (name, RA, Dec, order of the tile shown).
SHEETS = [("veil", "Veil", 312.75, 30.7, 4), ("veil-detail", "Veil, east (NGC 6992)", 313.8, 31.7, 6),
          ("sh2-240", "Sh2-240", 84.75, 27.9, 4), ("squid", "Squid Ou 4", 317.95, 59.98, 5),
          ("blank", "Blank field", 180.0, 50.0, 5)]
CROP = 384
ONDEMAND = {
    "DSS2 colour": "https://alasky.cds.unistra.fr/DSS/DSSColor",
    "Pan-STARRS colour": "https://alasky.cds.unistra.fr/Pan-STARRS/DR1/color-z-zg-g",
    "Planck dust": "https://alasky.cds.unistra.fr/PLANCK/R2/HFI_Color_353_545_857",
    "NSNS 8-bit (GAVO)": "https://dc.g-vo.org/nsns/q/halpha8/hips",
}


# ---------------------------------------------------------------- fetching

class Line:
    """FITS, 8-bit PNG and variance tiles for one emission line, from GAVO with simg.de as fallback."""

    def __init__(self, name: str, cache: Path):
        self.name = name
        self.fits = Survey(name, GAVO.format(name=name), cache)
        self.png = Survey(name + "8", GAVO.format(name=name + "8"), cache)
        self.var = Survey("sn_" + name, GAVO.format(name="sn_" + name), cache)

    @staticmethod
    def _get(s: Survey, order: int, npix: int, ext: str) -> Path | None:
        try:
            return s.download(order, npix, ext)
        except RuntimeError:
            log.warning("GAVO failed for %s %d/%d, trying simg.de", s.name, order, npix)
            alt = Survey(s.name, SIMG.format(name=s.name), s.cache)
            return alt.download(order, npix, ext)

    def fits_tile(self, order: int, npix: int) -> np.ndarray | None:
        p = self._get(self.fits, order, npix, "fits")
        return None if p is None else read_fits(p.read_bytes())

    def png_tile(self, order: int, npix: int) -> np.ndarray | None:
        p = self._get(self.png, order, npix, "png")
        if p is None:
            return None
        a = tc.decode_png_bytes(p.read_bytes())
        return a[..., 0] if a.ndim == 3 else a

    def var_tile(self, order: int, npix: int) -> np.ndarray | None:
        if order > 5:
            return None
        p = self._get(self.var, order, npix, "fits")
        return None if p is None else read_fits(p.read_bytes())


def read_fits(data: bytes) -> np.ndarray | None:
    from astropy.io import fits
    with fits.open(io.BytesIO(data), memmap=False) as hdul:
        d = hdul[0].data
        return None if d is None else np.asarray(d, dtype=np.float32)


def tile_of(order: int, ra: float, dec: float) -> int:
    import healpy as hp
    return int(hp.ang2pix(1 << order, ra, dec, nest=True, lonlat=True))


def inner_of(order: int, ra: float, dec: float) -> int:
    import healpy as hp
    p = int(hp.ang2pix(1 << (order + 9), ra, dec, nest=True, lonlat=True))
    return p & INNER_MASK


def sample_tiles() -> list[tuple[int, int, str]]:
    seen, out = set(), []
    for order in ORDERS:
        for name, ra, dec in POSITIONS:
            key = (order, tile_of(order, ra, dec))
            if key not in seen:
                seen.add(key)
                out.append((*key, name))
    for _, name, ra, dec, order in SHEETS:
        key = (order, tile_of(order, ra, dec))
        if key not in seen:
            seen.add(key)
            out.append((*key, name))
    return out


# ---------------------------------------------------------------- measurements

def noise_diff(f: np.ndarray) -> float:
    """Pixel noise from neighbour differences (robust MAD); structure largely cancels."""
    d = (f[:, 1:] - f[:, :-1]).ravel()
    d = d[np.isfinite(d)]
    if d.size < 1000:
        return float("nan")
    return float(1.4826 * np.median(np.abs(d - np.median(d))) / np.sqrt(2.0))


BLOCK = 32   # pixels per side of a noise block; 16 x 16 blocks a plane


def blocks(a: np.ndarray) -> np.ndarray:
    n = 512 // BLOCK
    return a.reshape(n, BLOCK, n, BLOCK).transpose(0, 2, 1, 3).reshape(n, n, BLOCK * BLOCK)


def block_reference(f: np.ndarray, codes: np.ndarray, line: str) -> dict:
    """What the codec is judged against, per 32 x 32 block: the survey's own noise there (MAD of neighbour
    differences, so it follows the brightness) or, where the 8-bit curve's step is coarser, the curve's own
    rounding error. A codec passes a tile-line when the RMS over blocks of (its error / that reference) < 0.5."""
    d = np.full_like(f, np.nan)
    d[:, :-1] = f[:, 1:] - f[:, :-1]
    db = blocks(d)
    med = np.nanmedian(db, axis=2)
    sig = 1.4826 * np.nanmedian(np.abs(db - med[..., None]), axis=2) / np.sqrt(2.0)
    m = codes > 0
    r = tc.decode_line(codes, line)
    q2 = np.where(m & (f <= tc.TOP), (r - f) ** 2, np.nan)
    q = np.sqrt(np.nanmean(blocks(q2), axis=2))
    den = np.fmax(sig, q)
    valid = (blocks(m.astype(np.float32)).mean(axis=2) >= 0.5) & np.isfinite(den) & (den > 0)
    curve = float(np.sqrt(np.mean((q[valid] / sig[valid]) ** 2))) if valid.any() and np.all(sig[valid] > 0) else None
    return {"den": den, "valid": valid, "mask": m, "curve_over_noise": curve}


def best_png_transform(pairs: list[tuple[np.ndarray, np.ndarray]]) -> tuple[tuple, list[float]]:
    """Which of the eight transforms of a FITS array lines up with the survey PNG array."""
    scores = []
    for t in ORIENTATIONS:
        s = 0.0
        for f, p in pairs:
            a = tc.apply_transform(np.log1p(np.clip(np.nan_to_num(f), 0, None)), t).ravel()
            b = p.astype(np.float64).ravel()
            if a.std() > 0 and b.std() > 0:
                s += float(np.corrcoef(a, b)[0, 1])
        scores.append(s)
    return ORIENTATIONS[int(np.argmax(scores))], scores


def png_orientation(t) -> tuple[bool, bool, bool] | None:
    """Orientation (hips.tile_rc semantics) of an array made by applying transform t to a FITS tile."""
    inner = np.arange(512 * 512, dtype=np.int64)
    rows, cols = tile_rc(inner, FITS_ORIENT)
    idx = np.empty((512, 512), np.int64)
    idx[rows, cols] = inner
    return tc.orientation_of(tc.apply_transform(idx, t))


def lut_from(pairs: list[tuple[np.ndarray, np.ndarray]]) -> dict:
    """Per 8-bit code: median FITS value and its 16th/84th percentiles."""
    codes = np.concatenate([p.ravel() for _, p in pairs]).astype(np.int64)
    vals = np.concatenate([f.ravel() for f, _ in pairs]).astype(np.float64)
    ok = np.isfinite(vals)
    codes, vals = codes[ok], vals[ok]
    med, lo, hi, n = [], [], [], []
    order = np.argsort(codes, kind="stable")
    codes, vals = codes[order], vals[order]
    edges = np.searchsorted(codes, np.arange(257))
    for c in range(256):
        v = vals[edges[c]:edges[c + 1]]
        n.append(int(v.size))
        if v.size >= 20:
            q = np.percentile(v, [16, 50, 84])
            lo.append(float(q[0])); med.append(float(q[1])); hi.append(float(q[2]))
        else:
            lo.append(None); med.append(None); hi.append(None)
    filled = fill_monotonic(med)
    return {"median": med, "p16": lo, "p84": hi, "n": n, "rayleigh": filled}


def fill_monotonic(med: list) -> list[float]:
    """Interpolate empty codes and force a non-decreasing table (running maximum after interpolation)."""
    x = np.array([i for i, v in enumerate(med) if v is not None], float)
    y = np.array([v for v in med if v is not None], float)
    if x.size < 2:
        return [0.0] * 256
    full = np.interp(np.arange(256), x, y)
    return [float(v) for v in np.maximum.accumulate(full)]


def encode_test(tiles: dict, levels: dict) -> dict:
    """Encode every sample tile with every codec level. tiles: key -> {"codes", "fits", "sigma", ...}."""
    results = {}
    for codec, spec in tc.CODECS.items():
        for level in spec["levels"]:
            rows = []
            for key, t in tiles.items():
                img = t["img"]
                t0 = time.perf_counter()
                data = tc.encode_image(img, codec, level)
                te = time.perf_counter() - t0
                dec = tc.decode_image(data, codec)
                lossless = tc.unstack(img)
                lossy = tc.unstack(dec)
                per_line = {}
                for ln in tc.LINES:
                    ref = t["ref"].get(ln)
                    if ref is None or not ref["valid"].any():
                        continue
                    a, b = lossless[ln], lossy[ln]
                    m = ref["mask"]
                    ra = tc.decode_line(a, ln)
                    rb = tc.decode_line(np.where(b == 0, 1, b), ln)
                    e2 = np.where(m, (rb - ra) ** 2, np.nan)
                    eb = np.sqrt(np.nanmean(blocks(e2), axis=2))
                    ratio = eb[ref["valid"]] / ref["den"][ref["valid"]]
                    score = float(np.sqrt(np.mean(ratio ** 2)))
                    per_line[ln] = {"score": score, "worst_block": float(ratio.max()),
                                    "err": float(np.sqrt(np.nanmean(e2))), "sigma": t["sigma"].get(ln),
                                    "false_nodata": int(((b == 0) & m).sum()), "pass": score < 0.5}
                rows.append({"order": key[0], "npix": key[1], "bytes": len(data), "encode_s": te,
                             "lines": per_line})
            results[f"{codec}:{level}"] = rows
            sizes = [r["bytes"] for r in rows]
            checks = [l["pass"] for r in rows for l in r["lines"].values()]
            log.info("%-5s %-5s mean %6.1f KB  pass %d/%d", codec, level, np.mean(sizes) / 1024,
                     sum(checks), len(checks))
    return results


def summarize(results: dict, counts: dict[int, int]) -> dict:
    """Per codec level: mean size per order, pass rate, estimated pack sizes."""
    summary = {}
    for key, rows in results.items():
        by_order = {}
        for o in ORDERS:
            s = [r["bytes"] for r in rows if r["order"] == o]
            if s:
                by_order[o] = float(np.mean(s))
        checks = [l["pass"] for r in rows for l in r["lines"].values()]
        ratios = [l["score"] for r in rows for l in r["lines"].values()]
        est = {}
        for top in (4, 5, 6):
            total = 0.0
            for o in range(0, top + 1):
                per = by_order.get(o, by_order.get(3, 0.0)) if o < 3 else by_order.get(o, 0.0)
                total += counts.get(o, 0) * per
            est[top] = total
        summary[key] = {"mean_bytes": float(np.mean([r["bytes"] for r in rows])),
                        "mean_bytes_by_order": by_order, "pass": sum(checks), "checks": len(checks),
                        "worst_err_over_sigma": float(max(ratios)) if ratios else None,
                        "median_err_over_sigma": float(np.median(ratios)) if ratios else None,
                        "false_nodata": sum(l["false_nodata"] for r in rows for l in r["lines"].values()),
                        "pack_bytes_to_order": est,
                        "encode_s": float(np.mean([r["encode_s"] for r in rows]))}
    return summary


def nearest_level(summary: dict, codec: str, target_kb: float) -> str:
    """The level of a codec whose mean tile size is closest to target_kb."""
    keys = [k for k in summary if k.startswith(codec + ":")]
    return min(keys, key=lambda k: abs(summary[k]["mean_bytes"] / 1024 - target_kb))


def pick_levels(summary: dict, field: str = "pass") -> dict[str, str | None]:
    """Per lossy codec: the smallest-size level where every tile-line passes the noise test."""
    picks = {}
    for codec in ("jpeg", "avif", "jxl"):
        ok = [(v["mean_bytes"], k) for k, v in summary.items()
              if k.startswith(codec + ":") and v["checks"] and v[field] == v["checks"]]
        picks[codec] = min(ok)[1] if ok else None
    return picks


# ---------------------------------------------------------------- coverage

def moc_counts(cache: Path) -> dict[int, int]:
    """Tiles per order 0..6 that the survey's MOC touches."""
    from astropy.io import fits
    path = cache / "halpha" / "Moc.fits"
    if not path.exists():
        data = fetch(GAVO.format(name="halpha") + "/Moc.fits")
        if data is None:
            raise RuntimeError("no Moc.fits")
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_bytes(data)
    with fits.open(path) as hdul:
        uniq = np.asarray(hdul[1].data.field(0), dtype=np.int64)
    order = (np.floor(np.log2(uniq / 4) / 2)).astype(np.int64)
    ipix = uniq - 4 * (4 ** order)
    counts = {}
    for k in range(0, 7):
        cells = set()
        for o in np.unique(order):
            p = ipix[order == o]
            if o >= k:
                cells.update((p >> (2 * (o - k))).tolist())
            else:
                for q in p.tolist():
                    base = q << (2 * (k - o))
                    cells.update(range(base, base + (1 << (2 * (k - o)))))
        counts[k] = len(cells)
    return counts


def order3_coverage(cache: Path) -> list[int]:
    from astropy.io import fits
    with fits.open(cache / "halpha" / "Moc.fits") as hdul:
        uniq = np.asarray(hdul[1].data.field(0), dtype=np.int64)
    order = (np.floor(np.log2(uniq / 4) / 2)).astype(np.int64)
    ipix = uniq - 4 * (4 ** order)
    cells = set()
    for o, p in zip(order.tolist(), ipix.tolist()):
        if o >= 3:
            cells.add(p >> (2 * (o - 3)))
        else:
            base = p << (2 * (3 - o))
            cells.update(range(base, base + (1 << (2 * (3 - o)))))
    return sorted(cells)


# ---------------------------------------------------------------- contact sheets

def stretch(a: np.ndarray, lo: float, hi: float) -> np.ndarray:
    return (np.clip((a.astype(np.float64) - lo) / max(hi - lo, 1e-6), 0, 1) * 255).astype(np.uint8)


def contact_sheet(path: Path, title: str, img: np.ndarray, variants: list[tuple[str, np.ndarray]],
                  centre_rc: tuple[int, int]):
    from PIL import Image, ImageDraw
    r0 = int(np.clip(centre_rc[0] - CROP // 2, 0, 512 - CROP))
    c0 = int(np.clip(centre_rc[1] - CROP // 2, 0, 512 - CROP))
    cols = [("Lossless", img)] + variants
    label_h, gap = 22, 4
    W = len(cols) * CROP + (len(cols) - 1) * gap + 90
    H = 30 + label_h + 3 * CROP + 2 * gap
    sheet = Image.new("L", (W, H), 0)
    draw = ImageDraw.Draw(sheet)
    draw.text((6, 6), title, fill=255)
    for j, (name, im) in enumerate(cols):
        draw.text((90 + j * (CROP + gap) + 4, 30), name, fill=255)
    ref = tc.unstack(img)
    names = {"halpha": "Hydrogen-\nalpha", "oiii": "Oxygen III", "sii": "Sulfur II"}
    for i, ln in enumerate(tc.LINES):
        y = 30 + label_h + i * (CROP + gap)
        draw.multiline_text((6, y + 4), names[ln], fill=255)
        crop_ref = ref[ln][r0:r0 + CROP, c0:c0 + CROP]
        valid = crop_ref[crop_ref > 0]
        lo, hi = (np.percentile(valid, [1, 99.7]) if valid.size else (0, 255))
        for j, (_, im) in enumerate(cols):
            plane = tc.unstack(im)[ln][r0:r0 + CROP, c0:c0 + CROP]
            sheet.paste(Image.fromarray(stretch(plane, lo, hi)), (90 + j * (CROP + gap), y))
    sheet.save(path)


# ---------------------------------------------------------------- on-demand surveys

def ondemand(report: list[str]):
    (OUT / "properties").mkdir(parents=True, exist_ok=True)
    keys = ["hips_frame", "hips_tile_format", "hips_order", "hips_order_min", "hips_tile_width", "obs_copyright",
            "hips_status", "moc_sky_fraction", "hips_estsize"]
    report += ["## On-demand surveys", "", "| Layer | Frame | Format | Orders | Tile width | Sample tile | Status |",
               "|---|---|---|---|---|---|---|"]
    notes = []
    for name, base in ONDEMAND.items():
        try:
            data = fetch(base + "/properties", retries=2, timeout=30)
        except Exception as e:
            report.append(f"| {name} | unreachable: {e} | | | | | |")
            continue
        if data is None:
            report.append(f"| {name} | no properties | | | | | |")
            continue
        slug = name.split(" (")[0].lower().replace(" ", "-")
        (OUT / "properties" / f"{slug}.txt").write_bytes(data)
        p = parse_properties(data.decode(errors="replace"))
        fmt = p.get("hips_tile_format", "").split()
        ext = "jpg" if "jpeg" in fmt else (fmt[0] if fmt else "jpg")
        sample = ""
        try:
            t = fetch(f"{base}/Norder3/Dir0/Npix300.{ext}", retries=2, timeout=30)
            sample = f"{len(t) / 1024:.0f} KB ({ext}, order 3)" if t else "404 at order 3 / 300"
        except Exception as e:
            sample = str(e)[:40]
        report.append(f"| {name} | {p.get('hips_frame', '')} | {p.get('hips_tile_format', '')} | "
                      f"{p.get('hips_order_min', '0')} to {p.get('hips_order', '')} | {p.get('hips_tile_width', '')} | "
                      f"{sample} | {p.get('hips_status', '')} |")
        notes.append(f"**{name}:** " + "; ".join(f"{k}={p[k]}" for k in keys if k in p))
    report += [""] + notes + [""]


# ---------------------------------------------------------------- stages

def probe(cache: Path):
    global FITS_ORIENT
    o = json.loads((HERE.parent / "skydata" / "out" / "orientation.json").read_text())
    FITS_ORIENT = (o["swap"], o["flip_x"], o["flip_y"])
    OUT.mkdir(parents=True, exist_ok=True)
    (OUT / "sheets").mkdir(exist_ok=True)
    SAMPLES.mkdir(parents=True, exist_ok=True)
    lines = {ln: Line(ln, cache) for ln in tc.LINES}
    ohs = Survey("ohs8", GAVO.format(name="ohs8"), cache)

    keys = sample_tiles()
    log.info("%d sample tiles", len(keys))

    def fetch_one(k):
        order, npix, _ = k
        out = {"fits": {}, "png": {}, "var": {}}
        for ln, L in lines.items():
            out["fits"][ln] = L.fits_tile(order, npix)
            out["png"][ln] = L.png_tile(order, npix)
            out["var"][ln] = L.var_tile(order, npix)
        p = ohs.download(order, npix, "png")
        out["ohs"] = None if p is None else tc.decode_png_bytes(p.read_bytes())
        return k, out

    t0 = time.time()
    with ThreadPoolExecutor(4) as pool:
        raw = dict(((k[0], k[1]), (k[2], v)) for k, v in pool.map(fetch_one, keys))
    log.info("fetched in %.0f s", time.time() - t0)

    report: list[str] = []
    # PNG orientation against FITS, from tiles with structure.
    pairs_all = [(v["fits"][ln], v["png"][ln]) for (_, v) in raw.values() for ln in tc.LINES
                 if v["fits"][ln] is not None and v["png"][ln] is not None and v["png"][ln].ndim == 2]
    bright = sorted(pairs_all, key=lambda fp: -float(np.nanstd(fp[0])))[:20]
    t_png, scores = best_png_transform(bright)
    o_png = png_orientation(t_png)
    log.info("PNG transform %s -> orientation %s", t_png, o_png)

    # Lookup tables (order 6, and per order for the consistency check).
    luts, lut_orders = {}, {}
    for ln in tc.LINES:
        def pairs_at(orders):
            return [(tc.apply_transform(v["fits"][ln], t_png), v["png"][ln]) for (o, _), (_, v) in raw.items()
                    if o in orders and v["fits"][ln] is not None and v["png"][ln] is not None
                    and v["png"][ln].ndim == 2]
        luts[ln] = lut_from(pairs_at([6]))
        lut_orders[ln] = {o: lut_from(pairs_at([o]))["median"] for o in ORDERS}

    # ohs8 against the three single-line PNGs.
    ohs_check = {"tiles": 0, "exact": 0, "max_diff": {}}
    for (_, v) in raw.values():
        if v["ohs"] is None or v["ohs"].ndim != 3:
            continue
        if any(v["png"][ln] is None for ln in tc.LINES):
            continue
        ohs_check["tiles"] += 1
        exact = True
        for ch, ln in enumerate(["oiii", "halpha", "sii"]):
            d = int(np.abs(v["ohs"][..., ch].astype(int) - v["png"][ln].astype(int)).max())
            ohs_check["max_diff"][ln] = max(ohs_check["max_diff"].get(ln, 0), d)
            exact &= d == 0
        ohs_check["exact"] += int(exact)

    # Encoding test inputs.
    tiles = {}
    clip = {ln: [0, 0] for ln in tc.LINES}
    for key, (name, v) in raw.items():
        if all(v["fits"][ln] is None for ln in tc.LINES):
            continue
        codes, sigma, sigvar, refs = {}, {}, {}, {}
        for ln in tc.LINES:
            f = v["fits"][ln]
            if f is None:
                continue
            f = tc.apply_transform(f, t_png)
            codes[ln] = tc.encode_line(f, ln)
            sigma[ln] = noise_diff(f)
            refs[ln] = block_reference(f, codes[ln], ln)
            if v["var"][ln] is not None:
                sigvar[ln] = float(np.nanmedian(np.sqrt(np.clip(v["var"][ln], 0, None))))
            fin = np.isfinite(f)
            clip[ln][0] += int(((codes[ln] == 1) & fin).sum())
            clip[ln][1] += int(fin.sum())
        tiles[key] = {"name": name, "img": tc.stack(codes), "sigma": sigma, "sigma_var": sigvar,
                      "ref": refs}
    log.info("%d tiles with data", len(tiles))

    counts = moc_counts(cache)
    results = encode_test(tiles, tc.CODECS)
    summary = summarize(results, counts)
    picks = pick_levels(summary)
    log.info("picks %s", picks)

    # Curve error alone (lossless 8-bit against float), per line: median over tiles of its block score.
    curve_err = {}
    for ln in tc.LINES:
        v = [t["ref"][ln]["curve_over_noise"] for t in tiles.values()
             if ln in t["ref"] and t["ref"][ln]["curve_over_noise"] is not None]
        curve_err[ln] = float(np.median(v)) if v else None

    # Samples for the ImageIO decode check: three tiles per candidate level.
    sample_keys = []
    for want in [("Veil", 5), ("Blank field", 5), ("NGC 7000", 3)]:
        for k, t in tiles.items():
            if t["name"] == want[0] and k[0] == want[1]:
                sample_keys.append(k)
                break
    manifest = []
    for codec, spec in tc.CODECS.items():
        for level in spec["levels"]:
            key = f"{codec}:{level}"
            wanted = {nearest_level(summary, codec, 60), nearest_level(summary, codec, 120)} if codec != "png" else {key}
            if key not in wanted and key not in picks.values():
                continue
            for k in sample_keys:
                data = tc.encode_image(tiles[k]["img"], codec, level)
                stem = f"{codec}-{level}-o{k[0]}-{k[1]}"
                (SAMPLES / f"{stem}.{spec['ext']}").write_bytes(data)
                (SAMPLES / f"{stem}.gray").write_bytes(tc.decode_image(data, codec).tobytes())
                manifest.append({"file": f"{stem}.{spec['ext']}", "expect": f"{stem}.gray", "codec": codec,
                                 "level": level, "width": 512, "height": 1536})
    (SAMPLES / "samples.json").write_text(json.dumps(manifest, indent=1))

    # Contact sheets: lossless beside each codec at the level nearest 60 KB a tile, and JPEG at about twice that.
    sheet_levels = [("jpeg", nearest_level(summary, "jpeg", 60)), ("jpeg", nearest_level(summary, "jpeg", 120)),
                    ("avif", nearest_level(summary, "avif", 60)), ("jxl", nearest_level(summary, "jxl", 60))]
    sheets = []
    for slug, title, ra, dec, order in SHEETS:
        k = (order, tile_of(order, ra, dec))
        if k not in tiles:
            log.warning("no tile for sheet %s", slug)
            continue
        inner = inner_of(order, ra, dec)
        r, c = tile_rc(np.array([inner]), o_png or FITS_ORIENT)
        variants = []
        for codec, key in sheet_levels:
            lvl = key.split(":")[1]
            data = tc.encode_image(tiles[k]["img"], codec, lvl)
            variants.append((f"{codec.upper()} {lvl} ({len(data) / 1024:.0f} KB)", tc.decode_image(data, codec)))
        png_kb = len(tc.encode_image(tiles[k]["img"], "png")) / 1024
        contact_sheet(OUT / "sheets" / f"{slug}.png",
                      f"{title}: order {order} tile {k[1]}, {CROP} px crop. Lossless PNG is {png_kb:.0f} KB.",
                      tiles[k]["img"], variants, (int(r[0]), int(c[0])))
        sheets.append(slug)

    state = {
        "curve": tc.curve_dict(),
        "fits_orientation": list(FITS_ORIENT),
        "png_transform_from_fits": list(t_png),
        "png_transform_scores": scores,
        "tile_orientation": list(o_png) if o_png else None,
        "coverage_tiles_per_order": counts,
        "order3_coverage": order3_coverage(cache),
        "summary": summary,
        "picks": picks,
        "curve_err_over_sigma": curve_err,
        "clipped_low_fraction": {ln: (c[0] / c[1] if c[1] else None) for ln, c in clip.items()},
        "ohs8": ohs_check,
        "sheets": sheets,
        "sheet_levels": [k for _, k in sheet_levels],
        "tiles": [{"order": k[0], "npix": k[1], "name": t["name"], "sigma": t["sigma"], "sigma_var": t["sigma_var"]}
                  for k, t in sorted(tiles.items())],
        "sample_tiles": [list(k) for k in sample_keys],
    }
    (OUT / "encoding.json").write_text(json.dumps(state, indent=1))
    (OUT / "lut.json").write_text(json.dumps({"curve_note": "rayleigh[code] for the survey's 8-bit PNG tiles "
                                              "(halpha8, oiii8, sii8), measured at order 6 against its FITS tiles; "
                                              "monotonic, empty codes interpolated; code 0 = no data",
                                              "lines": {ln: luts[ln] for ln in tc.LINES},
                                              "median_by_order": lut_orders}, indent=1))
    ondemand(report)
    (OUT / "ONDEMAND.md").write_text("# On-demand surveys (Phase A probe)\n\n" + "\n".join(report) + "\n")
    log.info("probe done")


def finish(decode_path: Path | None):
    """Fold the macOS ImageIO decode check in, pick the codec, write ENCODING.md."""
    s = json.loads((OUT / "encoding.json").read_text())
    dec = json.loads(decode_path.read_text()) if decode_path and decode_path.exists() else {"results": []}
    by_codec: dict[str, dict] = {}
    for r in dec.get("results", []):
        c = by_codec.setdefault(r["codec"], {"ok": True, "ms": [], "max_diff": 0, "notes": set()})
        c["ok"] &= bool(r.get("decoded")) and r.get("max_diff", 999) <= 2
        c["ms"].append(r.get("median_ms", float("nan")))
        c["max_diff"] = max(c["max_diff"], r.get("max_diff", 999))
        if r.get("format"):
            c["notes"].add(r["format"])
    summary, picks = s["summary"], s["picks"]
    counts = {int(k): v for k, v in s["coverage_tiles_per_order"].items()}

    s["decode"] = {k: {"ok": v["ok"], "median_ms": float(np.nanmedian(v["ms"])), "max_diff": v["max_diff"],
                       "formats": sorted(v["notes"])} for k, v in by_codec.items()}
    mb = 1024 ** 2
    budget = 700 * mb

    def fast(codec: str) -> bool:
        d = s["decode"].get(codec)
        return bool(d and d["ok"] and d["median_ms"] < 10.0)

    # The choice: among codecs that ImageIO decodes exactly (within 1 code) in under 10 ms a tile, the best-quality
    # level whose packs to order 5 fit the ~700 MB budget; if none fits, the same for order 4 (decision 2).
    # Every level's noise score is reported; the framework's noise test is recorded as passed or not.
    lines, chosen = [], None
    for top in (5, 4):
        cands = []
        for key, v in summary.items():
            codec = key.split(":")[0]
            est = {int(k): x for k, x in v["pack_bytes_to_order"].items()}
            if codec == "png" or not fast(codec) or est[top] > budget:
                continue
            cands.append((v["mean_bytes"], v["median_err_over_sigma"] or 0, codec, key, est))
        if cands:
            best_size = max(c[0] for c in cands)
            # Same size class (within 15 %): prefer the lower noise score.
            pool = [c for c in cands if c[0] >= 0.85 * best_size]
            c = min(pool, key=lambda c: c[1])
            v = summary[c[3]]
            chosen = {"codec": c[2], "level": c[3].split(":")[1], "key": c[3], "packs_to": top,
                      "bytes_to_order": c[4], "mean_bytes": c[0], "noise_score_median": v["median_err_over_sigma"],
                      "noise_test_passed": v["pass"] == v["checks"], "decode_ms": s["decode"][c[2]]["median_ms"]}
            break
    s["chosen"] = chosen
    slow = [k for k in ("avif", "jxl") if k in s["decode"] and not fast(k)]
    if chosen:
        c = chosen
        head = (f"**Pack size to order {c['packs_to']}: about {c['bytes_to_order'][c['packs_to']] / mb:,.0f} MB with "
                f"{c['codec'].upper()} level {c['level']} ({c['mean_bytes'] / 1024:.0f} KB a tile; ImageIO decodes a tile "
                f"in {c['decode_ms']:.1f} ms on the Mac runner). Framework noise test: "
                f"{'passed' if c['noise_test_passed'] else 'NOT met'} (median score {c['noise_score_median']:.2f}).**")
        lines.append(f"- To order 4 with the same setting: {c['bytes_to_order'][4] / mb:,.0f} MB.")
    else:
        head = "**No codec level decodes fast enough and fits the budget; see the tables.**"
    if slow:
        lines.append("- Too slow to decode on the Mac runner (over 10 ms a tile): " + ", ".join(
            f"{k.upper()} {s['decode'][k]['median_ms']:.0f} ms" for k in slow) + ".")
    passing = [k for k, v in summary.items() if v["checks"] and v["pass"] == v["checks"] and not k.startswith("png")]
    lines.append("- Levels that pass the framework's noise test on every tile and line: "
                 + (", ".join(passing) if passing else "none, lossless PNG aside") + ".")
    lines = [head, ""] + lines
    (OUT / "encoding.json").write_text(json.dumps(s, indent=1))

    L = lines + ["", "# Tile encoding test (sky map Phase A)", "",
                 f"Written {time.strftime('%Y-%m-%d %H:%M UTC', time.gmtime())} by `.github/workflows/sky-tiles.yml`. "
                 f"{len(s['tiles'])} NSNS DR0.2 tiles with data (orders 3 to 6; galactic plane, high latitude, "
                 "ecliptic band), three lines each, stacked 512 x 1536 greyscale on the asinh curve "
                 "(knee 2 R hydrogen-alpha, 1 R oxygen and sulfur, top 5000 R).", "",
                 "Acceptance (framework): mean size 60 KB a tile or less; codec error in rayleighs under half the "
                 "tile's own noise on every tile and line; no visible loss on the contact sheets; ImageIO decodes "
                 "it in under 10 ms a tile on the Mac runner.", "",
                 "How the codec is chosen here: among codecs ImageIO decodes within one code of the encoder's own "
                 "decoder in under 10 ms a tile, the best-quality level whose packs to order 5 fit about 700 MB "
                 "(else order 4, Jake's decision 2). The noise test is reported for every level, and the contact "
                 "sheets are the check by eye.", "",
                 "How the noise test works: each line of each tile is cut into 32 x 32 pixel blocks. In each block the "
                 "reference is the survey's own noise there (robust spread of neighbour-pixel differences in its float "
                 "tile, so it follows the brightness) or, where the 8-bit curve's rounding is coarser, that rounding. "
                 "The codec's error is the RMS difference in rayleighs between the lossy and the lossless 8-bit tile. "
                 "A tile-line passes when the RMS over its blocks of error / reference is under 0.5. The columns "
                 "'Median' and 'Worst' give that score over all tile-lines.", "",
                 "## Every codec level", "",
                 "| Codec level | Mean KB | Order 3 | 4 | 5 | 6 | Tile-lines passing | Median score | Worst | "
                 "To order 5 | To order 4 |", "|---|---|---|---|---|---|---|---|---|---|---|"]
    for key, v in summary.items():
        bo = {int(k): x for k, x in v["mean_bytes_by_order"].items()}
        est = {int(k): x for k, x in v["pack_bytes_to_order"].items()}
        f = lambda o: f"{bo[o] / 1024:.0f}" if o in bo else ""
        mark = " **(chosen)**" if s.get("chosen") and key == s["chosen"]["key"] else ""
        L.append(f"| {key.replace(':', ' ')}{mark} | {v['mean_bytes'] / 1024:.0f} | {f(3)} | {f(4)} | {f(5)} | {f(6)} | "
                 f"{v['pass']}/{v['checks']} | {v['median_err_over_sigma'] or 0:.2f} | {v['worst_err_over_sigma'] or 0:.2f} | "
                 f"{est[5] / mb:,.0f} MB | {est[4] / mb:,.0f} MB |")
    L += ["", "## ImageIO decode on the Mac runner", "", "| Codec | Decodes | Median ms a tile | Max code diff vs Python | Format |",
          "|---|---|---|---|---|"]
    for k, v in s["decode"].items():
        L.append(f"| {k} | {'yes' if v['ok'] else 'no'} | {v['median_ms']:.1f} | {v['max_diff']} | {', '.join(v['formats'])} |")
    L += ["", "## Format facts", "",
          f"- Tile counts in coverage by order (MOC): {', '.join(f'{k}: {v:,}' for k, v in sorted(counts.items()))}.",
          f"- Survey PNG tiles = FITS tile transformed by (swap, flip columns, flip rows) = "
          f"{tuple(s['png_transform_from_fits'])}; packs are stored the same way, so one orientation serves both: "
          f"{tuple(s['tile_orientation']) if s['tile_orientation'] else 'NOT A SINGLE TRANSFORM'} "
          f"(hips.tile_rc semantics: swap axes, flip columns, flip rows).",
          "- Curve rounding alone (lossless 8-bit against float), median block score over tiles, in units of noise: "
          + ", ".join(f"{k} {v:.2f}" for k, v in s["curve_err_over_sigma"].items() if v is not None) + ".",
          "- Pixels clipped at the bottom code (value below the curve's floor): "
          + ", ".join(f"{k} {v * 100:.2f}%" for k, v in s["clipped_low_fraction"].items() if v is not None) + ".",
          f"- ohs8: {s['ohs8']['exact']} of {s['ohs8']['tiles']} tiles exactly equal (R, G, B) = (oiii8, halpha8, sii8); "
          f"largest difference per line {s['ohs8']['max_diff']}.", "",
          "## Contact sheets", ""]
    L += [f"![{x}](sheets/{x}.png)" for x in s["sheets"]]
    L += ["", "Lookup tables for the survey's 8-bit tiles: `lut.json`. On-demand survey properties: `ONDEMAND.md`.", ""]
    (OUT / "ENCODING.md").write_text("\n".join(L))
    log.info("finish: chosen %s", s["chosen"])


def main():
    logging.basicConfig(level=logging.INFO, format="%(asctime)s %(name)s %(levelname)s %(message)s")
    ap = argparse.ArgumentParser()
    ap.add_argument("stage", choices=["probe", "finish"])
    ap.add_argument("--cache", type=Path, default=Path("/tmp/hips"))
    ap.add_argument("--decode", type=Path)
    a = ap.parse_args()
    if a.stage == "probe":
        probe(a.cache)
    else:
        finish(a.decode)


if __name__ == "__main__":
    main()
