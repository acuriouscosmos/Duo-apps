"""Reference values for the sky map's Swift maths (PlannerCore Sky/, Phase B), from astropy and astropy-healpix.

Writes apps/TargetPlanner/PlannerCore/Tests/PlannerCoreTests/Fixtures/sky/:
  healpix.json  pixel of a point, pixel centres, corners and a 3 x 3 mesh at orders 0, 3, 6, 15 (NESTED)
  tiles.json    sky point -> HiPS tile, nested (x, y), and the tile array (row, col) in the survey FITS
                orientation and in the pack / survey PNG orientation (tools/skymap/out/encoding.json)
  tangent.json  gnomonic project/deproject and camera frame corners at declinations 0, 60, 85 and -30
  frames.json   galactic -> J2000 and J2000 -> mean equinox of date (FK5, as Meeus), as matrices and points
  curve.json    the pack curve (tilecodec.py): rayleighs -> code and code -> rayleighs per line
  pack-sample.sqlite  two tiles of the published base pack with its meta table (only with --pack base.sqlite)
Runs in the cloud sandbox (pip install numpy astropy astropy-healpix). Commit the output before the Swift code
that has to match it.
"""
from __future__ import annotations

import json
import logging
import sys
from pathlib import Path

import numpy as np
import warnings

warnings.filterwarnings("ignore", module="erfa")

HERE = Path(__file__).resolve().parent
REPO = HERE.parents[1]
OUT = REPO / "apps" / "TargetPlanner" / "PlannerCore" / "Tests" / "PlannerCoreTests" / "Fixtures" / "sky"
log = logging.getLogger("fixtures")
RNG = np.random.default_rng(20261218)
FACE_LAT = float(np.degrees(np.arcsin(2.0 / 3.0)))


def r(x, nd=9):
    return [round(float(v), nd) for v in np.atleast_1d(x)]


def sky_points(n: int) -> tuple[np.ndarray, np.ndarray]:
    """Poles, points just either side of face edges and corners, then uniform random points."""
    # Points exactly on a face edge are ties that implementations break differently, so edges are approached
    # from both sides at 1e-7 degrees instead.
    pts = [(0, 90), (0, -90), (123.4, 89.999), (301.2, -89.999), (1e-7, 1e-7), (360 - 1e-7, -1e-7)]
    for lon in range(0, 360, 45):
        for lat in (FACE_LAT + 1e-7, FACE_LAT - 1e-7, -FACE_LAT + 1e-7, -FACE_LAT - 1e-7):
            pts.append((lon + 1e-7, lat))
        pts += [(lon + 1e-7, 1e-7), (lon - 1e-7 if lon else 360 - 1e-7, -1e-7)]
    k = n - len(pts)
    lon = RNG.uniform(0, 360, k)
    lat = np.degrees(np.arcsin(RNG.uniform(-1, 1, k)))
    pts += list(zip(lon, lat))
    a = np.array(pts, float)
    return a[:, 0] % 360.0, a[:, 1]


def healpix_fixture() -> dict:
    from astropy_healpix.core import healpix_to_lonlat, lonlat_to_healpix
    import astropy.units as u
    lon, lat = sky_points(500)
    out = {"note": "NESTED scheme. dx, dy in 0..1 are fractions across the pixel along nested x (even bits of the "
                   "sub-index) and y (odd bits); (0.5, 0.5) is the centre; (0,0), (1,0), (1,1), (0,1) are the corners. "
                   "Checked: the point at (0.75, 0.25) lies in child 4p+1, at (0.25, 0.75) in child 4p+2. "
                   "Angles in degrees; lon = right ascension 0..360.",
           "source": "astropy-healpix", "points": [[round(float(a), 10), round(float(b), 10)] for a, b in zip(lon, lat)],
           "orders": {}}
    corners = [(0, 0), (1, 0), (1, 1), (0, 1)]
    mesh = [(x, y) for y in (0, 0.5, 1) for x in (0, 0.5, 1)]
    for order in (0, 3, 6, 15):
        nside = 1 << order
        pix = lonlat_to_healpix(lon * u.deg, lat * u.deg, nside, order="nested").astype(np.int64)
        entry = {"nside": nside, "pixel_of_point": [int(p) for p in pix], "pixels": []}
        chosen = sorted(set(pix[:120].tolist()))
        for p in chosen:
            c_lon, c_lat = healpix_to_lonlat(p, nside, dx=0.5, dy=0.5, order="nested")
            rec = {"pixel": int(p), "centre": [round(c_lon.to_value(u.deg) % 360, 10), round(c_lat.to_value(u.deg), 10)],
                   "corners": [], "parent": int(p >> 2) if order else None, "children": [int(4 * p + k) for k in range(4)]}
            for dx, dy in corners:
                a, b = healpix_to_lonlat(p, nside, dx=dx, dy=dy, order="nested")
                rec["corners"].append([round(a.to_value(u.deg) % 360, 10), round(b.to_value(u.deg), 10)])
            if len(entry["pixels"]) < 40:
                rec["mesh"] = []
                for dx, dy in mesh:
                    a, b = healpix_to_lonlat(p, nside, dx=dx, dy=dy, order="nested")
                    rec["mesh"].append([dx, dy, round(a.to_value(u.deg) % 360, 10), round(b.to_value(u.deg), 10)])
            entry["pixels"].append(rec)
        out["orders"][str(order)] = entry
    return out


def tiles_fixture() -> dict:
    sys.path.insert(0, str(REPO / "tools" / "skydata"))
    from astropy_healpix.core import lonlat_to_healpix
    import astropy.units as u
    from hips import deinterleave, tile_rc, INNER_MASK
    fits_o = json.loads((REPO / "tools" / "skydata" / "out" / "orientation.json").read_text())
    fits_o = (fits_o["swap"], fits_o["flip_x"], fits_o["flip_y"])
    enc = REPO / "tools" / "skymap" / "out" / "encoding.json"
    pack_o = tuple(json.loads(enc.read_text())["tile_orientation"]) if enc.exists() else None
    lon = RNG.uniform(0, 360, 200)
    lat = np.degrees(np.arcsin(RNG.uniform(-0.3, 1, 200)))
    out = {"note": "HiPS tiles are 512 x 512: the pixel at tile order k is the NESTED pixel at order k + 9; tile = "
                   "pixel >> 18, sub-index = pixel & 0x3FFFF, x = its even bits, y = its odd bits. (row, col) index "
                   "the tile array (row 0 = first row stored) after the orientation (swap axes, flip columns, flip "
                   "rows) is applied as in tools/skydata/hips.py tile_rc.",
           "fits_orientation": list(fits_o), "pack_orientation": list(pack_o) if pack_o else None, "cases": []}
    for order in (3, 5, 6):
        nside = 1 << (order + 9)
        pix = lonlat_to_healpix(lon * u.deg, lat * u.deg, nside, order="nested").astype(np.int64)
        inner = pix & INNER_MASK
        x, y = deinterleave(inner)
        fr, fc = tile_rc(inner, fits_o)
        pr, pc = tile_rc(inner, pack_o) if pack_o else (inner * 0, inner * 0)
        for i in range(len(lon)):
            out["cases"].append({"ra": round(float(lon[i]), 10), "dec": round(float(lat[i]), 10), "order": order,
                                 "tile": int(pix[i] >> 18), "x": int(x[i]), "y": int(y[i]),
                                 "fits_rc": [int(fr[i]), int(fc[i])],
                                 "pack_rc": [int(pr[i]), int(pc[i])] if pack_o else None})
    return out


def tan_wcs(ra0: float, dec0: float):
    from astropy.wcs import WCS
    w = WCS(naxis=2)
    w.wcs.ctype = ["RA---TAN", "DEC--TAN"]
    w.wcs.crval = [ra0, dec0]
    w.wcs.crpix = [1, 1]        # FITS pixels are 1-based; all_pix2world(..., 0) passes 0-based ones
    w.wcs.cd = [[1.0, 0.0], [0.0, 1.0]]     # pixel (p1, p2) = standard coordinates (xi east, eta north) in degrees
    return w


def tangent_fixture() -> dict:
    out = {"note": "Gnomonic (TAN) about a centre, from astropy.wcs. xi east, eta north, degrees. Frame corners: "
                   "long side along (sin a, cos a) and short side along (cos a, -sin a) in (xi, eta), a = angle "
                   "east of north as in PlannerCore Mosaic.axes; corners in the order (+long/2, +short/2), "
                   "(+long/2, -short/2), (-long/2, -short/2), (-long/2, +short/2).",
           "source": "astropy.wcs", "projection": [], "frames": []}
    rigs = {"FRA400 + 2600MC": (4.80, 3.21), "RC6 + 2600MC": (1.44, 0.96)}
    for dec0 in (0.0, 60.0, 85.0, -30.0):
        for ra0 in (10.0, 315.0):
            w = tan_wcs(ra0, dec0)
            xi = RNG.uniform(-6, 6, 12)
            eta = RNG.uniform(-6, 6, 12)
            ra, dec = w.all_pix2world(xi, eta, 0)
            out["projection"].append({"centre": [ra0, dec0], "xi_eta": [[round(a, 10), round(b, 10)] for a, b in zip(xi, eta)],
                                      "ra_dec": [[round(float(a) % 360, 10), round(float(b), 10)] for a, b in zip(ra, dec)]})
            for rig, (lw, sw) in rigs.items():
                for ang in (0.0, 37.0, 90.0, 145.0):
                    a = np.radians(ang)
                    ax = np.array([np.sin(a), np.cos(a)])
                    ay = np.array([np.cos(a), -np.sin(a)])
                    cs = [(+1, +1), (+1, -1), (-1, -1), (-1, +1)]
                    pts = np.array([sx * lw / 2 * ax + sy * sw / 2 * ay for sx, sy in cs])
                    ra, dec = w.all_pix2world(pts[:, 0], pts[:, 1], 0)
                    out["frames"].append({"centre": [ra0, dec0], "rig": rig, "long": lw, "short": sw, "angle": ang,
                                          "corners": [[round(float(p) % 360, 10), round(float(q), 10)] for p, q in zip(ra, dec)]})
    return out


def frames_fixture() -> dict:
    from astropy.coordinates import FK5, SkyCoord
    from astropy.time import Time
    import astropy.units as u

    def matrix(make_src, frame) -> list[list[float]]:
        cols = []
        for v in np.eye(3):
            lon, lat = np.degrees(np.arctan2(v[1], v[0])), np.degrees(np.arcsin(v[2]))
            c = make_src(lon, lat).transform_to(frame)
            cols.append(c.cartesian.xyz.value)
        return [[round(float(x), 12) for x in row] for row in np.array(cols).T]

    out = {"note": "Matrices act on unit column vectors (x toward lon 0, z toward the pole). Galactic is astropy's "
                   "Galactic frame; J2000 is FK5 equinox J2000. Of-date is FK5 with the equinox of that date (mean "
                   "equator and equinox, precession only, as Meeus 21 and PlannerCore Precession).",
           "source": "astropy", "galactic_to_j2000": None, "galactic_points": [], "precession": []}
    j2000 = FK5(equinox="J2000")
    out["galactic_to_j2000"] = matrix(lambda l, b: SkyCoord(l=l * u.deg, b=b * u.deg, frame="galactic"), j2000)
    lb = [(0, 0), (90, 0), (180, 0), (270, 0), (0, 90), (80.0, -2.0), (120.5, 10.0), (200.0, -45.0), (33.3, 60.0)]
    for l, b in lb:
        c = SkyCoord(l=l * u.deg, b=b * u.deg, frame="galactic").transform_to(j2000)
        out["galactic_points"].append({"l": l, "b": b, "ra": round(c.ra.deg, 10), "dec": round(c.dec.deg, 10)})
    pts = [(0, 0), (90, 45), (180, -30), (270, 80), (314.7, 44.3), (83.8, -5.4), (10.68, 41.27), (37.95, 89.26)]
    for when in ("2026-01-01T00:00:00", "2026-12-18T04:00:00", "2035-06-01T00:00:00"):
        t = Time(when, scale="utc")
        frame = FK5(equinox=t)
        entry = {"utc": when, "j2000_to_date": matrix(lambda a, d: SkyCoord(ra=a * u.deg, dec=d * u.deg, frame=j2000), frame),
                 "points": []}
        for ra, dec in pts:
            c = SkyCoord(ra=ra * u.deg, dec=dec * u.deg, frame=j2000).transform_to(frame)
            entry["points"].append({"ra": ra, "dec": dec, "ra_date": round(c.ra.deg, 10), "dec_date": round(c.dec.deg, 10)})
        out["precession"].append(entry)
    return out


def curve_fixture() -> dict:
    sys.path.insert(0, str(HERE))
    import tilecodec as tc
    r = [-2.0, -0.5, 0.0, 0.1, 0.5, 1.0, 2.0, 3.7, 10.0, 25.0, 60.0, 150.0, 400.0, 1200.0, 5000.0, 9000.0]
    out = {"note": "tools/skymap/tilecodec.py encode_line / decode_line", "curve": tc.curve_dict(), "encode": [], "decode": []}
    for line in tc.LINES:
        codes = tc.encode_line(np.array(r), line)
        out["encode"] += [{"line": line, "rayleighs": a, "code": int(c)} for a, c in zip(r, codes)]
        cs = np.array([1, 2, 15, 16, 17, 40, 100, 200, 254, 255])
        out["decode"] += [{"line": line, "code": int(c), "rayleighs": round(float(v), 9)}
                          for c, v in zip(cs, tc.decode_line(cs, line))]
    return out


def sample_pack(base: Path):
    """Two tiles of the published base pack (order 0 pixel 4, order 2 pixel 100) with its meta table."""
    import sqlite3
    dst = OUT / "pack-sample.sqlite"
    dst.unlink(missing_ok=True)
    src = sqlite3.connect(base)
    db = sqlite3.connect(dst)
    for (sql,) in src.execute("SELECT sql FROM sqlite_master WHERE type = 'table'"):
        db.execute(sql)
    db.executemany("INSERT INTO meta VALUES (?, ?)", src.execute("SELECT key, value FROM meta"))
    db.executemany("INSERT INTO tiles VALUES (?, ?, ?)",
                   src.execute("SELECT ord, ipix, data FROM tiles WHERE (ord, ipix) IN ((0, 4), (2, 100))"))
    db.commit()
    db.execute("VACUUM")
    db.close()
    log.info("%s: %d bytes", dst.name, dst.stat().st_size)


def main():
    logging.basicConfig(level=logging.INFO, format="%(levelname)s %(message)s")
    OUT.mkdir(parents=True, exist_ok=True)
    if "--pack" in sys.argv:
        sample_pack(Path(sys.argv[sys.argv.index("--pack") + 1]))
    for name, fn in (("healpix.json", healpix_fixture), ("tiles.json", tiles_fixture),
                     ("tangent.json", tangent_fixture), ("frames.json", frames_fixture),
                     ("curve.json", curve_fixture)):
        doc = fn()
        (OUT / name).write_text(json.dumps(doc, separators=(",", ":")))
        log.info("%s: %d bytes", name, (OUT / name).stat().st_size)


if __name__ == "__main__":
    main()
