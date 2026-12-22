"""Check only: sample cutouts for the thumbnails plan. One JSON row per request in requests.jsonl."""
import json
import random
import sqlite3
import time
import urllib.parse
import urllib.request
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

import healpy as hp

HERE = Path(__file__).parent
IMAGES = HERE / "images"
CATALOG = HERE.parents[2] / "apps/TargetPlanner/Resources/targets.sqlite"
HOST = "https://alasky.cds.unistra.fr"
UA = {"User-Agent": "TargetPlanner-SkyMap/1.0"}
DSS, PS1 = "CDS/P/DSS2/color", "CDS/P/PanSTARRS/DR1/color-z-zg-g"
SHOWCASE = ["NGC2237", "M42", "NGC1499", "IC434", "NGC7000", "NGC6960", "IC1396", "IC1805", "NGC7822", "IC443", "Sh2-240",
            "NGC6888", "Sh2-129", "NGC281", "M31", "M33", "M51", "M81", "M101", "NGC891", "NGC4565", "M45", "NGC7023", "NGC1909",
            "LDN1622", "LDN1251", "B33", "M27", "M57", "NGC7293", "NGC6543", "M13", "NGC869", "M37", "NGC7635", "Sh2-132"]


def side(maj):
    """Field of a square thumbnail in arcminutes: the target with a margin, never under 5'."""
    return max(5.0, 1.4 * maj)


def get(url):
    t0 = time.time()
    try:
        with urllib.request.urlopen(urllib.request.Request(url, headers=UA), timeout=60) as r:
            return r.read(), time.time() - t0, r.status
    except Exception as e:
        return b"", time.time() - t0, str(e)[:80]


def cutout(hips, ra, dec, fov_arcmin, w, h):
    q = dict(hips=hips, ra=ra, dec=dec, fov=fov_arcmin / 60, width=w, height=h, projection="TAN", format="jpg")
    return f"{HOST}/hips-image-services/hips2fits?" + urllib.parse.urlencode(q)


def main():
    IMAGES.mkdir(exist_ok=True)
    db = sqlite3.connect(CATALOG)
    rows = db.execute("select id,kind,ra_deg,dec_deg,maj_arcmin from target where dec_deg>-35").fetchall()
    by_id = {r[0]: r for r in rows}
    missing = [s for s in SHOWCASE if s not in by_id]
    print("not in catalog by id:", missing)
    rng = random.Random(22)
    sample = {}
    for kind in sorted({r[1] for r in rows}):
        pool = [r for r in rows if r[1] == kind and r[4] >= 2.3]
        for r in rng.sample(pool, min(30, len(pool))):
            sample[r[0]] = "listed"
    for r in rng.sample([r for r in rows if r[4] < 2.3], 60):
        sample[r[0]] = "small"
    for s in SHOWCASE:
        if s in by_id:
            sample[s] = "showcase"

    jobs = []
    for tid, group in sample.items():
        _, kind, ra, dec, maj = by_id[tid]
        meta = dict(id=tid, kind=kind, ra=ra, dec=dec, maj=maj, group=group, field=side(maj))
        safe = tid.replace("/", "_").replace("+", "p")
        jobs.append((dict(meta, what="dss384"), cutout(DSS, ra, dec, side(maj), 384, 384), f"{safe}-dss.jpg"))
        jobs.append((dict(meta, what="dss192"), cutout(DSS, ra, dec, side(maj), 192, 192), None))
        if group == "showcase":
            jobs.append((dict(meta, what="ps384"), cutout(PS1, ra, dec, side(maj), 384, 384), f"{safe}-ps1.jpg"))
            wide = side(maj) * 1080 / 540
            jobs.append((dict(meta, what="header"), cutout(DSS, ra, dec, wide, 1080, 540), f"{safe}-header.jpg"))
            # The same thumbnail from the map's own tiles: the order whose pixels match 192 across the field.
            want = side(maj) / 192
            order = min(9, max(1, next((o for o in range(1, 10) if hp.nside2resol(1 << (o + 9), arcmin=True) <= want), 9)))
            vec = hp.ang2vec(ra, dec, lonlat=True)
            radius = min(3.1, side(maj) / 60 * 0.7071 * 3.14159265 / 180)
            for p in hp.query_disc(1 << order, vec, radius, inclusive=True, nest=True):
                jobs.append((dict(meta, what="tile", order=order),
                             f"{HOST}/DSS/DSSColor/Norder{order}/Dir{p // 10000 * 10000}/Npix{p}.jpg", None))

    def run(job):
        meta, url, name = job
        data, seconds, status = get(url)
        if status != 200:
            data, seconds, status = get(url.replace("alasky.", "alaskybis."))
        if name and data:
            (IMAGES / name).write_bytes(data)
        return dict(meta, bytes=len(data), seconds=round(seconds, 2), status=status)

    t0 = time.time()
    with ThreadPoolExecutor(4) as pool:
        out = list(pool.map(run, jobs))
    (HERE / "requests.jsonl").write_text("".join(json.dumps(r) + "\n" for r in out))
    print(len(jobs), "requests in", round(time.time() - t0), "s; failed:", sum(r["status"] != 200 for r in out))


if __name__ == "__main__":
    main()
