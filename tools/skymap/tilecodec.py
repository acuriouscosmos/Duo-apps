"""Emission tile format for the TargetPlanner sky map (framework: claude.ai/artifact/QGoW2L3XF1AaTYF27zSM8B).

One tile is one greyscale 8-bit image, 512 wide and 1536 tall: hydrogen-alpha, [OIII] and [SII] stacked top
to bottom, each 512 x 512 in the same pixel orientation as the survey's own 8-bit PNG tiles. Every line is
stored on a fixed asinh curve in rayleighs:

    code = 16 + 239 * asinh(R / knee) / asinh(top / knee), rounded, clamped to 1..255; code 0 = no data

The knee is 2 R for hydrogen-alpha and 1 R for the others; top is 5000 R. Codes 1..15 hold slightly negative
values so background noise still averages to zero. The numbers travel in the pack manifest (curve_dict) and
the Swift side (PlannerCore EmissionCurve, Phase B) mirrors encode/decode exactly.
"""
from __future__ import annotations

import io
import logging

import numpy as np

log = logging.getLogger("tilecodec")

LINES = ["halpha", "oiii", "sii"]          # top to bottom in the stacked image
KNEE = {"halpha": 2.0, "oiii": 1.0, "sii": 1.0}
TOP = 5000.0
BASE = 16
SPAN = 239
WIDTH = 512


def curve_dict() -> dict:
    """The curve as written into manifest.json and the probe report."""
    return {"formula": "code = base + span * asinh(R / knee) / asinh(top / knee); clamp 1..255; 0 = no data",
            "base": BASE, "span": SPAN, "top": TOP, "knee": KNEE, "lines": LINES, "tile_width": WIDTH}


def encode_line(r: np.ndarray, line: str) -> np.ndarray:
    """Rayleighs (float, NaN = no data) to codes (uint8)."""
    k = KNEE[line]
    r = np.asarray(r, dtype=np.float64)
    finite = np.isfinite(r)
    c = BASE + SPAN * np.arcsinh(np.where(finite, r, 0.0) / k) / np.arcsinh(TOP / k)
    c = np.clip(np.rint(c), 1, 255).astype(np.uint8)
    c[~finite] = 0
    return c


def decode_line(c: np.ndarray, line: str) -> np.ndarray:
    """Codes to rayleighs; code 0 gives NaN."""
    k = KNEE[line]
    c = np.asarray(c, dtype=np.float64)
    r = k * np.sinh((c - BASE) * np.arcsinh(TOP / k) / SPAN)
    r[c == 0] = np.nan
    return r


def stack(codes: dict[str, np.ndarray | None]) -> np.ndarray:
    """Three 512 x 512 code planes (None = line missing, all code 0) into one 1536 x 512 image."""
    planes = [codes.get(n) if codes.get(n) is not None else np.zeros((WIDTH, WIDTH), np.uint8) for n in LINES]
    return np.ascontiguousarray(np.vstack(planes))


def unstack(img: np.ndarray) -> dict[str, np.ndarray]:
    return {n: img[i * WIDTH:(i + 1) * WIDTH] for i, n in enumerate(LINES)}


# Codecs. "level" means: JPEG quality 1..100, AVIF quality 0..100, JPEG XL distance (lower = better).
CODECS = {
    "png": {"ext": "png", "levels": [None]},
    "jpeg": {"ext": "jpg", "levels": [40, 45, 50, 55, 60, 70, 80, 90, 94, 97]},
    "avif": {"ext": "avif", "levels": [40, 50, 60, 70, 80, 88, 94]},
    "jxl": {"ext": "jxl", "levels": [4.0, 3.0, 2.0, 1.5, 1.0, 0.6, 0.3]},
}


def encode_image(img: np.ndarray, codec: str, level=None) -> bytes:
    import imagecodecs
    img = np.ascontiguousarray(img, dtype=np.uint8)
    if codec == "png":
        return imagecodecs.png_encode(img, level=9)
    if codec == "jpeg":
        # Plain baseline greyscale JPEG (one component, so no chroma subsampling).
        return imagecodecs.jpeg8_encode(img, level=int(level), optimize=True)
    if codec == "avif":
        kw = {"level": int(level), "speed": 6, "numthreads": 2}
        pf = getattr(getattr(imagecodecs, "AVIF", None), "PIXEL_FORMAT", None)
        if pf is not None and hasattr(pf, "YUV400"):
            kw["pixelformat"] = pf.YUV400          # monochrome AV1, no chroma planes
        return imagecodecs.avif_encode(img, **kw)
    if codec == "jxl":
        return imagecodecs.jpegxl_encode(img, distance=float(level), effort=7)
    raise ValueError(codec)


def decode_image(data: bytes, codec: str) -> np.ndarray:
    import imagecodecs
    if codec == "png":
        a = imagecodecs.png_decode(data)
    elif codec == "jpeg":
        a = imagecodecs.jpeg8_decode(data)
    elif codec == "avif":
        a = imagecodecs.avif_decode(data)
    elif codec == "jxl":
        a = imagecodecs.jpegxl_decode(data)
    else:
        raise ValueError(codec)
    a = np.asarray(a)
    if a.ndim == 3:                 # a decoder that hands back grey as RGB(A)
        a = a[..., 0]
    return a.astype(np.uint8)


def decode_png_bytes(data: bytes) -> np.ndarray:
    """A survey PNG tile (grey, grey+alpha, RGB or RGBA) as an array, alpha dropped."""
    from PIL import Image
    im = Image.open(io.BytesIO(data))
    a = np.asarray(im)
    if a.ndim == 3 and a.shape[2] in (2, 4):
        a = a[..., :-1] if a.shape[2] == 4 else a[..., 0]
    return a


# Pixel orientation. A tile array index (row, col) relates to the nested sub-index (x, y) by one of eight
# transforms (swap axes, flip columns, flip rows); hips.tile_rc applies one. These helpers compose them.

def apply_transform(a: np.ndarray, t) -> np.ndarray:
    """Re-arrange a 2-D array by (swap, flip_x, flip_y): out[row, col] = a[...] for the transform."""
    swap, fx, fy = t
    out = a.T if swap else a
    if fx:
        out = out[:, ::-1]
    if fy:
        out = out[::-1, :]
    return np.ascontiguousarray(out)


def orientation_of(index_map: np.ndarray) -> tuple[bool, bool, bool] | None:
    """Given a 512 x 512 array of nested sub-indices (as stored), find (swap, flip_x, flip_y) with
    hips.tile_rc semantics, or None if no single transform fits."""
    import sys
    from pathlib import Path
    sys.path.insert(0, str(Path(__file__).resolve().parent.parent / "skydata"))
    from hips import ORIENTATIONS, tile_rc
    inner = np.arange(WIDTH * WIDTH, dtype=np.int64)
    for t in ORIENTATIONS:
        rows, cols = tile_rc(inner, t)
        if np.array_equal(index_map[rows, cols], inner):
            return t
    return None
