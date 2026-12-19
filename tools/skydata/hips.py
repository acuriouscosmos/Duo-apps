"""HiPS tile access for TargetPlanner's sky data jobs (NSNS emission maps and friends).

Tiles are fetched once into a local cache directory and read with astropy. Sky positions map to tile
pixels through the HEALPix NESTED index at order (tile order + 9) for 512-pixel tiles: the tile is
that index >> 18, and the low 18 bits interleave the pixel's x and y. Which of the eight axis
conventions (swap, flip x, flip y) a survey's FITS tiles use is measured by probe.py against the
Finkbeiner all-sky map, then stored in out/orientation.json for measure.py.
"""
from __future__ import annotations

import logging
import time
import urllib.error
import urllib.request
from dataclasses import dataclass
from pathlib import Path

import healpy as hp
import numpy as np
from astropy.coordinates import SkyCoord
import astropy.units as u
from astropy.io import fits

log = logging.getLogger("hips")

USER_AGENT = "TargetPlanner-sky-data (personal iPhone app build; github.com/acuriouscosmos/Duo-apps)"
TILE_BITS = 9                      # 512 x 512 pixels per tile
TILE_WIDTH = 1 << TILE_BITS
INNER_MASK = (1 << (2 * TILE_BITS)) - 1

# The eight ways a tile's (x, y) can sit in the FITS array: (swap axes, flip columns, flip rows).
ORIENTATIONS = [(s, fx, fy) for s in (False, True) for fx in (False, True) for fy in (False, True)]


def fetch(url: str, retries: int = 4, timeout: int = 60) -> bytes | None:
    """GET a URL; None on 404. Retries other failures with backoff."""
    req = urllib.request.Request(url, headers={"User-Agent": USER_AGENT})
    for attempt in range(retries):
        try:
            with urllib.request.urlopen(req, timeout=timeout) as r:
                return r.read()
        except urllib.error.HTTPError as e:
            if e.code == 404:
                return None
            log.warning("HTTP %s for %s (attempt %d)", e.code, url, attempt + 1)
        except Exception as e:  # network hiccups
            log.warning("%s for %s (attempt %d)", e, url, attempt + 1)
        time.sleep(2 ** attempt)
    raise RuntimeError(f"giving up on {url}")


def parse_properties(text: str) -> dict[str, str]:
    out: dict[str, str] = {}
    for line in text.splitlines():
        line = line.strip()
        if not line or line.startswith("#") or "=" not in line:
            continue
        k, v = line.split("=", 1)
        out[k.strip()] = v.strip()
    return out


@dataclass
class Survey:
    """One HiPS survey (for example NSNS Hα, linear FITS) with a tile cache on disk."""
    name: str
    base: str
    cache: Path
    frame: str = "equatorial"      # from properties: equatorial or galactic
    max_order: int = 6
    tile_bits: int = TILE_BITS     # from properties: hips_tile_width (NSNS 512, Planck 256)

    def properties(self) -> dict[str, str]:
        path = self.cache / self.name / "properties"
        if not path.exists():
            data = fetch(f"{self.base}/properties")
            if data is None:
                raise RuntimeError(f"no properties at {self.base}")
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_bytes(data)
        props = parse_properties(path.read_text(errors="replace"))
        self.frame = props.get("hips_frame", "equatorial").lower()
        self.max_order = int(props.get("hips_order", self.max_order))
        self.tile_bits = int(props.get("hips_tile_width", 1 << self.tile_bits)).bit_length() - 1
        return props

    def tile_url(self, order: int, npix: int, ext: str = "fits") -> str:
        d = (npix // 10000) * 10000
        return f"{self.base}/Norder{order}/Dir{d}/Npix{npix}.{ext}"

    def tile_path(self, order: int, npix: int, ext: str = "fits") -> Path:
        return self.cache / self.name / f"Norder{order}" / f"Npix{npix}.{ext}"

    def download(self, order: int, npix: int, ext: str = "fits") -> Path | None:
        """Fetch one tile into the cache. A missing tile (outside coverage) leaves a .missing marker."""
        path = self.tile_path(order, npix, ext)
        marker = path.with_suffix(".missing")
        if path.exists():
            return path
        if marker.exists():
            return None
        data = fetch(self.tile_url(order, npix, ext))
        path.parent.mkdir(parents=True, exist_ok=True)
        if data is None:
            marker.touch()
            return None
        tmp = path.with_suffix(".part")
        tmp.write_bytes(data)
        tmp.rename(path)
        return path

    def load(self, order: int, npix: int) -> np.ndarray | None:
        path = self.download(order, npix)
        if path is None:
            return None
        with fits.open(path, memmap=False) as hdul:
            data = hdul[0].data
            return None if data is None else np.asarray(data, dtype=np.float32)

    def lonlat(self, ra_deg: np.ndarray, dec_deg: np.ndarray) -> tuple[np.ndarray, np.ndarray]:
        """Convert J2000 RA/Dec to the survey's own frame."""
        if self.frame.startswith("gal"):
            c = SkyCoord(ra=ra_deg * u.deg, dec=dec_deg * u.deg, frame="icrs").galactic
            return c.l.deg, c.b.deg
        return ra_deg, dec_deg

    def pixels(self, order: int, ra_deg: np.ndarray, dec_deg: np.ndarray) -> tuple[np.ndarray, np.ndarray]:
        """(tile index, inner index) at a tile order for each position."""
        lon, lat = self.lonlat(np.asarray(ra_deg, float), np.asarray(dec_deg, float))
        bits = self.tile_bits
        nside = 1 << (order + bits)
        p = hp.ang2pix(nside, lon, lat, nest=True, lonlat=True).astype(np.int64)
        return p >> (2 * bits), p & ((1 << (2 * bits)) - 1)

    def sample(self, order: int, ra_deg, dec_deg, orientation) -> np.ndarray:
        """Values at positions, NaN where there is no tile."""
        tiles, inner = self.pixels(order, ra_deg, dec_deg)
        out = np.full(tiles.shape, np.nan, dtype=np.float32)
        rows, cols = tile_rc(inner, orientation, self.tile_bits)
        for t in np.unique(tiles):
            data = self.load(order, int(t))
            if data is None:
                continue
            m = tiles == t
            out[m] = data[rows[m], cols[m]]
        return out


def deinterleave(inner: np.ndarray, bits: int = TILE_BITS) -> tuple[np.ndarray, np.ndarray]:
    """Split a nested sub-index into x (even bits) and y (odd bits)."""
    inner = np.asarray(inner, dtype=np.int64)
    x = np.zeros_like(inner)
    y = np.zeros_like(inner)
    for b in range(bits):
        x |= ((inner >> (2 * b)) & 1) << b
        y |= ((inner >> (2 * b + 1)) & 1) << b
    return x, y


def tile_rc(inner: np.ndarray, orientation, bits: int = TILE_BITS) -> tuple[np.ndarray, np.ndarray]:
    swap, flip_x, flip_y = orientation
    x, y = deinterleave(inner, bits)
    col, row = (y, x) if swap else (x, y)
    width = 1 << bits
    if flip_x:
        col = width - 1 - col
    if flip_y:
        row = width - 1 - row
    return row, col


def tangent_grid(ra0: float, dec0: float, half_width_deg: float, step_deg: float):
    """A square grid of sky points around (ra0, dec0) on the tangent plane, plus the plane offsets."""
    n = max(1, int(round(half_width_deg / step_deg)))
    offs = np.arange(-n, n + 1) * step_deg
    xi, eta = np.meshgrid(offs, offs)
    ra, dec = inverse_gnomonic(ra0, dec0, xi.ravel(), eta.ravel())
    return ra, dec, xi.ravel(), eta.ravel()


def inverse_gnomonic(ra0: float, dec0: float, xi_deg: np.ndarray, eta_deg: np.ndarray):
    """Tangent-plane offsets (xi east, eta north, degrees) to RA/Dec (degrees)."""
    a0, d0 = np.radians(ra0), np.radians(dec0)
    xi, eta = np.radians(xi_deg), np.radians(eta_deg)
    denom = np.cos(d0) - eta * np.sin(d0)
    ra = a0 + np.arctan2(xi, denom)
    dec = np.arctan2(np.sin(d0) + eta * np.cos(d0), np.hypot(xi, denom))
    return np.degrees(ra) % 360.0, np.degrees(dec)


class Finkbeiner:
    """Finkbeiner (2003) Hα composite, HEALPix Nside 1024, Galactic, in rayleighs. Also reads other Galactic
    HEALPix maps the same way (the SFD reddening map for the dust job)."""

    def __init__(self, path: Path):
        self.map = hp.read_map(str(path), nest=True)
        self.nside = hp.get_nside(self.map)

    def sample(self, ra_deg, dec_deg) -> np.ndarray:
        c = SkyCoord(ra=np.asarray(ra_deg) * u.deg, dec=np.asarray(dec_deg) * u.deg, frame="icrs").galactic
        p = hp.ang2pix(self.nside, c.l.deg, c.b.deg, nest=True, lonlat=True)
        v = self.map[p].astype(np.float32)
        v[v <= hp.UNSEEN + 1] = np.nan
        return v
