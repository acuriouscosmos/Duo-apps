"""Cleaned NSNS tiles for the v2 sky map packs (framework: "Build framework: cleaned NSNS packs" in
https://claude.ai/artifact/CXd7q6iqxLZd4HcQW8v4F7).

The survey's order-6 float tiles (6.4" pixels, rayleighs) are cleaned with a starlet (a trous B3 spline) wavelet
threshold before the 8-bit curve, and orders 5 to 3 are 2 x 2 means of the cleaned order 6, so the look does not
change between zoom levels.

Geometry. Cleaning works on one order-3 cell at a time: 4,096 x 4,096 order-6 pixels (8 x 8 tiles) plus a margin of
128 pixels on every side taken from the neighbouring tiles. The canvas is laid out in the base face's (x, y) pixel
grid at order 15 (nside 32768; x in the even bits of the nested index). A margin pixel off the face is carried onto
the neighbouring face with HEALPix's own neighbour tables (healpix_base.cc), which rotate or mirror the grid across
the edge; where three faces meet there is no neighbour and the corner is filled by reflection.

Method, per line:
  - w_1..w_5 and the smooth residual c_5 from the starlet transform, with normalised (weighted) convolution so no
    data stays no data and does not bleed into the coverage edge.
  - Noise per scale from the data: robust spread (MAD) of each wavelet plane in 128-pixel blocks, significant
    pixels masked, median-filtered over 3 x 3 blocks and interpolated to a smooth map. The survey's variance
    tiles are not used (an earlier measurement found they overstate the noise).
  - Keep a coefficient where |w_j| > k_j sigma_j (positive or negative); on scales 1 and 2, drop kept
    coefficients with fewer than 3 kept neighbours in their 3 x 3 block. c_5 is kept untouched, so large diffuse
    emission and flux stay.
"""
from __future__ import annotations

import io
import logging
import sys
import threading
import time
import warnings
from concurrent.futures import Future, ThreadPoolExecutor
from dataclasses import dataclass, field
from pathlib import Path

import numpy as np
from scipy import ndimage

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE.parent / "skydata"))
sys.path.insert(0, str(HERE))

import tilecodec as tc  # noqa: E402
from hips import deinterleave, tile_rc  # noqa: E402

log = logging.getLogger("clean")
warnings.filterwarnings("ignore", category=RuntimeWarning)

TILE = 512                       # pixels per tile side
ORDER = 6                        # the survey's finest order
NSIDE = 1 << (ORDER + 9)         # pixels per face side at order 6 (order 15 HEALPix pixels)
TILES_PER_FACE_SIDE = 1 << ORDER
CELL_ORDER = 3
CELL = TILE << (ORDER - CELL_ORDER)   # 4096 pixels: one order-3 cell at order 6
MARGIN = 128
CANVAS = CELL + 2 * MARGIN
SCALES = 5
BLOCK = 128                      # noise-estimate block

# Simg.de first (faster in an earlier project measurement), GAVO as fallback.
HOSTS = ["https://www.simg.de/nebulae3/dr0_2/{name}", "https://dc.g-vo.org/nsns/q/{name}/hips"]

# HEALPix neighbour tables (healpix_base.cc). Row = neighbour slot 0..8 (4 = same face), column = face (or face
# row for the swap table). Swap bits: 1 = mirror x, 2 = mirror y, 4 = swap x and y.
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


# ---------------------------------------------------------------- geometry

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
    """Face pixel coordinates that may lie off the face (by less than nside) to (x, y, face) on the face that
    holds them. face = -1 where three faces meet and there is no such pixel."""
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


def cell_origin(cell: int) -> tuple[int, int, int]:
    """Face and face pixel (x0, y0) of an order-3 cell's first order-6 pixel."""
    face = cell >> (2 * CELL_ORDER)
    cx, cy = deinterleave(np.array([cell & ((1 << (2 * CELL_ORDER)) - 1)]), CELL_ORDER)
    return face, int(cx[0]) * CELL, int(cy[0]) * CELL


def tile_npix(face: int, tx, ty, order: int = ORDER):
    return (np.int64(face) << (2 * order)) + interleave(tx, ty, order)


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


def canvas_coords(cell: int):
    """Per canvas pixel: (x, y, face) of the source pixel, face -1 where there is none. Arrays CANVAS x CANVAS,
    canvas axis 0 = face x, axis 1 = face y."""
    face, x0, y0 = cell_origin(cell)
    X = (x0 - MARGIN + np.arange(CANVAS, dtype=np.int64))[:, None]
    Y = (y0 - MARGIN + np.arange(CANVAS, dtype=np.int64))[None, :]
    X, Y = np.broadcast_arrays(X, Y)
    return wrap_face(X, Y, face, NSIDE)


def cell_tiles(cell: int) -> list[int]:
    """Order-6 tiles a cell's canvas reads, the cell's own 64 first."""
    face, x0, y0 = cell_origin(cell)
    own = [int(tile_npix(face, (x0 >> 9) + i, (y0 >> 9) + j)) for i in range(8) for j in range(8)]
    x, y, f = canvas_coords(cell)
    ok = f >= 0
    ids = np.unique(tile_npix(0, x[ok] >> 9, y[ok] >> 9) + (f[ok] << (2 * ORDER)))
    rest = sorted(set(int(i) for i in ids) - set(own))
    return own + rest


# ---------------------------------------------------------------- tiles

class TileSource:
    """Order-6 float tiles of the three lines in face (x, y) order, fetched once and kept on disk for the job.
    get(npix) waits for a fetch started by prefetch(), or fetches."""

    def __init__(self, layout: Layout, cache: Path, connections: int = 4, hosts: list[str] | None = None):
        self.layout = layout
        self.cache = cache
        self.cache.mkdir(parents=True, exist_ok=True)
        self.hosts = hosts or HOSTS
        self.pool = ThreadPoolExecutor(connections)
        self.futures: dict[int, Future] = {}
        self.lock = threading.Lock()
        self.stats = {"tiles": 0, "bytes": 0, "seconds": 0.0, "by_host": {}}

    def path(self, npix: int, line: str) -> Path:
        return self.cache / f"{line}-{npix}.npy"

    def _fetch_line(self, npix: int, line: str) -> np.ndarray | None:
        from astropy.io import fits
        from hips import fetch
        p = self.path(npix, line)
        if p.exists():
            a = np.load(p)
            return None if a.size == 0 else a
        d = (npix // 10000) * 10000
        last = None
        for host in self.hosts:
            url = f"{host.format(name=line)}/Norder{ORDER}/Dir{d}/Npix{npix}.fits"
            t0 = time.time()
            try:
                data = fetch(url, retries=4, timeout=120)
            except RuntimeError as e:
                last = e
                continue
            dt = time.time() - t0
            with self.lock:
                h = self.stats["by_host"].setdefault(host.split("/")[2], {"tiles": 0, "bytes": 0, "seconds": 0.0})
                h["tiles"] += 1
                h["bytes"] += len(data or b"")
                h["seconds"] += dt
            if data is None:
                np.save(p, np.zeros(0, np.float32))
                return None
            with fits.open(io.BytesIO(data), memmap=False) as hdul:
                a = hdul[0].data
            if a is None:
                np.save(p, np.zeros(0, np.float32))
                return None
            xy = self.layout.fits_to_xy(np.asarray(a, dtype=np.float32))
            np.save(p, xy)
            return xy
        raise RuntimeError(f"all hosts failed for {line} {ORDER}/{npix}: {last}")

    def _fetch(self, npix: int) -> dict[str, np.ndarray | None]:
        return {ln: self._fetch_line(npix, ln) for ln in tc.LINES}

    def prefetch(self, ids):
        with self.lock:
            for i in ids:
                if i not in self.futures:
                    self.futures[i] = self.pool.submit(self._fetch, int(i))

    def get(self, npix: int) -> dict[str, np.ndarray | None]:
        self.prefetch([npix])
        return self.futures[npix].result()

    def forget(self, ids):
        """Drop finished futures (their tiles stay on disk) so memory stays flat."""
        with self.lock:
            for i in ids:
                fu = self.futures.get(i)
                if fu is not None and fu.done():
                    del self.futures[i]


def build_canvas(cell: int, source, lines=tc.LINES) -> tuple[dict[str, np.ndarray], np.ndarray]:
    """The cell plus margins for each line (NaN = no data), and the mask of canvas pixels that have no source
    pixel (three-face corners), which are filled by reflection."""
    x, y, f = canvas_coords(cell)
    ok = f >= 0
    tid = np.full(x.shape, -1, dtype=np.int64)
    tid[ok] = (f[ok] << (2 * ORDER)) + interleave(x[ok] >> 9, y[ok] >> 9, ORDER)
    lx, ly = x & (TILE - 1), y & (TILE - 1)
    out = {ln: np.full((CANVAS, CANVAS), np.nan, np.float32) for ln in lines}
    # Tiles are 512-aligned on every face, so a canvas block of 512 (or a margin strip) reads one tile.
    edges = [0, MARGIN] + [MARGIN + k * TILE for k in range(1, 8)] + [MARGIN + CELL, CANVAS]
    for a0, a1 in zip(edges[:-1], edges[1:]):
        for b0, b1 in zip(edges[:-1], edges[1:]):
            blk = (slice(a0, a1), slice(b0, b1))
            ids = np.unique(tid[blk])
            for t in ids:
                if t < 0:
                    continue
                tiles = source.get(int(t))
                sel = tid[blk] == t
                for ln in lines:
                    a = tiles.get(ln)
                    if a is None:
                        continue
                    dst = out[ln][blk]
                    dst[sel] = a[lx[blk][sel], ly[blk][sel]]
    missing = ~ok
    if missing.any():
        face, x0, y0 = cell_origin(cell)
        i, j = np.nonzero(missing)
        # Mirror across the face edge in each axis that is off the face.
        ex_lo, ex_hi = MARGIN - x0, MARGIN - x0 + NSIDE        # canvas index of face x = 0 and x = NSIDE
        ey_lo, ey_hi = MARGIN - y0, MARGIN - y0 + NSIDE
        ii = np.where(i < ex_lo, 2 * ex_lo - 1 - i, np.where(i >= ex_hi, 2 * ex_hi - 1 - i, i))
        jj = np.where(j < ey_lo, 2 * ey_lo - 1 - j, np.where(j >= ey_hi, 2 * ey_hi - 1 - j, j))
        for ln in lines:
            out[ln][i, j] = out[ln][ii, jj]
    return out, missing


# ---------------------------------------------------------------- starlet

H = np.array([1, 4, 6, 4, 1], dtype=np.float32) / 16.0


def _smooth_axis(a: np.ndarray, step: int, axis: int) -> np.ndarray:
    pad = 2 * step
    widths = [(0, 0), (0, 0)]
    widths[axis] = (pad, pad)
    p = np.pad(a, widths, mode="symmetric")
    n = a.shape[axis]
    out = np.zeros_like(a)
    for k, h in enumerate(H):
        s = k * step
        out += h * (p[s:s + n] if axis == 0 else p[:, s:s + n])
    return out


def smooth(a: np.ndarray, step: int) -> np.ndarray:
    return _smooth_axis(_smooth_axis(a, step, 0), step, 1)


def starlet(img: np.ndarray, valid: np.ndarray, scales: int = SCALES):
    """Wavelet planes w_1..w_J and the residual c_J with normalised convolution over the valid pixels."""
    m = valid.astype(np.float32)
    c = np.where(valid, img, 0).astype(np.float32)
    planes = []
    for j in range(scales):
        step = 1 << j
        den = smooth(m, step)
        num = smooth(c * m, step)
        nxt = np.where(den > 1e-4, num / np.maximum(den, 1e-4), 0).astype(np.float32)
        w = np.where(valid, c - nxt, 0).astype(np.float32)
        planes.append(w)
        c = np.where(valid, nxt, c)
    return planes, c


def _blocks(a: np.ndarray, step: int = 2) -> np.ndarray:
    n = a.shape[0] // BLOCK
    b = a[:n * BLOCK, :n * BLOCK].reshape(n, BLOCK, n, BLOCK)[:, ::step, :, ::step]
    return b.transpose(0, 2, 1, 3).reshape(n, n, -1)


def noise_map(w: np.ndarray, valid: np.ndarray, clip: float = 3.0) -> tuple[np.ndarray, float]:
    """Smooth per-pixel noise of one wavelet plane: block MAD, significant pixels masked, 3 x 3 block median,
    interpolated. Returns the map and its median."""
    d = np.where(valid, w, np.nan)
    b = _blocks(d)
    sig = 1.4826 * np.nanmedian(np.abs(b - np.nanmedian(b, axis=2)[..., None]), axis=2)
    for _ in range(2):
        bb = np.where(np.abs(b) <= clip * sig[..., None], b, np.nan)
        sig = 1.4826 * np.nanmedian(np.abs(bb - np.nanmedian(bb, axis=2)[..., None]), axis=2)
    frac = np.mean(np.isfinite(b), axis=2)
    sig[(frac < 0.25) | ~np.isfinite(sig) | (sig <= 0)] = np.nan
    med = float(np.nanmedian(sig)) if np.isfinite(sig).any() else 0.0
    sig = np.where(np.isfinite(sig), sig, med)
    sig = ndimage.median_filter(sig, size=3, mode="nearest")
    full = ndimage.zoom(sig, BLOCK, order=1, mode="nearest", grid_mode=True)[:w.shape[0], :w.shape[1]]
    if full.shape != w.shape:
        full = np.pad(full, [(0, w.shape[0] - full.shape[0]), (0, w.shape[1] - full.shape[1])], mode="edge")
    return full.astype(np.float32), med


@dataclass
class Setting:
    name: str
    k: tuple[float, ...]          # threshold in sigma per scale
    min_neighbours: int = 3       # scales 1 and 2: kept coefficients need this many kept neighbours
    isolated_scales: int = 2
    parent_k: float = 0.0         # also keep |w_j| > parent_k sigma_j where scale j+1 is kept there (0 = off)
    iterations: int = 0           # residual passes through the kept support (restores amplitude, adds no support)
    rule: str = "hard"            # hard: keep w as is; garrote: w - t^2 / w (continuous at the threshold t)

    def gentler(self, by: float = 0.5) -> "Setting":
        return Setting(f"{self.name}-gentle", tuple(round(v - by, 2) for v in self.k), self.min_neighbours,
                       self.isolated_scales, self.parent_k, self.iterations, self.rule)


# The framework's thresholds as written ("spec"); the same with the multiresolution support filled in down the scales
# and two residual passes ("support"); and that with the garrote rule ("smooth"), which fades faint structure out
# instead of cutting it into beads. Each also with the gentler setting (every threshold 0.5 lower).
SPEC = Setting("spec", (4.0, 3.5, 3.0, 3.0, 3.0))
SUPPORT = Setting("support", SPEC.k, parent_k=2.0, iterations=2)
SMOOTH = Setting("smooth", SPEC.k, parent_k=2.0, iterations=2, rule="garrote")
SETTINGS = {s.name: s for s in (SPEC, SPEC.gentler(), SUPPORT, SUPPORT.gentler(), SMOOTH, SMOOTH.gentler())}
DEFAULT = SMOOTH
# Pick order when several pass every numeric test: least texture first (synthetic tests), then the most faint signal.
PREFERENCE = ["smooth-gentle", "smooth", "support-gentle", "support", "spec-gentle", "spec"]


@dataclass
class Cleaned:
    image: np.ndarray                         # cleaned canvas, NaN where no data
    noise: list[float] = field(default_factory=list)       # median sigma per scale
    kept: list[float] = field(default_factory=list)        # fraction of valid coefficients kept per scale
    pixel_noise: np.ndarray | None = None     # per-pixel noise of the original, sqrt(sum sigma_j^2)


def shrink(w: np.ndarray, keep: np.ndarray, t: np.ndarray, rule: str) -> np.ndarray:
    """Kept coefficients: as they are (hard) or pulled in by t^2 / w (non-negative garrote), which meets zero at
    the threshold, so a structure near the noise fades out instead of breaking into beads."""
    if rule == "garrote":
        safe = np.where(keep, w, 1.0)
        return np.where(keep, w - np.sign(w) * np.minimum(np.abs(w), t * t / np.abs(safe)), 0).astype(np.float32)
    return np.where(keep, w, 0)


def support(planes: list[np.ndarray], valid: np.ndarray, setting: Setting):
    """Which coefficients are kept (the multiresolution support), and each scale's noise map and median."""
    sigs, meds = [], []
    for w in planes:
        sig, med = noise_map(w, valid)
        sigs.append(sig)
        meds.append(med)
    keep = [(np.abs(w) > setting.k[j] * sigs[j]) & valid for j, w in enumerate(planes)]
    if setting.parent_k > 0:
        for j in range(len(planes) - 2, -1, -1):     # coarse to fine, so support can run down several scales
            w = planes[j]
            keep[j] |= keep[j + 1] & (np.abs(w) > setting.parent_k * sigs[j]) & valid
    for j in range(min(setting.isolated_scales, len(planes))):
        k8 = keep[j].astype(np.float32)
        nbrs = ndimage.uniform_filter(k8, size=3, mode="constant") * 9.0 - k8
        keep[j] &= nbrs >= setting.min_neighbours - 0.5
    return keep, sigs, meds


def clean(img: np.ndarray, setting: Setting = DEFAULT, want_noise: bool = False) -> Cleaned:
    valid = np.isfinite(img)
    if valid.mean() < 0.001:
        return Cleaned(img.copy(), [0.0] * SCALES, [0.0] * SCALES)
    planes, rec = starlet(img, valid)
    keep, sigs, meds = support(planes, valid, setting)
    for j, w in enumerate(planes):
        rec = rec + shrink(w, keep[j], setting.k[j] * sigs[j], setting.rule)
    base = np.where(valid, img, 0).astype(np.float32)
    for _ in range(setting.iterations):
        # Residual pass: what the reconstruction misses on the support goes back in (Starck & Murtagh's
        # iterative multiresolution-support reconstruction). No new support, so noise is not re-admitted.
        r_planes, r_c = starlet(np.where(valid, base - rec, np.nan), valid)
        rec = rec + r_c + sum(np.where(keep[j], w, 0) for j, w in enumerate(r_planes))
    kept = [float(k.sum() / max(valid.sum(), 1)) for k in keep]
    out = np.where(valid, rec, np.nan).astype(np.float32)
    pix = np.sqrt(sum(s ** 2 for s in sigs)) if want_noise else None
    return Cleaned(out, meds, kept, pix)


# ---------------------------------------------------------------- levels and tiles

def mean2(a: np.ndarray) -> np.ndarray:
    """2 x 2 means (the parent order), NaN only where all four children are NaN."""
    n0, n1 = a.shape[0] // 2, a.shape[1] // 2
    b = a.reshape(n0, 2, n1, 2)
    return np.nanmean(b, axis=(1, 3)).astype(np.float32)


def core(canvas: np.ndarray) -> np.ndarray:
    return canvas[MARGIN:MARGIN + CELL, MARGIN:MARGIN + CELL]


def cell_levels(core6: np.ndarray) -> dict[int, np.ndarray]:
    """The cell at orders 6, 5, 4, 3 (face x, y layout)."""
    levels = {ORDER: core6}
    a = core6
    for o in range(ORDER - 1, CELL_ORDER - 1, -1):
        a = mean2(a)
        levels[o] = a
    return levels


def level_tiles(cell: int, order: int, a: np.ndarray) -> dict[int, np.ndarray]:
    """Split a cell's level into tiles (face x, y layout), keyed by npix at that order."""
    face, x0, y0 = cell_origin(cell)
    shift = ORDER - order
    n = a.shape[0] // TILE
    tx0, ty0 = (x0 >> shift) >> 9, (y0 >> shift) >> 9
    out = {}
    for i in range(n):
        for j in range(n):
            out[int(tile_npix(face, tx0 + i, ty0 + j, order))] = a[i * TILE:(i + 1) * TILE, j * TILE:(j + 1) * TILE]
    return out
