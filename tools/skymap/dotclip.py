"""Dot clip: removes the survey's left-over faint stars from the emission tiles (sky map packs v2).

Framework: "Build framework for option B" in https://claude.ai/artifact/QXPoc9CLT13Fbhqiqv4ULL (star removal review,
2026-12-20). Reference code: `spike_clip` in tools/skymap/star_review/star_removal_review.py on the review branch
claude/project-thread-km6m38. The app runs the same rule on the order-6 tiles it fetches (PlannerCore SpikeClip).

The rule, per line, in rayleighs:
  1. For each pixel take the four neighbours at 1 and 2 pixels either side along each of four directions (row,
     column, both diagonals), centre excluded, and the median of each set of four. `up` = the largest of the four
     medians, `lo` = the smallest.
  2. If pixel - up > max(threshold, 0.03 |up|), the pixel becomes up.
  3. Otherwise, if lo - pixel > max(threshold, 0.03 |lo|), the pixel becomes lo.
  4. Three passes, each on the output of the one before.
Threshold 0.3 R for hydrogen-alpha and sulfur, 0.1 R for oxygen. No-data pixels (NaN) are never changed and never
used as neighbours (a median is taken over the neighbours that have data; a direction with none is left out).
Guarded pixels (small catalog objects, see `guard_list`) are never changed but still serve as neighbours.

A filament is bright along at least one direction, so it stays; a star dot is brighter than its neighbours in every
direction, so it goes. Anything real smaller than about 3 pixels in every direction goes too, hence the guard list.

Geometry for the pack build (order 5): one order-3 cell at a time (2,048 x 2,048 order-5 pixels, 4 x 4 tiles) plus
a margin of real neighbour pixels on every side (three passes of reach 2 need 6), across base-face edges with
HEALPix's own neighbour tables (from tools/skymap/clean.py on draft PR 23). Where three faces meet there is no
neighbour pixel: those margin pixels stay NaN (no data), never reflected.
"""
from __future__ import annotations

import io
import logging
import sqlite3
import sys
import threading
import time
from concurrent.futures import Future, ThreadPoolExecutor
from pathlib import Path

import numpy as np

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE.parent / "skydata"))
sys.path.insert(0, str(HERE))

import tilecodec as tc  # noqa: E402
from hips import deinterleave, tile_rc  # noqa: E402

log = logging.getLogger("dotclip")

# ---------------------------------------------------------------- the rule

THRESHOLD = {"halpha": 0.3, "oiii": 0.1, "sii": 0.3}   # rayleighs
RELATIVE = 0.03
REACH = 2
PASSES = 3
DIRECTIONS = ((0, 1), (1, 0), (1, 1), (1, -1))       # (row step, column step): row, column, both diagonals


def params() -> dict:
    """The rule's numbers, as written into manifest.json and the Swift fixtures."""
    return {"rule": "dot clip (star removal review 2026-12-20)", "threshold_rayleighs": THRESHOLD,
            "relative": RELATIVE, "reach": REACH, "passes": PASSES, "directions": [list(d) for d in DIRECTIONS]}


def _median4(vals: np.ndarray) -> np.ndarray:
    """Median over axis 0 (four values) of the finite ones; NaN where none are finite."""
    s = np.sort(vals, axis=0)                        # NaN sorts last
    k = np.isfinite(vals).sum(axis=0)
    two = np.float32(0.5)
    out = np.full(vals.shape[1:], np.nan, dtype=np.float32)
    out = np.where(k == 1, s[0], out)
    out = np.where(k == 2, (s[0] + s[1]) * two, out)
    out = np.where(k == 3, s[1], out)
    out = np.where(k == 4, (s[1] + s[2]) * two, out)
    return out.astype(np.float32)


def line_medians(a: np.ndarray, edges: str = "nan") -> tuple[np.ndarray, np.ndarray]:
    """(up, lo): the largest and smallest of the four directional neighbour medians at each pixel.
    edges: "nan" treats pixels past the array as no data (pack build, which has real margins); "reflect" mirrors
    without repeating the edge pixel (numpy's "reflect", the app's lone tiles)."""
    h, w = a.shape
    r = REACH
    if edges == "reflect":
        p = np.pad(a, r, mode="reflect")
    elif edges == "nan":
        p = np.pad(a, r, mode="constant", constant_values=np.nan)
    else:
        raise ValueError(edges)
    meds = []
    for dy, dx in DIRECTIONS:
        vals = np.stack([p[r + k * dy: r + k * dy + h, r + k * dx: r + k * dx + w]
                         for k in range(-r, r + 1) if k != 0])
        meds.append(_median4(vals))
    m = np.stack(meds)
    with np.errstate(all="ignore"):
        up = np.where(np.isfinite(m).any(axis=0), np.nanmax(np.where(np.isfinite(m), m, -np.inf), axis=0), np.nan)
        lo = np.where(np.isfinite(m).any(axis=0), np.nanmin(np.where(np.isfinite(m), m, np.inf), axis=0), np.nan)
    return up.astype(np.float32), lo.astype(np.float32)


def clip(img: np.ndarray, line: str, guard: np.ndarray | None = None, edges: str = "nan",
         passes: int = PASSES) -> np.ndarray:
    """The dot clip on one line (rayleighs, float32, NaN = no data). Returns a new array."""
    a = np.asarray(img, dtype=np.float32).copy()
    thr = np.float32(THRESHOLD[line])
    rel = np.float32(RELATIVE)
    free = np.isfinite(a) if guard is None else (np.isfinite(a) & ~guard)
    with np.errstate(invalid="ignore"):
        for _ in range(passes):
            up, lo = line_medians(a, edges)
            hi = free & ((a - up) > np.maximum(thr, rel * np.abs(up)))
            a = np.where(hi, up, a)
            low = free & ~hi & ((lo - a) > np.maximum(thr, rel * np.abs(lo)))
            a = np.where(low, lo, a)
    return a.astype(np.float32)


# ---------------------------------------------------------------- guard list

def guard_list(catalog: Path) -> list[dict]:
    """Catalog targets the clip leaves alone: longest size under 1 arcminute, or a planetary nebula under 2. Each gets
    a disc 1.5 times its size across (radius 0.75 x size), at least 30 arcseconds in radius."""
    db = sqlite3.connect(f"file:{catalog}?mode=ro", uri=True)
    rows = db.execute("SELECT id, kind, ra_deg, dec_deg, maj_arcmin FROM target "
                      "WHERE maj_arcmin < 1 OR (kind = 'pn' AND maj_arcmin < 2) ORDER BY id").fetchall()
    db.close()
    return [{"id": i, "kind": k, "ra": ra, "dec": dec, "size_arcmin": m,
             "radius_arcsec": max(0.75 * m * 60.0, 30.0)} for i, k, ra, dec, m in rows]


class Guard:
    """Guard discs as sets of HEALPix nested pixels (pixel centre inside the disc) at a pixel order."""

    def __init__(self, guards: list[dict], pixel_order: int):
        import healpy as hp
        self.hp = hp
        self.order = pixel_order
        self.nside = 1 << pixel_order
        self.guards = guards
        self.vec = np.array([hp.ang2vec(g["ra"], g["dec"], lonlat=True) for g in guards]) if guards else np.zeros((0, 3))
        self.rad = np.radians(np.array([g["radius_arcsec"] for g in guards]) / 3600.0)

    def near(self, centre: np.ndarray, radius: float) -> np.ndarray:
        """Indices of guards whose disc reaches within `radius` (radians) of `centre`."""
        if not len(self.vec):
            return np.zeros(0, dtype=int)
        ang = np.arccos(np.clip(self.vec @ centre, -1, 1))
        return np.nonzero(ang <= radius + self.rad)[0]

    def pixels(self, idx) -> np.ndarray:
        if len(idx) == 0:
            return np.zeros(0, dtype=np.int64)
        parts = [self.hp.query_disc(self.nside, self.vec[i], self.rad[i], inclusive=False, nest=True) for i in idx]
        return np.unique(np.concatenate(parts)).astype(np.int64)


# ---------------------------------------------------------------- HEALPix geometry (from clean.py, PR 23)

TILE = 512
NB_FACE = np.array([
    [8, 9, 10, 11, -1, -1, -1, -1, 10, 11, 8, 9],
    [5, 6, 7, 4, 8, 9, 10, 11, 9, 10, 11, 8],
    [-1, -1, -1, -1, 5, 6, 7, 4, -1, -1, -1, -1],
    [4, 5, 6, 7, 11, 8, 9, 10, 11, 8, 9, 10],
    [0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11],
    [1, 2, 3, 0, 0, 1, 2, 3, 5, 6, 7, 4],
    [-1, -1, -1, -1, 7, 4, 5, 6, -1, -1, -1, -1],
    [3, 0, 1, 2, 3, 0, 1, 2, 4, 5, 6, 7],
    [2, 3, 0, 1, -1, -1, -1, -1, 0, 1, 2, 3]], dtype=np.int64)
NB_SWAP = np.array([[0, 0, 3], [0, 0, 6], [0, 0, 0], [0, 0, 5], [0, 0, 0], [5, 0, 0], [0, 0, 0], [6, 0, 0],
                    [3, 0, 0]], dtype=np.int64)


def interleave(x, y, bits: int):
    """(x, y) to the nested index with x in the even bits."""
    x = np.asarray(x, dtype=np.int64)
    y = np.asarray(y, dtype=np.int64)
    out = np.zeros(np.broadcast(x, y).shape, dtype=np.int64)
    for b in range(bits):
        out |= ((x >> b) & 1) << (2 * b)
        out |= ((y >> b) & 1) << (2 * b + 1)
    return out


def wrap_face(x: np.ndarray, y: np.ndarray, face: int, nside: int):
    """Face pixel coordinates that may lie off the face (by less than nside) to (x, y, face) on the face that holds
    them; face = -1 where three faces meet and there is no such pixel (healpix_base.cc neighbour tables)."""
    x = np.array(x, dtype=np.int64, copy=True)
    y = np.array(y, dtype=np.int64, copy=True)
    nb = np.full(x.shape, 4, dtype=np.int64)
    m = x < 0
    x[m] += nside
    nb[m] -= 1
    m = x >= nside
    x[m] -= nside
    nb[m] += 1
    m = y < 0
    y[m] += nside
    nb[m] -= 3
    m = y >= nside
    y[m] -= nside
    nb[m] += 3
    f = NB_FACE[nb, face]
    bits = NB_SWAP[nb, face >> 2]
    m = (bits & 1) > 0
    x[m] = nside - x[m] - 1
    m = (bits & 2) > 0
    y[m] = nside - y[m] - 1
    m = (bits & 4) > 0
    x[m], y[m] = y[m].copy(), x[m].copy()
    return x, y, f


class Layout:
    """Pixel order inside a tile: pack orientation (row, col) against face (x, y) within the tile."""

    def __init__(self, orientation, fits_to_pack):
        inner = np.arange(TILE * TILE, dtype=np.int64)
        self.rows, self.cols = tile_rc(inner, orientation)
        self.xs, self.ys = deinterleave(inner)
        self.fits_to_pack = tuple(fits_to_pack)

    def pack_to_xy(self, pack: np.ndarray) -> np.ndarray:
        out = np.empty((TILE, TILE), dtype=pack.dtype)
        out[self.xs, self.ys] = pack[self.rows, self.cols]
        return out

    def xy_to_pack(self, xy: np.ndarray) -> np.ndarray:
        out = np.empty((TILE, TILE), dtype=xy.dtype)
        out[self.rows, self.cols] = xy[self.xs, self.ys]
        return out

    def fits_to_xy(self, fits: np.ndarray) -> np.ndarray:
        return self.pack_to_xy(tc.apply_transform(fits, self.fits_to_pack))


class CellGrid:
    """One order-3 cell drawn at `order` (tiles of that order), plus `margin` pixels, in face (x, y) layout."""

    CELL_ORDER = 3

    def __init__(self, order: int = 5, margin: int = 8):
        self.order = order
        self.margin = margin
        self.nside = 1 << (order + 9)                     # pixels per face side at this order
        self.cell = TILE << (order - self.CELL_ORDER)     # 2,048 at order 5
        self.canvas = self.cell + 2 * margin

    def origin(self, cell: int) -> tuple[int, int, int]:
        face = cell >> (2 * self.CELL_ORDER)
        cx, cy = deinterleave(np.array([cell & ((1 << (2 * self.CELL_ORDER)) - 1)]), self.CELL_ORDER)
        return face, int(cx[0]) * self.cell, int(cy[0]) * self.cell

    def coords(self, cell: int):
        """Per canvas pixel: (x, y, face) of the source pixel at this order, face -1 where there is none."""
        face, x0, y0 = self.origin(cell)
        X = (x0 - self.margin + np.arange(self.canvas, dtype=np.int64))[:, None]
        Y = (y0 - self.margin + np.arange(self.canvas, dtype=np.int64))[None, :]
        X, Y = np.broadcast_arrays(X, Y)
        return wrap_face(X, Y, face, self.nside)

    def tile_ids(self, x, y, f) -> np.ndarray:
        """Tile npix (at `order`) of each canvas pixel, -1 where there is none."""
        tid = np.full(x.shape, -1, dtype=np.int64)
        ok = f >= 0
        tid[ok] = (f[ok] << (2 * self.order)) + interleave(x[ok] >> 9, y[ok] >> 9, self.order)
        return tid

    def pixel_ids(self, x, y, f) -> np.ndarray:
        """HEALPix nested pixel (order + 9) of each canvas pixel, -1 where there is none."""
        pid = np.full(x.shape, -1, dtype=np.int64)
        ok = f >= 0
        bits = self.order + 9
        pid[ok] = (f[ok] << (2 * bits)) + interleave(x[ok], y[ok], bits)
        return pid

    def own_tiles(self, cell: int) -> list[int]:
        face, x0, y0 = self.origin(cell)
        n = self.cell // TILE
        return [int((face << (2 * self.order)) + interleave((x0 >> 9) + i, (y0 >> 9) + j, self.order))
                for i in range(n) for j in range(n)]

    def needed_tiles(self, cell: int) -> list[int]:
        """Tiles the cell's canvas reads, the cell's own first."""
        x, y, f = self.coords(cell)
        own = self.own_tiles(cell)
        ids = np.unique(self.tile_ids(x, y, f))
        return own + sorted(set(int(i) for i in ids if i >= 0) - set(own))

    def assemble(self, cell: int, source, lines=tc.LINES) -> dict[str, np.ndarray]:
        """The cell plus margins for each line (NaN = no data or no neighbour pixel)."""
        x, y, f = self.coords(cell)
        tid = self.tile_ids(x, y, f)
        lx, ly = x & (TILE - 1), y & (TILE - 1)
        out = {ln: np.full((self.canvas, self.canvas), np.nan, np.float32) for ln in lines}
        for t in np.unique(tid):
            if t < 0:
                continue
            tiles = source.get(int(t))
            sel = tid == t
            for ln in lines:
                a = tiles.get(ln)
                if a is not None:
                    out[ln][sel] = a[lx[sel], ly[sel]]
        return out

    def core(self, a: np.ndarray) -> np.ndarray:
        m = self.margin
        return a[m:m + self.cell, m:m + self.cell]

    def split(self, cell: int, order: int, a: np.ndarray) -> dict[int, np.ndarray]:
        """A cell's level at `order` (face x, y layout) into tiles keyed by npix at that order."""
        face, x0, y0 = self.origin(cell)
        shift = self.order - order
        n = a.shape[0] // TILE
        tx0, ty0 = (x0 >> shift) >> 9, (y0 >> shift) >> 9
        return {int((face << (2 * order)) + interleave(tx0 + i, ty0 + j, order)):
                a[i * TILE:(i + 1) * TILE, j * TILE:(j + 1) * TILE] for i in range(n) for j in range(n)}


def mean2(a: np.ndarray) -> np.ndarray:
    """2 x 2 means (the parent order), NaN only where all four children are NaN."""
    n0, n1 = a.shape[0] // 2, a.shape[1] // 2
    b = a.reshape(n0, 2, n1, 2)
    with np.errstate(all="ignore"):
        import warnings
        with warnings.catch_warnings():
            warnings.simplefilter("ignore", RuntimeWarning)
            return np.nanmean(b, axis=(1, 3)).astype(np.float32)


def parent_tile(children: dict[int, np.ndarray | None], npix: int) -> np.ndarray | None:
    """A tile from its four children (face x, y layout): child k = (npix << 2) | k sits at x = k & 1, y = k >> 1."""
    out = np.full((TILE, TILE), np.nan, np.float32)
    any_ = False
    h = TILE // 2
    for k in range(4):
        c = children.get((npix << 2) | k)
        if c is None:
            continue
        i, j = k & 1, (k >> 1) & 1
        out[i * h:(i + 1) * h, j * h:(j + 1) * h] = mean2(c)
        any_ = True
    return out if any_ else None


# ---------------------------------------------------------------- tiles

class TileSource:
    """Float tiles of the three lines at one order in face (x, y) layout, fetched once (four connections) and kept on
    disk for the job, so memory stays flat. get(npix) waits for a fetch started by prefetch(), or fetches."""

    HOSTS = ["https://www.simg.de/nebulae3/dr0_2/{name}", "https://dc.g-vo.org/nsns/q/{name}/hips"]

    def __init__(self, layout: Layout, order: int, cache: Path, connections: int = 4):
        self.layout = layout
        self.order = order
        self.cache = cache
        self.cache.mkdir(parents=True, exist_ok=True)
        self.pool = ThreadPoolExecutor(connections)
        self.futures: dict[int, Future] = {}
        self.lock = threading.Lock()
        self.stats = {"tiles": 0, "bytes": 0, "seconds": 0.0, "by_host": {}}

    def path(self, npix: int, line: str) -> Path:
        return self.cache / f"{line}-{self.order}-{npix}.npy"

    def _fetch_line(self, npix: int, line: str):
        from astropy.io import fits
        from hips import fetch
        p = self.path(npix, line)
        if p.exists():
            return
        d = (npix // 10000) * 10000
        last = None
        for host in self.HOSTS:
            url = f"{host.format(name=line)}/Norder{self.order}/Dir{d}/Npix{npix}.fits"
            t0 = time.time()
            try:
                data = fetch(url, retries=4, timeout=120)
            except RuntimeError as e:
                last = e
                continue
            with self.lock:
                h = self.stats["by_host"].setdefault(host.split("/")[2], {"tiles": 0, "bytes": 0, "seconds": 0.0})
                h["tiles"] += 1
                h["bytes"] += len(data or b"")
                h["seconds"] += time.time() - t0
            a = None
            if data is not None:
                with fits.open(io.BytesIO(data), memmap=False) as hdul:
                    a = hdul[0].data
            if a is None:
                np.save(p, np.zeros(0, np.float32))
            else:
                np.save(p, self.layout.fits_to_xy(np.asarray(a, dtype=np.float32)))
            return
        raise RuntimeError(f"all hosts failed for {line} {self.order}/{npix}: {last}")

    def _fetch(self, npix: int):
        for ln in tc.LINES:
            self._fetch_line(npix, ln)

    def prefetch(self, ids):
        with self.lock:
            for i in ids:
                if int(i) not in self.futures:
                    self.futures[int(i)] = self.pool.submit(self._fetch, int(i))

    def forget(self, ids):
        """Drop finished futures (their tiles stay on disk)."""
        with self.lock:
            for i in ids:
                fu = self.futures.get(int(i))
                if fu is not None and fu.done():
                    del self.futures[int(i)]

    def get(self, npix: int) -> dict[str, np.ndarray | None]:
        self.prefetch([npix])
        self.futures[npix].result()
        out = {}
        for ln in tc.LINES:
            a = np.load(self.path(npix, ln))
            out[ln] = None if a.size == 0 else a
        return out
