"""Real-sky pictures of the catalog's targets for TargetPlanner (plan, "Build framework":
https://claude.ai/artifact/HE6kwL1Dvf55SGaV6z4oE9).

Every catalog target north of declination -35 gets a page picture (1026 x 480, the "banner") and a thumbnail cut from
its centre square (192 x 192). The field is 1.4 times the major axis, at least 5 arcminutes, north up and east left.

    photos  --photos DIR     DSS2 colour cutouts from CDS hips2fits, one JPEG per target. Resumes: files already there
                             are kept. Stops cleanly at --budget-minutes and exits 3 if any are still missing.
    order6  --photos DIR --order6 DIR   which targets need line colours, and the survey's order-6 tiles for the
                             small ones (dot clipped like the app's own)
    render  --photos DIR --packs DIR --order6 DIR --out DIR   picks photo or line colours per target and writes the
                             release files, the report (out/TARGETIMAGES.md) and the contact sheets

Release files:
    thumbs.sqlite     thumb(id, source, data, banner_offset, banner_length, banner_sha256) and meta(key, value);
                      source is "photo" or "lines", data is WebP
    banners.bin       the page pictures (WebP) end to end; the app reads one with an HTTP Range request
    manifest.json     sizes, SHA-256, counts, the settings below
    LICENSE-IMAGES.txt

Line colours come from the published v2 tile packs (orders 0 to 5) and, for fields too small for them, the survey's
order-6 tiles. Which picture a target gets (`pick`): galaxies and clusters the photo; emission nebulae, supernova
remnants and clusters with nebula the line colours; planetary nebulae and nebulae under 8 arcminutes the photo if they
show in it; dark and reflection nebulae the photo unless only the lines show them; `continuum` = 1 always the photo.
Corrections by hand are in target_images_overrides.json (source, field_arcmin, ra, dec per id).

The survey hosts are not reachable from the cloud sandbox: runs in GitHub Actions (target-images.yml). `render` alone
works in the sandbox with some photos in place (--only-with-photos).
"""
from __future__ import annotations

import argparse
import functools
import hashlib
import io
import json
import logging
import re
import sqlite3
import sys
import time
import urllib.error
import urllib.parse
import urllib.request
import warnings
from collections import Counter, defaultdict
from concurrent.futures import ThreadPoolExecutor, as_completed
from dataclasses import dataclass
from multiprocessing import Pool
from pathlib import Path

import healpy as hp
import numpy as np
from PIL import Image, ImageDraw
from scipy.ndimage import gaussian_filter, percentile_filter

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE.parent / "skydata"))
sys.path.insert(0, str(HERE))

import dotclip as dc  # noqa: E402
import tilecodec as tc  # noqa: E402
from hips import deinterleave  # noqa: E402

log = logging.getLogger("target_images")
warnings.filterwarnings("ignore", message="Mean of empty slice", category=RuntimeWarning)

CATALOG = HERE.parent.parent / "apps" / "TargetPlanner" / "Resources" / "targets.sqlite"
OVERRIDES = HERE / "target_images_overrides.json"
FORMAT_VERSION = 1
TAG = "targetimages-v1"

SOUTH_LIMIT = -35.0                   # degrees; the catalog list's own limit for Jake's latitude
LISTED_ARCMIN = 2.3                   # smallest target the RC6 list shows; smaller ones appear in searches
FIELD_FACTOR, FIELD_MIN = 1.4, 5.0    # field height: factor x major axis, at least this (arcminutes)
FIELD_MAX = 40 * 60.0                 # a tangent-plane banner is 2.14 times wider than this
BANNER = (1026, 480)
THUMB = 192
THUMB_QUALITY, THUMB_QUALITY_SMALL, BANNER_QUALITY = 70, 55, 75      # small: targets under LISTED_ARCMIN

HOSTS = ["https://alasky.cds.unistra.fr", "https://alaskybis.cds.unistra.fr"]
PHOTO_SURVEY = "CDS/P/DSS2/color"
USER_AGENT = "TargetPlanner-SkyMap/1.0"
CONNECTIONS = 4

LINE_KINDS = {"emission", "snr", "cluster_neb", "pn"}
PHOTO_KINDS = {"galaxy", "open_cluster", "globular"}
SURVEY_PREFIX = "NSNS-"               # targets found in the narrowband survey itself: always in line colours
SMALL_ARCMIN = 8.0
BLUE_MISSING = 0.12                   # blue over red in a photo's brightest pixels, below this there is no blue plate
PHOTO_CLEAR, PHOTO_FAINT = 25, 10     # `structure` of a photo that shows its nebula clearly, and at all
ORDER6_ARCMIN = 15.0                  # line targets under this get the survey's order 6
# What each line looks like: hydrogen-alpha red, oxygen teal, sulfur yellow (the map's "Red, teal, yellow").
LINE_RGB = {"halpha": (1.0, 0.12, 0.05), "oiii": (0.0, 0.62, 0.9), "sii": (0.35, 0.45, 0.0)}
FLOOR = {"halpha": 40.0, "oiii": 14.0, "sii": 14.0}      # rayleighs: white point never below this
BLACK_MIN = {"halpha": 2.0, "oiii": 0.5, "sii": 0.5}
STRETCH = 8.0                                             # asinh softening


# ---------------------------------------------------------------- targets

@dataclass(frozen=True)
class Target:
    id: str
    kind: str
    name: str
    ra: float
    dec: float
    maj: float
    field: float            # height of both pictures, arcminutes
    continuum: bool
    forced: str | None      # source set by hand, or lines for the targets found in the narrowband survey itself

    @property
    def file(self) -> str:
        """The photo's name in the cache. It changes with the field, so a corrected field is fetched again."""
        field = hashlib.sha1(f"{self.ra:.6f} {self.dec:.6f} {self.field:.3f}".encode()).hexdigest()[:8]
        return f"{urllib.parse.quote(self.id, safe='')}-{field}.jpg"

    @property
    def can_use_lines(self) -> bool:
        if self.forced:
            return self.forced == "lines"
        return self.kind not in PHOTO_KINDS and not self.continuum


def load_targets(catalog: Path, overrides: Path = OVERRIDES) -> list[Target]:
    fixes = json.loads(overrides.read_text())
    db = sqlite3.connect(f"file:{catalog}?mode=ro", uri=True)
    rows = db.execute("SELECT id, kind, common_name, ra_deg, dec_deg, maj_arcmin, continuum FROM target "
                      "WHERE dec_deg > ? ORDER BY id", (SOUTH_LIMIT,)).fetchall()
    db.close()
    unknown = set(fixes) - {r[0] for r in rows}
    if unknown:
        raise SystemExit(f"overrides for ids not in the catalog: {sorted(unknown)}")
    out = []
    for id_, kind, name, ra, dec, maj, continuum in rows:
        f = fixes.get(id_, {})
        field = f.get("field_arcmin", max(FIELD_MIN, FIELD_FACTOR * maj))
        out.append(Target(id_, kind, name or "", f.get("ra", ra), f.get("dec", dec), maj, min(field, FIELD_MAX),
                          bool(continuum), f.get("source", "lines" if id_.startswith(SURVEY_PREFIX) else None)))
    return out


# ---------------------------------------------------------------- photos

def photo_url(host: str, t: Target) -> str:
    q = dict(hips=PHOTO_SURVEY, ra=round(t.ra, 6), dec=round(t.dec, 6), width=BANNER[0], height=BANNER[1],
             fov=round(t.field / 60 * BANNER[0] / BANNER[1], 6), projection="TAN", format="jpg")
    return f"{host}/hips-image-services/hips2fits?{urllib.parse.urlencode(q)}"


def fetch_photo(t: Target, folder: Path) -> str | None:
    """Fetches one cutout into the folder. None when it worked, else what went wrong."""
    path = folder / t.file
    if path.exists():
        return None
    problem = ""
    for attempt in range(4):
        host = HOSTS[attempt % len(HOSTS)]
        try:
            request = urllib.request.Request(photo_url(host, t), headers={"User-Agent": USER_AGENT})
            with urllib.request.urlopen(request, timeout=90) as r:
                data = r.read()
            with Image.open(io.BytesIO(data)) as im:
                im.load()
                if im.size != BANNER:
                    raise ValueError(f"size {im.size}")
            part = path.with_suffix(".part")
            part.write_bytes(data)
            part.rename(path)
            return None
        except (OSError, ValueError) as e:            # URLError and Pillow's errors are OSErrors
            problem = f"{type(e).__name__}: {e}"[:120]
            time.sleep(2 ** attempt)
    return problem


def photos(targets: list[Target], folder: Path, budget_minutes: float) -> int:
    folder.mkdir(parents=True, exist_ok=True)
    need = [t for t in targets if not (folder / t.file).exists()]
    log.info("photos: %d targets, %d already here", len(targets), len(targets) - len(need))
    started, failed, done = time.time(), {}, 0

    def run(t: Target):
        if time.time() - started > budget_minutes * 60:
            return t, "out of time"
        return t, fetch_photo(t, folder)

    with ThreadPoolExecutor(CONNECTIONS) as pool:
        for future in as_completed([pool.submit(run, t) for t in need]):
            t, problem = future.result()
            done += 1
            if problem:
                failed[t.id] = problem
            if done % 500 == 0:
                log.info("photos: %d of %d, %.2f s each, %d failed", done, len(need), (time.time() - started) / done,
                         len(failed))
    log.info("photos: %d missing %s", len(failed), list(failed.items())[:8])
    return len(failed)


def lift(square: np.ndarray):
    """A curve that lifts dim photos and leaves bright ones alone, measured on the thumbnail (uint8 RGB)."""
    grey = square.astype(np.float32).mean(2)
    low = np.percentile(grey, 3)
    starless = gaussian_filter(percentile_filter(grey, 40, 9), 2)
    high = max(np.percentile(starless, 99.5), 45.0)
    gain = min(3.0, max(1.0, 90.0 / max(high - low, 1.0)))

    def apply(a: np.ndarray) -> np.ndarray:
        x = np.clip((a.astype(np.float32) - low * 0.8) * gain / 255, 0, None)
        return np.clip(255 * x / (1 + 0.25 * np.maximum(x - 0.6, 0)), 0, 255).astype(np.uint8)
    return apply


def without_colour_if_blue_missing(photo: np.ndarray) -> np.ndarray:
    """DSS2 has no blue plate for eleven fields, mostly in the Milky Way; the photo there is solid orange. Those are
    shown in grey, from the red plate. The test is the blue in the brightest pixels: stars always have some."""
    red = photo[..., 0]
    bright = red >= np.percentile(red, 99.5)
    if np.median(photo[bright][:, 2]) >= BLUE_MISSING * np.median(red[bright]):
        return photo
    return np.repeat(red[..., None], 3, axis=2)


def structure(square: np.ndarray) -> float:
    """Brightness range of a thumbnail once its stars are taken out, 0 to 255: does the target show at all?"""
    grey = np.asarray(Image.fromarray(square).resize((96, 96), Image.BOX)).astype(np.float32).mean(2)
    s = gaussian_filter(percentile_filter(grey, 40, 7), 1.5)
    return float(np.percentile(s, 97) - np.percentile(s, 5))


def centre_square(banner: np.ndarray) -> np.ndarray:
    h, w = banner.shape[:2]
    x = (w - h) // 2
    return np.asarray(Image.fromarray(banner[:, x:x + h]).resize((THUMB, THUMB), Image.LANCZOS))


# ---------------------------------------------------------------- line colours

class LineTiles:
    """Rayleigh codes of the three lines per tile in face (x, y) layout: orders 0 to 5 from the published packs,
    order 6 from the clipped survey tiles `fetch_order6` left on disk."""

    def __init__(self, packs: Path, order6: Path | None):
        self.packs = packs
        self.order6 = order6
        s = json.loads((HERE / "out" / "encoding.json").read_text())
        self.layout = dc.Layout(tuple(s["tile_orientation"]), tuple(s["png_transform_from_fits"]))
        codes = np.arange(256)
        self.rayleighs = {ln: tc.decode_line(codes, ln).astype(np.float32) for ln in tc.LINES}
        self.get = functools.lru_cache(600)(self._load)

    @functools.lru_cache(None)
    def _db(self, name: str) -> sqlite3.Connection:
        path = self.packs / name
        if not path.exists():
            raise FileNotFoundError(path)
        return sqlite3.connect(f"file:{path}?mode=ro", uri=True, check_same_thread=False)

    def _load(self, order: int, npix: int) -> np.ndarray | None:
        """(3, 512, 512) codes, or None where there is no tile."""
        if order == 6:
            path = self.order6 / f"{npix}.npy" if self.order6 else None
            return np.load(path) if path and path.exists() else None
        region = npix >> (2 * (order - 1)) if order else 0
        name = "base.sqlite" if order < 3 else f"region-{region:02d}{'-o5' if order == 5 else ''}.sqlite"
        try:
            row = self._db(name).execute("SELECT data FROM tiles WHERE ord = ? AND ipix = ?", (order, npix)).fetchone()
        except FileNotFoundError:                      # a region the survey does not reach has no pack
            return None
        if row is None:
            return None
        planes = tc.unstack(tc.decode_image(row[0], "jpeg"))
        return np.stack([self.layout.pack_to_xy(planes[ln]) for ln in tc.LINES])


def sky_grid(t: Target, w: int, h: int, over: int = 1):
    """RA and Dec (degrees) at the centre of each pixel of a w x h picture, drawn `over` times finer."""
    W, H = w * over, h * over
    step = np.radians(t.field / 60) / H
    xi, eta = np.meshgrid((W / 2 - 0.5 - np.arange(W)) * step, (H / 2 - 0.5 - np.arange(H)) * step)
    a0, d0 = np.radians(t.ra), np.radians(t.dec)
    den = np.cos(d0) - eta * np.sin(d0)
    ra = a0 + np.arctan2(xi, den)
    dec = np.arctan2(np.sin(d0) + eta * np.cos(d0), np.hypot(xi, den))
    return np.degrees(ra) % 360, np.degrees(dec)


SUB = 6                                                    # bits of position kept inside a survey pixel


def sample(tiles: LineTiles, order: int, ra: np.ndarray, dec: np.ndarray) -> np.ndarray:
    """(3, ...) rayleighs between the four nearest survey pixels, NaN where none has data."""
    nside = 1 << (order + 9)
    fine = hp.ang2pix(nside << SUB, ra, dec, nest=True, lonlat=True)
    bits = order + 9 + SUB
    face = (fine >> (2 * bits)).ravel()
    fx, fy = deinterleave(fine.ravel() & ((np.int64(1) << (2 * bits)) - 1), bits)
    fx, fy = (fx + 0.5) / (1 << SUB) - 0.5, (fy + 0.5) / (1 << SUB) - 0.5
    x0, y0 = np.floor(fx).astype(np.int64), np.floor(fy).astype(np.int64)
    wx, wy = (fx - x0).astype(np.float32), (fy - y0).astype(np.float32)
    total = np.zeros((3, fine.size), np.float32)
    weight = np.zeros((3, fine.size), np.float32)
    for i, j in ((0, 0), (1, 0), (0, 1), (1, 1)):
        x, y, f = wrap(x0 + i, y0 + j, face, nside)
        w = (wx if i else 1 - wx) * (wy if j else 1 - wy)
        npix = np.where(f >= 0, (f << (2 * order)) + dc.interleave(x >> 9, y >> 9, order), -1)
        for p in np.unique(npix):
            tile = tiles.get(order, int(p)) if p >= 0 else None
            if tile is None:
                continue
            m = np.flatnonzero(npix == p)
            codes = tile[:, x[m] & 511, y[m] & 511]
            for k, ln in enumerate(tc.LINES):
                r = tiles.rayleighs[ln][codes[k]]
                ok = codes[k] > 0
                total[k, m[ok]] += w[m[ok]] * r[ok]
                weight[k, m[ok]] += w[m[ok]]
    with np.errstate(invalid="ignore", divide="ignore"):
        return np.where(weight > 0, total / weight, np.nan).reshape(3, *ra.shape)


def wrap(x: np.ndarray, y: np.ndarray, face: np.ndarray, nside: int):
    """dotclip.wrap_face for a face per pixel."""
    f = face.copy()
    x, y = x.copy(), y.copy()
    off = np.flatnonzero((x < 0) | (y < 0) | (x >= nside) | (y >= nside))
    for one in np.unique(face[off]):
        m = off[face[off] == one]
        x[m], y[m], f[m] = dc.wrap_face(x[m], y[m], int(one), nside)
    return x, y, f


def order_for(t: Target, max_order: int) -> int:
    """The coarsest order whose pixels are no bigger than the banner's."""
    pixel = np.radians(t.field / 60) / BANNER[1]
    return next((o for o in range(max_order) if hp.nside2resol(1 << (o + 9)) <= pixel), max_order)


def stretch(small: np.ndarray, good: np.ndarray, line: str, faint: bool) -> tuple[float, float, float]:
    """Black point, white point and softening (rayleighs) from a line's 96 x 96 centre square. Targets found in the
    survey itself (`faint`) are dimmer than the stars left in it, so for them the stars are taken out before
    measuring and the floor is a third as high."""
    low, high = np.percentile(good, [5, 99.7])
    floor = FLOOR[line]
    if faint:
        calm = gaussian_filter(percentile_filter(np.nan_to_num(small, nan=float(np.median(good))), 40, 7), 1.5)
        high, floor = 1.3 * np.percentile(calm, 99.5), floor / 3
    black = max(BLACK_MIN[line], 0.8 * low)
    white = max(high, floor, 2 * black if faint else 3 * black)
    return black, white, max((white - black) / STRETCH, 0.5)


def line_picture(tiles: LineTiles, t: Target, max_order: int):
    """(banner, thumbnail, share of the thumbnail without data) in line colours, stretched for this target."""
    order = order_for(t, max_order)
    w, h = BANNER
    pixel = np.degrees(hp.nside2resol(1 << (order + 9))) * 60 / (t.field / h)     # survey pixel in banner pixels
    over = 1 if pixel > 2 else 2
    r = sample(tiles, order, *sky_grid(t, w, h, over))
    r = np.nanmean(r.reshape(3, h, over, w, over), axis=(2, 4)) if over > 1 else r
    if pixel > 1.5:                                   # hide the survey's own pixel grid
        nodata = np.isnan(r)
        r = np.stack([gaussian_filter(np.nan_to_num(p), 0.5 * pixel) for p in r])
        r[nodata] = np.nan
    x = (w - h) // 2
    square = r[:, :, x:x + h]
    empty = float(np.isnan(square[0]).mean())
    rgb = np.zeros((h, w, 3), np.float32)
    block = h // 96
    for k, ln in enumerate(tc.LINES):
        small = np.nanmean(square[k][:96 * block, :96 * block].reshape(96, block, 96, block), axis=(1, 3))
        good = small[np.isfinite(small)]
        if good.size == 0:
            continue
        black, white, soft = stretch(small, good, ln, faint=t.id.startswith(SURVEY_PREFIX))
        v = np.arcsinh(np.maximum(np.nan_to_num(r[k], nan=-1.0) - black, 0) / soft) / np.arcsinh((white - black) / soft)
        rgb += np.clip(v, 0, 1)[..., None] * np.array(LINE_RGB[ln], np.float32)
    banner = (np.clip(rgb, 0, 1) * 255 + 0.5).astype(np.uint8)
    return banner, centre_square(banner), empty


# ---------------------------------------------------------------- order 6 for small nebulae

def wants_order6(t: Target, photo_shows: float) -> bool:
    return t.kind in LINE_KINDS and t.maj < ORDER6_ARCMIN and needs_lines(t, photo_shows)


def order6_tiles(t: Target) -> set[int]:
    ra, dec = sky_grid(t, *BANNER)
    return set(int(i) for i in np.unique(hp.ang2pix(1 << 6, ra, dec, nest=True, lonlat=True)))


def fetch_order6(targets: list[Target], shows: dict[str, float], folder: Path, catalog: Path):
    """The survey's order-6 tiles the small line targets need, dot clipped the way the app clips its own order-6
    tiles (mirrored edges, small catalog objects left alone), saved as codes in face (x, y) layout."""
    folder.mkdir(parents=True, exist_ok=True)
    coverage3 = set(json.loads((HERE / "out" / "encoding.json").read_text())["order3_coverage"])
    chosen = [t for t in targets if wants_order6(t, shows.get(t.id, 0.0))]
    need = sorted({p for t in chosen for p in order6_tiles(t) if p >> 6 in coverage3})
    todo = [p for p in need if not (folder / f"{p}.npy").exists()]
    log.info("order 6: %d targets, %d tiles, %d to fetch", len(chosen), len(need), len(todo))
    s = json.loads((HERE / "out" / "encoding.json").read_text())
    layout = dc.Layout(tuple(s["tile_orientation"]), tuple(s["png_transform_from_fits"]))
    source = dc.TileSource(layout, 6, folder / "raw", CONNECTIONS)
    guard = dc.Guard(dc.guard_list(catalog), pixel_order=6 + 9)
    source.prefetch(todo)
    own = np.arange(512 * 512, dtype=np.int64)
    xs, ys = deinterleave(own)
    for n, p in enumerate(todo, 1):
        raw = source.get(p)
        near = guard.near(np.array(hp.pix2vec(1 << 6, p, nest=True)), np.radians(1.0))
        ids = np.empty((512, 512), np.int64)
        ids[xs, ys] = (np.int64(p) << 18) | own
        mask = np.isin(ids, guard.pixels(near)) if len(near) else None
        codes = np.zeros((3, 512, 512), np.uint8)
        for k, ln in enumerate(tc.LINES):
            if raw[ln] is not None:
                codes[k] = tc.encode_line(dc.clip(raw[ln], ln, mask, edges="reflect"), ln)
            source.path(p, ln).unlink(missing_ok=True)
        np.save(folder / f"{p}.npy", codes)
        source.forget([p])
        if n % 100 == 0:
            log.info("order 6: %d of %d", n, len(todo))


# ---------------------------------------------------------------- the choice

def prefers_photo(t: Target) -> bool:
    """Nebulae the photo is tried for first."""
    return t.kind == "pn" or t.maj < SMALL_ARCMIN


def needs_lines(t: Target, photo_shows: float) -> bool:
    """Whether the line colours have to be drawn before `pick` can choose."""
    if t.forced or not t.can_use_lines:
        return t.forced == "lines"
    if t.kind in LINE_KINDS:
        return not (prefers_photo(t) and photo_shows >= PHOTO_CLEAR)
    return photo_shows < PHOTO_FAINT and t.maj >= 12


def pick(t: Target, photo_shows: float, lines_show: float) -> tuple[str, bool]:
    """("photo" or "lines", whether the target shows in it)."""
    if t.forced:
        return t.forced, True
    if not t.can_use_lines:
        return "photo", True
    if t.kind in LINE_KINDS:
        if prefers_photo(t) and photo_shows >= PHOTO_CLEAR:
            return "photo", True
        if lines_show >= 30:
            return "lines", True
        return "photo", photo_shows >= PHOTO_FAINT
    if photo_shows >= PHOTO_FAINT:                                          # dark and reflection nebulae
        return "photo", True
    if lines_show >= 60 and t.maj >= 12:
        return "lines", True
    return "photo", False


def webp(a: np.ndarray, quality: int) -> bytes:
    out = io.BytesIO()
    Image.fromarray(a).save(out, "WEBP", quality=quality, method=6)
    return out.getvalue()


_state: dict = {}


def _start(photo_dir: Path, packs: Path | None, order6: Path | None, shows: dict[str, float]):
    _state.update(photos=photo_dir, shows=shows, tiles=LineTiles(packs, order6) if packs else None)


def read_photo(t: Target) -> np.ndarray:
    return without_colour_if_blue_missing(np.asarray(Image.open(_state["photos"] / t.file).convert("RGB")))


def _photo_shows(t: Target) -> tuple[str, float]:
    return t.id, structure(centre_square(read_photo(t)))


def _render(t: Target) -> dict:
    photo = read_photo(t)
    square = centre_square(photo)
    photo_shows, lines_show, lines = _state["shows"][t.id], 0.0, None
    if needs_lines(t, photo_shows):
        lines = line_picture(_state["tiles"], t, 6 if wants_order6(t, photo_shows) else 5)
        lines_show = structure(lines[1]) if lines[2] < 0.2 else 0.0
    source, shown = pick(t, photo_shows, lines_show)
    if source == "lines":
        banner, thumb = lines[0], lines[1]
    else:
        curve = lift(square)
        banner, thumb = curve(photo), curve(square)
    return {"id": t.id, "kind": t.kind, "maj": t.maj, "source": source, "shows": shown, "photo_shows": photo_shows,
            "lines_show": lines_show, "blank": bool(square.std() < 1.0),
            "thumb": webp(thumb, THUMB_QUALITY if t.maj >= LISTED_ARCMIN else THUMB_QUALITY_SMALL), "banner": webp(banner, BANNER_QUALITY)}


def photo_strength(targets: list[Target], photo_dir: Path, workers: int) -> dict[str, float]:
    with Pool(workers, _start, (photo_dir, None, None, {})) as pool:
        return dict(pool.imap_unordered(_photo_shows, targets, chunksize=32))


# ---------------------------------------------------------------- outputs

LICENSE = """Pictures of deep-sky targets for TargetPlanner (personal, non-commercial iPhone app)

These files are shared under Creative Commons Attribution-NonCommercial-ShareAlike 4.0 International
(CC BY-NC-SA 4.0), https://creativecommons.org/licenses/by-nc-sa/4.0/ . thumbs.sqlite says which source each picture
has. No endorsement by any of the sources below is implied.

source = "photo": Digitized Sky Survey 2 in colour.
  The Digitized Sky Surveys were produced at the Space Telescope Science Institute under U.S. Government grant NAG
  W-2166, from photographic data obtained using the Oschin Schmidt Telescope on Palomar Mountain and the UK Schmidt
  Telescope. Copyright is held by several institutions, among them the UK SERC/PPARC, the Anglo-Australian Observatory,
  Caltech and AURA; CC BY-NC-SA 4.0, no for-profit use: https://archive.stsci.edu/dss/copyright.html . Coloured and turned into
  a HiPS by CDS, Strasbourg (CDS/P/DSS2/color, https://doi.org/10.26093/cds/aladin/ht9n-7r). Cut out with hips2fits,
  https://alasky.cds.unistra.fr/hips-image-services/hips2fits , a service provided by CDS.
  Changed here: dim fields were brightened; fields without a blue plate are shown in grey; compressed as WebP.

source = "lines": Northern Sky Narrowband Survey (NSNS) DR0.2 by Stefan Ziegenbalg,
  http://www.simg.de/nebulae3/dr0_2 (HiPS mirror: GAVO Data Center, https://dc.g-vo.org/nsns), CC BY-NC-SA 4.0. NSNS
  acknowledges use of WHAM data (Wisconsin H-Alpha Mapper, funded by the National Science Foundation).
  Changed here: faint left-over stars removed (see LICENSE-NSNS.txt in the skytiles-nsns-dr0.2-v2 release); each line
  stretched for its own target and drawn in one colour (hydrogen-alpha red, doubly ionised oxygen teal, ionised sulfur
  yellow); compressed as WebP. These are not true colours.
"""


def sha256(path: Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as f:
        for chunk in iter(lambda: f.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest()


def write_release(results: list[dict], out: Path, tag: str) -> dict:
    out.mkdir(parents=True, exist_ok=True)
    path = out / "thumbs.sqlite"
    path.unlink(missing_ok=True)
    db = sqlite3.connect(path)
    db.execute("CREATE TABLE thumb (id TEXT PRIMARY KEY, source TEXT NOT NULL, data BLOB NOT NULL, "
               "banner_offset INTEGER NOT NULL, banner_length INTEGER NOT NULL, banner_sha256 TEXT NOT NULL)")
    db.execute("CREATE TABLE meta (key TEXT PRIMARY KEY, value TEXT NOT NULL)")
    offset = 0
    with (out / "banners.bin").open("wb") as f:
        for r in results:
            db.execute("INSERT INTO thumb VALUES (?, ?, ?, ?, ?, ?)",
                       (r["id"], r["source"], r["thumb"], offset, len(r["banner"]),
                        hashlib.sha256(r["banner"]).hexdigest()))
            f.write(r["banner"])
            offset += len(r["banner"])
    db.executemany("INSERT INTO meta VALUES (?, ?)", [("format_version", str(FORMAT_VERSION)), ("tag", tag)])
    db.commit()
    db.execute("VACUUM")
    db.close()
    (out / "LICENSE-IMAGES.txt").write_text(LICENSE)
    manifest = {"format_version": FORMAT_VERSION, "tag": tag, "created": time.strftime("%Y-%m-%dT%H:%MZ", time.gmtime()),
                "targets": len(results), "sources": dict(Counter(r["source"] for r in results)),
                "thumb_pixels": THUMB, "banner_pixels": list(BANNER), "codec": "webp",
                "licence": "CC BY-NC-SA 4.0; see LICENSE-IMAGES.txt",
                "files": [{"name": n, "bytes": (out / n).stat().st_size, "sha256": sha256(out / n)}
                          for n in ("thumbs.sqlite", "banners.bin")]}
    (out / "manifest.json").write_text(json.dumps(manifest, indent=1))
    return manifest


def check_release(out: Path, targets: list[Target]):
    """Every target has a row, and every banner reads back from its own range."""
    db = sqlite3.connect(f"file:{out / 'thumbs.sqlite'}?mode=ro", uri=True)
    rows = db.execute("SELECT id, data, banner_offset, banner_length, banner_sha256 FROM thumb").fetchall()
    missing = {t.id for t in targets} - {r[0] for r in rows}
    if missing:
        raise SystemExit(f"{len(missing)} targets without a picture: {sorted(missing)[:10]}")
    with (out / "banners.bin").open("rb") as f:
        for id_, data, offset, length, digest in rows:
            f.seek(offset)
            b = f.read(length)
            if hashlib.sha256(b).hexdigest() != digest:
                raise SystemExit(f"banner of {id_} does not match its checksum")
            if Image.open(io.BytesIO(data)).size != (THUMB, THUMB) or Image.open(io.BytesIO(b)).size != BANNER:
                raise SystemExit(f"wrong picture size for {id_}")
    log.info("release checked: %d targets", len(rows))


def report(results: list[dict], manifest: dict, path: Path):
    mb = 1e6
    size = {f["name"]: f["bytes"] / mb for f in manifest["files"]}
    listed = [r for r in results if r["maj"] >= LISTED_ARCMIN]
    banners = np.array([len(r["banner"]) for r in results]) / 1e3
    L = [f"**One download of {size['thumbs.sqlite']:.1f} MB for {len(results):,} targets. Page pictures: "
         f"{np.median(banners):.0f} KB typical, {np.percentile(banners, 95):.0f} KB at the 95th percentile, "
         f"{banners.max():.0f} KB at most ({size['banners.bin']:.0f} MB in all, kept on GitHub).**", "",
         f"# Target pictures ({manifest['tag']})", "",
         f"Built {manifest['created']} by `.github/workflows/target-images.yml` (`tools/skymap/target_images.py`). "
         f"Listed means {LISTED_ARCMIN}′ or more ({len(listed):,} targets, "
         f"{sum(len(r['thumb']) for r in listed) / mb:.1f} MB of the thumbnails).", "",
         "| Kind | Listed | Line colours | Photo | Neither shows it | All sizes |", "|---|---|---|---|---|---|"]
    by = defaultdict(list)
    for r in listed:
        by[r["kind"]].append(r)
    every = Counter(r["kind"] for r in results)

    def row(name, rs, total):
        lines = sum(r["source"] == "lines" for r in rs)
        faint = sum(not r["shows"] for r in rs)
        return f"| {name} | {len(rs)} | {lines} | {len(rs) - lines - faint} | {faint} | {total} |"
    L += [row(k, by[k], every[k]) for k in sorted(every, key=lambda k: -len(by[k]))]
    L.append(row("**All**", listed, len(results)))
    blank = [r["id"] for r in results if r["blank"]]
    L += ["", f"Blank survey photos: {len(blank)}" + (f" ({', '.join(blank[:20])})" if blank else "") + "."]
    path.write_text("\n".join(L) + "\n")


def sheet(results: list[dict], path: Path, columns: int = 8, cell: int = 150):
    """Contact sheet: thumbnails with id and source letter (P photo, L line colours, ? neither shows it)."""
    label = 16
    rows = (len(results) + columns - 1) // columns
    im = Image.new("RGB", (columns * cell, rows * (cell + label)), (18, 18, 22))
    d = ImageDraw.Draw(im)
    for n, r in enumerate(results):
        x, y = n % columns * cell, n // columns * (cell + label)
        im.paste(Image.open(io.BytesIO(r["thumb"])).convert("RGB").resize((cell - 4, cell - 4), Image.LANCZOS), (x + 2, y + label))
        mark = "?" if not r["shows"] else r["source"][0].upper()
        d.text((x + 3, y + 3), f"{r['id'][:17]}  {mark}", fill=(230, 230, 230))
    im.save(path, quality=82)


def banner_sheet(results: list[dict], path: Path, columns: int = 2):
    w, h, label = 600, 281, 16
    rows = (len(results) + columns - 1) // columns
    im = Image.new("RGB", (columns * w, rows * (h + label)), (18, 18, 22))
    d = ImageDraw.Draw(im)
    for n, r in enumerate(results):
        x, y = n % columns * w, n // columns * (h + label)
        im.paste(Image.open(io.BytesIO(r["banner"])).convert("RGB").resize((w - 4, h), Image.LANCZOS), (x + 2, y + label))
        d.text((x + 3, y + 3), f"{r['id']}  {r['source']}  {len(r['banner']) / 1e3:.0f} KB", fill=(230, 230, 230))
    im.save(path, quality=82)


SHOWCASE = ["M31", "M42", "Sh2-240", "NGC7822", "NGC7023", "Sh2-129", "NGC6960", "M27", "M45", "NGC2244", "LDN1622",
            "M51", "IC1396", "NGC7635", "M13", "Sh2-132"]


def sheets(results: list[dict], targets: list[Target], folder: Path):
    folder.mkdir(parents=True, exist_ok=True)
    by_id = {r["id"]: r for r in results}
    names = {t.id: t.name for t in targets}
    messier = sorted((i for i in by_id if i[0] == "M" and i[1:].isdigit()), key=lambda i: int(i[1:]))
    radio = re.compile(r"G\d")                       # remnants known mostly from radio surveys
    named = sorted((r["id"] for r in results if names[r["id"]] and r["id"] not in messier and not radio.match(r["id"])
                    and not r["id"].startswith(SURVEY_PREFIX)),
                   key=lambda i: -by_id[i]["maj"])
    best = [by_id[i] for i in messier + named][:200]
    for n in range(0, len(best), 100):
        sheet(best[n:n + 100], folder / f"targets-best-known-{n // 100 + 1}.jpg")
    rng = np.random.default_rng(1)
    for kind in sorted({r["kind"] for r in results}):
        rs = [r for r in results if r["kind"] == kind and r["maj"] >= LISTED_ARCMIN]
        if len(rs) > 96:
            rs = [rs[i] for i in sorted(rng.choice(len(rs), 96, replace=False))]
        if rs:
            sheet(rs, folder / f"targets-{kind}.jpg")
    banner_sheet([by_id[i] for i in SHOWCASE if i in by_id], folder / "targets-pages.jpg")


def main():
    logging.basicConfig(level=logging.INFO, format="%(asctime)s %(name)s %(levelname)s %(message)s")
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("stage", choices=["photos", "order6", "render"])
    ap.add_argument("--catalog", type=Path, default=CATALOG)
    ap.add_argument("--photos", type=Path, required=True)
    ap.add_argument("--packs", type=Path)
    ap.add_argument("--order6", type=Path)
    ap.add_argument("--out", type=Path)
    ap.add_argument("--report", type=Path, default=HERE / "out")
    ap.add_argument("--tag", default=TAG)
    ap.add_argument("--workers", type=int, default=4)
    ap.add_argument("--budget-minutes", type=float, default=300)
    ap.add_argument("--only-with-photos", action="store_true", help="skip targets whose photo is missing (tests)")
    a = ap.parse_args()
    targets = load_targets(a.catalog)
    if a.stage == "photos":
        sys.exit(3 if photos(targets, a.photos, a.budget_minutes) else 0)
    if a.only_with_photos:
        targets = [t for t in targets if (a.photos / t.file).exists()]
    shows = photo_strength(targets, a.photos, a.workers)
    if a.stage == "order6":
        fetch_order6(targets, shows, a.order6, a.catalog)
        return
    started = time.time()
    results = []
    with Pool(a.workers, _start, (a.photos, a.packs, a.order6, shows)) as pool:
        for r in pool.imap(_render, targets, chunksize=8):
            results.append(r)
            if len(results) % 1000 == 0:
                log.info("render: %d of %d, %.0f s", len(results), len(targets), time.time() - started)
    manifest = write_release(results, a.out, a.tag)
    check_release(a.out, targets)
    a.report.mkdir(parents=True, exist_ok=True)
    report(results, manifest, a.report / "TARGETIMAGES.md")
    sheets(results, targets, a.report / "sheets")
    log.info("thumbs %.1f MB, banners %.1f MB", *(f["bytes"] / 1e6 for f in manifest["files"]))


if __name__ == "__main__":
    main()
