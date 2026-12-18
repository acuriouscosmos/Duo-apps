"""Build the sky map's emission tile packs (framework: claude.ai/artifact/QGoW2L3XF1AaTYF27zSM8B).

A pack is an SQLite file like MBTiles: tiles(ord, ipix, data) plus meta(key, value). Each tile is one encoded
greyscale image of the three lines stacked (tilecodec.py), in the survey PNG tiles' pixel orientation, with the
codec and level the probe chose (tools/skymap/out/encoding.json).

    base                     orders 0 to 2, whole sky; south of the survey hydrogen-alpha from Finkbeiner (2003)
    region --pixel N         one order-1 pixel: region-NN.sqlite (orders 3 and 4) and region-NN-o5.sqlite (order 5)
    publish --artifacts DIR  manifest.json (sizes, SHA-256, coverage, curve, codec) and LICENSE-NSNS.txt

--variants jpeg:80,avif:50 encodes extra settings from the same crawl, each in its own folder (<codec>-<level>/);
publish picks one with --codec/--level.

Splitting order 5 into its own files lets the app take the first download to order 5 or, if that is over budget,
to order 4 with order 5 fetched by region (Jake's decision 2, 2026-12-17) from the same release.
FITS tiles are streamed, encoded and dropped; nothing is cached on disk. Runs in GitHub Actions (sky-tiles.yml).
"""
from __future__ import annotations

import argparse
import hashlib
import json
import logging
import sqlite3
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
from hips import fetch, tile_rc  # noqa: E402

log = logging.getLogger("build_packs")
warnings.filterwarnings("ignore", category=RuntimeWarning)
FORMAT_VERSION = 1
HOSTS = ["https://dc.g-vo.org/nsns/q/{name}/hips", "https://www.simg.de/nebulae3/dr0_2/{name}"]
SURVEY = "NSNS DR0.2"
CONNECTIONS = 4


class Settings:
    def __init__(self, encoding: Path, codec: str | None, level: str | None, variants: str | None = None):
        s = json.loads(encoding.read_text())
        chosen = s.get("chosen") or {}
        self.codec = codec or chosen.get("codec")
        self.level = level if level is not None else chosen.get("level")
        if not self.codec:
            raise SystemExit("no codec chosen in encoding.json and none given (--codec)")
        if self.level in ("None", ""):
            self.level = None
        # Variants: several codec:level settings encoded from one crawl, each into its own sub-folder, so a choice
        # between them never needs a second crawl of the survey. The first is the main one.
        main = f"{self.codec}:{self.level}"
        extra = [v.strip() for v in (variants or "").split(",") if v.strip() and v.strip() != main]
        self.variants = [main] + extra
        self.transform = tuple(s["png_transform_from_fits"])
        self.orientation = tuple(s["tile_orientation"])
        self.coverage3 = set(s["order3_coverage"])

    def meta(self) -> dict:
        return {"format_version": FORMAT_VERSION, "survey": SURVEY, "codec": self.codec, "level": self.level,
                "curve": tc.curve_dict(), "tile_orientation": list(self.orientation),
                "orientation_note": "hips.tile_rc semantics (swap axes, flip columns, flip rows) from the nested "
                                    "sub-index (x even bits, y odd bits) to (row, col); same as the survey PNG tiles"}


def fetch_fits(line: str, order: int, npix: int) -> np.ndarray | None:
    from astropy.io import fits
    import io
    d = (npix // 10000) * 10000
    last = None
    for host in HOSTS:
        url = f"{host.format(name=line)}/Norder{order}/Dir{d}/Npix{npix}.fits"
        try:
            data = fetch(url, retries=4, timeout=90)
        except RuntimeError as e:
            last = e
            continue
        if data is None:
            return None
        with fits.open(io.BytesIO(data), memmap=False) as hdul:
            a = hdul[0].data
            return None if a is None else np.asarray(a, dtype=np.float32)
    raise RuntimeError(f"all hosts failed for {line} {order}/{npix}: {last}")


def open_pack(path: Path, meta: dict) -> sqlite3.Connection:
    path.unlink(missing_ok=True)
    db = sqlite3.connect(path)
    db.execute("CREATE TABLE tiles (ord INTEGER NOT NULL, ipix INTEGER NOT NULL, data BLOB NOT NULL, "
               "PRIMARY KEY (ord, ipix)) WITHOUT ROWID")
    db.execute("CREATE TABLE meta (key TEXT PRIMARY KEY, value TEXT NOT NULL)")
    db.executemany("INSERT INTO meta VALUES (?, ?)",
                   [(k, json.dumps(v) if not isinstance(v, str) else v) for k, v in meta.items()])
    return db


def close_pack(db: sqlite3.Connection):
    db.commit()
    db.execute("VACUUM")
    db.close()


class Finkbeiner:
    """Hydrogen-alpha at the centre of every pixel of a tile, from the Finkbeiner map (rayleighs)."""

    def __init__(self, path: Path, orientation):
        import healpy as hp
        sys.path.insert(0, str(HERE.parent / "skydata"))
        from hips import Finkbeiner as F
        self.f = F(path)
        self.hp = hp
        inner = np.arange(512 * 512, dtype=np.int64)
        rows, cols = tile_rc(inner, orientation)
        self.index = np.empty((512, 512), np.int64)
        self.index[rows, cols] = inner

    def tile(self, order: int, npix: int) -> np.ndarray:
        nside = 1 << (order + 9)
        pix = (np.int64(npix) << 18) | self.index
        ra, dec = self.hp.pix2ang(nside, pix.ravel(), nest=True, lonlat=True)
        return self.f.sample(ra, dec).reshape(512, 512)


def encode_tile(st: Settings, order: int, npix: int, fink: Finkbeiner | None = None) -> dict[str, bytes] | None:
    """Fetch the three lines, put them on the curve, stack and encode once per variant. None if no line has data."""
    codes, any_data = {}, False
    for ln in tc.LINES:
        f = fetch_fits(ln, order, npix)
        if f is not None:
            f = tc.apply_transform(f, st.transform)
        if ln == "halpha" and fink is not None:
            fill = fink.tile(order, npix)
            f = fill if f is None else np.where(np.isfinite(f), f, fill)
        if f is None:
            continue
        codes[ln] = tc.encode_line(f, ln)
        any_data |= bool((codes[ln] > 0).any())
    if not any_data:
        return None
    img = tc.stack(codes)
    out = {}
    for v in st.variants:
        codec, level = v.split(":")
        out[v] = tc.encode_image(img, codec, None if level == "None" else level)
    return out


def run_tiles(st: Settings, keys: list[tuple[int, int]], fink=None) -> dict[tuple[int, int], dict[str, bytes]]:
    out = {}
    t0 = time.time()

    def one(k):
        return k, encode_tile(st, k[0], k[1], fink)

    with ThreadPoolExecutor(CONNECTIONS) as pool:
        for i, (k, data) in enumerate(pool.map(one, keys), 1):
            if data is not None:
                out[k] = data
            if i % 50 == 0:
                log.info("%d/%d tiles, %.0f s", i, len(keys), time.time() - t0)
    return out


def variant_dir(out: Path, v: str) -> Path:
    d = out / v.replace(":", "-")
    d.mkdir(parents=True, exist_ok=True)
    return d


def write(path: Path, st: Settings, tiles: dict, extra: dict, variant: str) -> dict:
    codec, level = variant.split(":")
    db = open_pack(path, {**st.meta(), "codec": codec, "level": None if level == "None" else level, **extra})
    db.executemany("INSERT INTO tiles VALUES (?, ?, ?)", [(o, p, d) for (o, p), d in sorted(tiles.items())])
    close_pack(db)
    by_order = {}
    for (o, _), d in tiles.items():
        n, b = by_order.get(o, (0, 0))
        by_order[o] = (n + 1, b + len(d))
    return {"file": path.name, "bytes": path.stat().st_size, "tiles": len(tiles),
            "by_order": {o: {"tiles": n, "bytes": b} for o, (n, b) in sorted(by_order.items())}}


def build_region(st: Settings, pixel: int, out: Path) -> dict:
    o3 = [p for p in range(pixel * 16, pixel * 16 + 16) if p in st.coverage3]
    keys = [(3, p) for p in o3] + [(4, c) for p in o3 for c in range(p * 4, p * 4 + 4)] \
        + [(5, c) for p in o3 for c in range(p * 16, p * 16 + 16)]
    log.info("region %d: %d order-3 tiles in coverage, %d tiles to fetch", pixel, len(o3), len(keys))
    tiles = run_tiles(st, keys)
    for v in st.variants:
        d = variant_dir(out, v)
        stats = {"pixel": pixel, "variant": v, "files": []}
        low = {k: t[v] for k, t in tiles.items() if k[0] < 5}
        high = {k: t[v] for k, t in tiles.items() if k[0] == 5}
        stats["files"].append(write(d / f"region-{pixel:02d}.sqlite", st, low,
                                    {"region_order1_pixel": pixel, "orders": [3, 4]}, v))
        stats["files"].append(write(d / f"region-{pixel:02d}-o5.sqlite", st, high,
                                    {"region_order1_pixel": pixel, "orders": [5]}, v))
        stats["order3"] = sorted(p for (o, p) in tiles if o == 3)
        (d / f"region-{pixel:02d}.json").write_text(json.dumps(stats, indent=1))
        log.info("region %d %s: %s", pixel, v, [(f["file"], f["tiles"], f["bytes"]) for f in stats["files"]])
    return stats


def build_base(st: Settings, out: Path, finkbeiner: Path | None) -> dict:
    fink = Finkbeiner(finkbeiner, st.orientation) if finkbeiner else None
    keys = [(o, p) for o in range(3) for p in range(12 * 4 ** o)]
    tiles = run_tiles(st, keys, fink)
    for v in st.variants:
        d = variant_dir(out, v)
        stats = {"variant": v, "files": [write(d / "base.sqlite", st, {k: t[v] for k, t in tiles.items()},
                                               {"orders": [0, 1, 2],
                                                "south_fill": "Finkbeiner (2003) H-alpha where the survey has no data"
                                                if fink else ""}, v)]}
        (d / "base.json").write_text(json.dumps(stats, indent=1))
        log.info("base %s: %s", v, stats["files"][0]["bytes"])
    return stats


LICENSE = """Sky map emission tiles for TargetPlanner (personal, non-commercial iPhone app)

Data: Northern Sky Narrowband Survey (NSNS) DR0.2 by Stefan Ziegenbalg, http://www.simg.de/nebulae3/dr0_2
(HiPS mirror: GAVO Data Center, https://dc.g-vo.org/nsns). Licensed under Creative Commons
Attribution-NonCommercial-ShareAlike 4.0 International (CC BY-NC-SA 4.0),
https://creativecommons.org/licenses/by-nc-sa/4.0/ . NSNS acknowledges use of WHAM data (Wisconsin H-Alpha
Mapper, funded by the National Science Foundation) for background correction and intensity calibration.

South of the survey (declination below about -16 degrees), orders 0 to 2 carry hydrogen-alpha from
Finkbeiner, D. P. (2003), ApJS 146, 407, "A Full-Sky H-alpha Template for Microwave Foreground Prediction".

What was changed: the survey's linear float HiPS tiles (hydrogen-alpha, [OIII], [SII]; orders 0 to 5) were
mapped to 8-bit codes on an asinh curve (see manifest.json "curve"), the three lines stacked into one greyscale
image per tile, re-oriented to the survey PNG tiles' pixel order, compressed with the codec named in
manifest.json (lossy), and grouped into SQLite files. These files are shared under the same licence,
CC BY-NC-SA 4.0. No endorsement by the survey's author is implied.
"""


def sha256(path: Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as f:
        for chunk in iter(lambda: f.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest()


def publish(st: Settings, artifacts: Path, out: Path, tag: str, budget_mb: float) -> dict:
    """Collect every pack into out/, write manifest.json and LICENSE-NSNS.txt. Returns the manifest."""
    out.mkdir(parents=True, exist_ok=True)
    files, coverage = [], set()
    variant = f"{st.codec}:{st.level}"
    for meta_path in sorted(artifacts.rglob("*.json")):
        stats = json.loads(meta_path.read_text())
        if "files" not in stats or stats.get("variant", variant) != variant:
            continue
        coverage.update(stats.get("order3", []))
        for f in stats["files"]:
            src = meta_path.parent / f["file"]
            if not src.exists() or f["tiles"] == 0:
                continue
            dst = out / f["file"]
            if src.resolve() != dst.resolve():
                dst.write_bytes(src.read_bytes())
            orders = sorted(int(o) for o in f["by_order"])
            files.append({"name": f["file"], "bytes": dst.stat().st_size, "sha256": sha256(dst), "tiles": f["tiles"],
                          "orders": orders, "region_order1_pixel": stats.get("pixel")})
    to5 = sum(f["bytes"] for f in files)
    to4 = sum(f["bytes"] for f in files if max(f["orders"]) <= 4)
    first = 5 if to5 <= budget_mb * 1024 ** 2 else 4
    for f in files:
        f["first_download"] = max(f["orders"]) <= first
    manifest = {**st.meta(), "tag": tag, "created": time.strftime("%Y-%m-%dT%H:%MZ", time.gmtime()),
                "first_download_to_order": first, "bytes_to_order": {"4": to4, "5": to5},
                "coverage_order3": sorted(coverage), "licence": "CC BY-NC-SA 4.0; see LICENSE-NSNS.txt",
                "credit": "Northern Sky Narrowband Survey DR0.2, Stefan Ziegenbalg (simg.de); Finkbeiner (2003)",
                "files": sorted(files, key=lambda f: f["name"])}
    (out / "manifest.json").write_text(json.dumps(manifest, indent=1))
    (out / "LICENSE-NSNS.txt").write_text(LICENSE)
    log.info("manifest: %d files, %.0f MB to order 5, %.0f MB to order 4; first download to order %d",
             len(files), to5 / 1024 ** 2, to4 / 1024 ** 2, first)
    return manifest


def report(manifest: dict, path: Path):
    mb = 1024 ** 2
    L = [f"**Packs to order 5: {manifest['bytes_to_order']['5'] / mb:,.0f} MB; to order 4: "
         f"{manifest['bytes_to_order']['4'] / mb:,.0f} MB. First download goes to order "
         f"{manifest['first_download_to_order']}.**", "",
         f"# Sky map tile packs ({manifest['tag']})", "",
         f"Built {manifest['created']} by `.github/workflows/sky-tiles.yml`: {manifest['codec'].upper()} level "
         f"{manifest['level']}, {len(manifest['files'])} files, {len(manifest['coverage_order3'])} order-3 tiles in "
         "coverage.", "", "| File | Orders | Tiles | MB | First download |", "|---|---|---|---|---|"]
    for f in manifest["files"]:
        L.append(f"| {f['name']} | {', '.join(map(str, f['orders']))} | {f['tiles']} | {f['bytes'] / mb:.1f} | "
                 f"{'yes' if f['first_download'] else 'by region'} |")
    path.write_text("\n".join(L) + "\n")


def main():
    logging.basicConfig(level=logging.INFO, format="%(asctime)s %(name)s %(levelname)s %(message)s")
    ap = argparse.ArgumentParser()
    ap.add_argument("stage", choices=["base", "region", "publish", "shards"])
    ap.add_argument("--encoding", type=Path, default=HERE / "out" / "encoding.json")
    ap.add_argument("--codec")
    ap.add_argument("--level")
    ap.add_argument("--variants", help="extra codec:level settings to encode from the same crawl, comma-separated")
    ap.add_argument("--pixel", type=int)
    ap.add_argument("--out", type=Path, default=Path("/tmp/packs"))
    ap.add_argument("--finkbeiner", type=Path)
    ap.add_argument("--artifacts", type=Path)
    ap.add_argument("--tag", default="skytiles-nsns-dr0.2-v1")
    ap.add_argument("--budget-mb", type=float, default=700)
    a = ap.parse_args()
    st = Settings(a.encoding, a.codec, a.level, a.variants)
    if a.stage == "shards":       # the order-1 pixels with coverage, as a JSON list for the workflow matrix
        print(json.dumps(sorted({p >> 4 for p in st.coverage3})))
        return
    a.out.mkdir(parents=True, exist_ok=True)
    if a.stage == "base":
        build_base(st, a.out, a.finkbeiner)
    elif a.stage == "region":
        build_region(st, a.pixel, a.out)
    else:
        m = publish(st, a.artifacts, a.out, a.tag, a.budget_mb)
        report(m, HERE / "out" / "PACKS.md")


if __name__ == "__main__":
    main()
