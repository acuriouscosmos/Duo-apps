"""Build the sky map's emission tile packs (framework: claude.ai/artifact/QGoW2L3XF1AaTYF27zSM8B).

A pack is an SQLite file like MBTiles: tiles(ord, ipix, data) plus meta(key, value). Each tile is one encoded
greyscale image of the three lines stacked (tilecodec.py), in the survey PNG tiles' pixel orientation, with the
codec and level the probe chose (tools/skymap/out/encoding.json).

    region --pixel N         one order-1 pixel: region-NN.sqlite (orders 3 and 4) and region-NN-o5.sqlite (order 5)
    base --lowres DIR        orders 0 to 2, whole sky; south of the survey hydrogen-alpha from Finkbeiner (2003)
    publish --artifacts DIR  manifest.json (sizes, SHA-256, coverage, curve, codec) and LICENSE-NSNS.txt

Release v2 (2026-12-20, framework "Build framework for option B" in
https://claude.ai/artifact/QXPoc9CLT13Fbhqiqv4ULL): the survey's order-5 float tiles get the dot clip (dotclip.py,
removes the faint stars the survey left in) on whole order-3 cells with real neighbour margins, and every coarser
level is built from the clipped order 5: orders 4 and 3 as 2 x 2 means in the region job, order 2 likewise (saved as
lowres-NN.npz for the base job), orders 1 and 0 as means of order 2 in the base job. Order 2 pixels no region covers
come from the survey's own order-2 tiles. JPEG quality 60 (v1: 45).

--variants jpeg:80,avif:50 encodes extra settings from the same crawl, each in its own folder (<codec>-<level>/);
publish picks one with --codec/--level.

Splitting order 5 into its own files lets the app take the first download to order 5 or, if that is over budget,
to order 4 with order 5 fetched by region (Jake's decision 2, 2026-12-17) from the same release.
Order-5 FITS tiles are kept on the runner's disk for the job (neighbouring cells share edge tiles). Runs in GitHub
Actions (sky-tiles.yml).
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

import dotclip as dc  # noqa: E402
import tilecodec as tc  # noqa: E402
from hips import tile_rc  # noqa: E402

log = logging.getLogger("build_packs")
warnings.filterwarnings("ignore", category=RuntimeWarning)
FORMAT_VERSION = 1
HOSTS = ["https://www.simg.de/nebulae3/dr0_2/{name}", "https://dc.g-vo.org/nsns/q/{name}/hips"]  # simg.de is faster
SURVEY = "NSNS DR0.2"
CONNECTIONS = 4
V2_CODEC, V2_LEVEL = "jpeg", "60"
CATALOG = HERE.parent.parent / "apps" / "TargetPlanner" / "Resources" / "targets.sqlite"
# The star removal review's five test cells (order 5): raw and clipped floats are kept for the acceptance tests.
PROBE5 = {3314: "veil", 6115: "sh2-240", 3894: "squid", 3840: "nan", 2747: "blank"}


class Settings:
    def __init__(self, encoding: Path, codec: str | None, level: str | None, variants: str | None = None):
        s = json.loads(encoding.read_text())
        # v2: greyscale JPEG quality 60 (framework option B); the Phase A probe's choice (quality 45) was v1's.
        self.codec = codec or V2_CODEC
        self.level = level if level is not None else V2_LEVEL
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


def encode_planes(st: Settings, planes: dict[str, np.ndarray | None], layout: dc.Layout) -> dict[str, bytes] | None:
    """Three lines in face (x, y) layout (rayleighs, NaN = no data; None = line missing) onto the curve, stacked in
    pack orientation and encoded once per variant. None if no line has data."""
    codes, any_data = {}, False
    for ln in tc.LINES:
        f = planes.get(ln)
        if f is None:
            continue
        codes[ln] = tc.encode_line(layout.xy_to_pack(f), ln)
        any_data |= bool((codes[ln] > 0).any())
    if not any_data:
        return None
    img = tc.stack(codes)
    out = {}
    for v in st.variants:
        codec, level = v.split(":")
        out[v] = tc.encode_image(img, codec, None if level == "None" else level)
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


def _ordered_union(lists) -> list[int]:
    seen, out = set(), []
    for lst in lists:
        for i in lst:
            if i not in seen:
                seen.add(i)
                out.append(i)
    return out


def build_region(st: Settings, pixel: int, out: Path, catalog: Path = CATALOG, cache: Path = Path("/tmp/o5cache")) -> dict:
    """One order-1 pixel: the dot clip on each order-3 cell in coverage at order 5, orders 4 and 3 as means of the
    clipped order 5, order 2 means saved for the base job (lowres-NN.npz), and the probe cells' floats."""
    import healpy as hp
    layout = dc.Layout(st.orientation, st.transform)
    grid = dc.CellGrid(order=5, margin=8)
    cells = [p for p in range(pixel * 16, pixel * 16 + 16) if p in st.coverage3]
    guards = dc.guard_list(catalog)
    guard = dc.Guard(guards, pixel_order=5 + 9)
    source = dc.TileSource(layout, 5, cache, CONNECTIONS)
    need = _ordered_union(grid.needed_tiles(c) for c in cells)
    own = sum(len(grid.own_tiles(c)) for c in cells)
    log.info("region %d: %d order-3 cells in coverage, %d order-5 tiles to fetch (%d own, %d neighbours), %d guards",
             pixel, len(cells), len(need), own, len(need) - own, len(guards))
    source.prefetch(need)
    t0 = time.time()
    tiles: dict[tuple[int, int], dict[str, bytes]] = {}
    low2: dict[int, dict[str, np.ndarray]] = {}
    clip_stats = {ln: {"pixels": 0, "changed": 0} for ln in tc.LINES}
    guarded_pixels, guards_used, clip_seconds = 0, set(), 0.0
    probes = {}
    for n, cell in enumerate(cells, 1):
        canvas = grid.assemble(cell, source)
        x, y, f = grid.coords(cell)
        near = guard.near(np.array(hp.pix2vec(8, cell, nest=True)), np.radians(7.0))
        gpix = guard.pixels(near)
        gmask = np.isin(grid.pixel_ids(x, y, f), gpix) if len(gpix) else None
        t1 = time.time()
        clipped = {ln: dc.clip(canvas[ln], ln, gmask) for ln in tc.LINES}
        clip_seconds += time.time() - t1
        raw5 = {ln: grid.core(canvas[ln]) for ln in tc.LINES}
        o5 = {ln: grid.core(clipped[ln]) for ln in tc.LINES}
        if gmask is not None:
            gcore = grid.core(gmask)
            guarded_pixels += int(gcore.sum())
            if gcore.any():
                guards_used.update(guards[i]["id"] for i in near)
        else:
            gcore = np.zeros_like(raw5["halpha"], dtype=bool)
        for ln in tc.LINES:
            ok = np.isfinite(raw5[ln])
            clip_stats[ln]["pixels"] += int(ok.sum())
            clip_stats[ln]["changed"] += int((ok & (o5[ln] != raw5[ln])).sum())
        o4 = {ln: dc.mean2(o5[ln]) for ln in tc.LINES}
        o3 = {ln: dc.mean2(o4[ln]) for ln in tc.LINES}
        for order, level in ((5, o5), (4, o4), (3, o3)):
            split = {ln: grid.split(cell, order, level[ln]) for ln in tc.LINES}
            for npix in split["halpha"]:
                planes = {ln: split[ln][npix] for ln in tc.LINES}
                planes = {ln: (a if np.isfinite(a).any() else None) for ln, a in planes.items()}
                enc = encode_planes(st, planes, layout)
                if enc is not None:
                    tiles[(order, npix)] = enc
        k = cell & 3
        i, j = k & 1, (k >> 1) & 1
        h = dc.TILE // 2
        parent = low2.setdefault(cell >> 2, {ln: np.full((dc.TILE, dc.TILE), np.nan, np.float32) for ln in tc.LINES})
        for ln in tc.LINES:
            parent[ln][i * h:(i + 1) * h, j * h:(j + 1) * h] = dc.mean2(o3[ln])
        raw_split = {ln: grid.split(cell, 5, raw5[ln]) for ln in tc.LINES}
        clip_split = {ln: grid.split(cell, 5, o5[ln]) for ln in tc.LINES}
        guard_split = grid.split(cell, 5, gcore)
        for npix, slug in PROBE5.items():
            if npix in raw_split["halpha"]:
                probes[slug] = {**{f"raw_{ln}": raw_split[ln][npix] for ln in tc.LINES},
                                **{f"clip_{ln}": clip_split[ln][npix] for ln in tc.LINES},
                                "guard": guard_split[npix], "npix": np.int64(npix)}
        source.forget(grid.needed_tiles(cell))
        log.info("region %d: cell %d (%d/%d) done, %.0f s", pixel, cell, n, len(cells), time.time() - t0)
    np.savez_compressed(out / f"lowres-{pixel:02d}.npz",
                        **{f"{ln}_{npix}": a for npix, planes in low2.items() for ln, a in planes.items()})
    for slug, arrays in probes.items():
        np.savez_compressed(out / f"probe5-{slug}.npz", **arrays)
    dot = {"guards_in_region": sorted(guards_used), "guarded_pixels": guarded_pixels, "clip_seconds": round(clip_seconds, 1),
           "changed_percent": {ln: round(100 * v["changed"] / max(1, v["pixels"]), 2) for ln, v in clip_stats.items()},
           "fetch": source.stats, "tiles_fetched": len(need)}
    stats = {}
    for v in st.variants:
        d = variant_dir(out, v)
        stats = {"pixel": pixel, "variant": v, "files": [], "dot_clip": dot}
        low = {k: t[v] for k, t in tiles.items() if k[0] < 5}
        high = {k: t[v] for k, t in tiles.items() if k[0] == 5}
        stats["files"].append(write(d / f"region-{pixel:02d}.sqlite", st, low,
                                    {"region_order1_pixel": pixel, "orders": [3, 4], "dot_clip": dc.params()}, v))
        stats["files"].append(write(d / f"region-{pixel:02d}-o5.sqlite", st, high,
                                    {"region_order1_pixel": pixel, "orders": [5], "dot_clip": dc.params()}, v))
        stats["order3"] = sorted(p for (o, p) in tiles if o == 3)
        (d / f"region-{pixel:02d}.json").write_text(json.dumps(stats, indent=1))
        log.info("region %d %s: %s", pixel, v, [(f["file"], f["tiles"], f["bytes"]) for f in stats["files"]])
    log.info("region %d: clip %.0f s, changed %s, %d guarded pixels", pixel, clip_seconds, dot["changed_percent"],
             guarded_pixels)
    return stats


def build_base(st: Settings, out: Path, finkbeiner: Path | None, lowres: Path | None,
               cache: Path = Path("/tmp/o2cache")) -> dict:
    """Orders 0 to 2: order 2 from the regions' clipped means (lowres-NN.npz) where they have data, else the survey's
    own order-2 tile; hydrogen-alpha still missing from Finkbeiner; orders 1 and 0 as means of order 2."""
    layout = dc.Layout(st.orientation, st.transform)
    fink = Finkbeiner(finkbeiner, st.orientation) if finkbeiner else None
    low: dict[int, dict[str, np.ndarray]] = {}
    for f in sorted(lowres.rglob("lowres-*.npz")) if lowres else []:
        with np.load(f) as z:
            for key in z.files:
                ln, npix = key.rsplit("_", 1)
                low.setdefault(int(npix), {})[ln] = z[key]
    log.info("base: clipped order-2 means for %d of 192 tiles", len(low))
    source = dc.TileSource(layout, 2, cache, CONNECTIONS)
    source.prefetch(range(192))
    level: dict[int, dict[int, dict[str, np.ndarray | None]]] = {2: {}}
    for p in range(192):
        survey = source.get(p)
        planes = {}
        for ln in tc.LINES:
            a, b = low.get(p, {}).get(ln), survey.get(ln)
            v = a if b is None else (b if a is None else np.where(np.isfinite(a), a, b).astype(np.float32))
            if ln == "halpha" and fink is not None:
                fill = layout.pack_to_xy(fink.tile(2, p).astype(np.float32))
                v = fill if v is None else np.where(np.isfinite(v), v, fill).astype(np.float32)
            planes[ln] = v if v is not None and np.isfinite(v).any() else None
        level[2][p] = planes
    for o in (1, 0):
        level[o] = {}
        for p in range(12 * 4 ** o):
            level[o][p] = {ln: dc.parent_tile({c: level[o + 1][c][ln] for c in ((p << 2) | k for k in range(4))}, p)
                           for ln in tc.LINES}
    tiles = {}
    for o, ts in level.items():
        for p, planes in ts.items():
            enc = encode_planes(st, planes, layout)
            if enc is not None:
                tiles[(o, p)] = enc
    stats = {}
    for v in st.variants:
        d = variant_dir(out, v)
        stats = {"variant": v, "files": [write(d / "base.sqlite", st, {k: t[v] for k, t in tiles.items()},
                                               {"orders": [0, 1, 2], "dot_clip": dc.params(),
                                                "south_fill": "Finkbeiner (2003) H-alpha where the survey has no data"
                                                if fink else ""}, v)], "clipped_order2": len(low)}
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

What was changed: in each line, the survey's order-5 float tiles had faint left-over stars removed by a small
median rule (the "dot clip", tools/skymap/dotclip.py in the app's repository: a pixel standing above its neighbours
along every direction is set to the highest directional median; three passes; small catalogued objects are left
alone), and orders 4 to 0 were made as 2 x 2 means of the result (order-2 tiles outside the survey's order-3
coverage come from the survey's own order-2 tiles). Every level was then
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
        if "files" not in stats or stats.get("variant") != variant:     # skips a manifest from release-preview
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
    guards = sorted({g for meta_path in artifacts.rglob("region-*.json")
                     for g in json.loads(meta_path.read_text()).get("dot_clip", {}).get("guards_in_region", [])})
    manifest = {**st.meta(), "tag": tag, "dot_clip": {**dc.params(), "guarded_targets": len(guards)},
                "created": time.strftime("%Y-%m-%dT%H:%MZ", time.gmtime()),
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
    ap.add_argument("--tag", default="skytiles-nsns-dr0.2-v2")
    ap.add_argument("--lowres", type=Path, help="base: folder holding the regions' lowres-NN.npz (searched recursively)")
    ap.add_argument("--catalog", type=Path, default=CATALOG)
    ap.add_argument("--budget-mb", type=float, default=700)
    a = ap.parse_args()
    st = Settings(a.encoding, a.codec, a.level, a.variants)
    if a.stage == "shards":       # the order-1 pixels with coverage, as a JSON list for the workflow matrix
        print(json.dumps(sorted({p >> 4 for p in st.coverage3})))
        return
    a.out.mkdir(parents=True, exist_ok=True)
    if a.stage == "base":
        build_base(st, a.out, a.finkbeiner, a.lowres)
    elif a.stage == "region":
        build_region(st, a.pixel, a.out, a.catalog)
    else:
        m = publish(st, a.artifacts, a.out, a.tag, a.budget_mb)
        report(m, HERE / "out" / "PACKS.md")


if __name__ == "__main__":
    main()
