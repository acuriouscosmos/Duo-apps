"""Dust survey probe (sky map Phase E follow-up, temporary; Jake on build 160.1).

Lists CDS HiPS that could replace or sharpen the Planck dust layer, then fetches one tile per survey at about the
order the map would use for a 2.5 degree and a 13 degree field over the Polaris Flare and Taurus, and prints each as
a small JPEG in base64 ("SHOT <name> <line>") plus its brightness percentiles.
"""
import base64
import io
import json
import urllib.request

import healpy as hp
import numpy as np
from astropy.coordinates import SkyCoord
import astropy.units as u
from PIL import Image

UA = {"User-Agent": "TargetPlanner-sky-data (personal iPhone app build; github.com/acuriouscosmos/Duo-apps)"}
MOC = "https://alasky.cds.unistra.fr/MocServer/query"
PATTERNS = ["*AKARI*", "*IRIS*", "*IRAS*", "*WISE*W3*", "*WISE*W4*", "*PLANCK*HFI*", "*Planck*Dust*", "*SFD*",
            "*unWISE*", "*Herschel*"]
FIELDS = "ID,obs_title,hips_service_url,hips_frame,hips_order,hips_tile_width,hips_tile_format,moc_sky_fraction,em_min,em_max,obs_regime"
SPOTS = {"polaris": (30.0, 86.0), "taurus": (66.0, 26.5), "cassiopeia": (14.3, 60.9)}


def get(url, timeout=60):
    req = urllib.request.Request(url, headers=UA)
    with urllib.request.urlopen(req, timeout=timeout) as r:
        return r.read()


def records():
    out = {}
    for p in PATTERNS:
        url = f"{MOC}?ID={urllib.parse.quote(p)}&fmt=json&fields={FIELDS}&dataproduct_type=image"
        try:
            for rec in json.loads(get(url)):
                out[rec["ID"]] = rec
        except Exception as e:  # noqa: BLE001
            print("query failed", p, e)
    return out


def tile(rec, ra, dec, order):
    frame = rec.get("hips_frame", "equatorial")
    c = SkyCoord(ra * u.deg, dec * u.deg)
    if frame.startswith("gal"):
        lon, lat = c.galactic.l.deg, c.galactic.b.deg
    else:
        lon, lat = ra, dec
    order = min(order, int(rec.get("hips_order", 3)))
    npix = hp.ang2pix(2 ** order, lon, lat, nest=True, lonlat=True)
    fmts = rec.get("hips_tile_format", "jpeg").split()
    ext = "jpg" if "jpeg" in fmts else "png" if "png" in fmts else None
    if ext is None:
        return None, order
    url = rec["hips_service_url"].split()[0].rstrip("/")
    data = get(f"{url}/Norder{order}/Dir{(npix // 10000) * 10000}/Npix{npix}.{ext}")
    return Image.open(io.BytesIO(data)).convert("RGB"), order


def shot(name, img):
    img = img.copy()
    img.thumbnail((384, 384))
    buf = io.BytesIO()
    img.save(buf, "JPEG", quality=85)
    b = base64.b64encode(buf.getvalue()).decode()
    for i in range(0, len(b), 120):
        print(f"SHOT {name}.jpg {b[i:i + 120]}")


def main():
    recs = records()
    print(f"{len(recs)} candidate surveys")
    for rid, r in sorted(recs.items()):
        print("|", rid, "|", r.get("obs_title"), "|", r.get("hips_frame"), "| order", r.get("hips_order"),
              "| width", r.get("hips_tile_width"), "|", r.get("hips_tile_format"), "| sky", r.get("moc_sky_fraction"),
              "|", r.get("hips_service_url", "").split()[0])
    wanted = [rid for rid in recs if any(k in rid.upper() for k in ("AKARI", "IRIS", "W3", "W4", "HFI", "SFD"))]
    for rid in sorted(wanted):
        r = recs[rid]
        width = int(r.get("hips_tile_width", 512))
        for spot, (ra, dec) in SPOTS.items():
            for field in (2.5, 13):
                # Order where a tile spans about the field (tile = width pixels at order + log2(width)).
                order = max(0, int(round(np.log2(58.6 / field))))
                try:
                    img, o = tile(r, ra, dec, order)
                except Exception as e:  # noqa: BLE001
                    print("tile failed", rid, spot, field, e)
                    continue
                if img is None:
                    print("no jpeg/png", rid)
                    break
                a = np.asarray(img.convert("L"), dtype=float)
                pct = np.percentile(a, [1, 10, 50, 90, 99]).round(1).tolist()
                name = f"{rid.replace('/', '_')}-{spot}-{field}-o{o}"
                print("TILE", name, img.size, "percentiles", pct)
                shot(name, img)


if __name__ == "__main__":
    import urllib.parse  # noqa: F401
    main()
