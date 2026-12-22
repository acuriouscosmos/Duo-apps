"""Check only, second pass: AKARI far-infrared cutouts for the sampled dark and reflection nebulae (first pass, the
DSS2 and Pan-STARRS sample, is in this file's history; its requests are in requests.jsonl)."""
import json
import time
import urllib.parse
import urllib.request
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

HERE = Path(__file__).parent
HOST = "https://alasky.cds.unistra.fr"
UA = {"User-Agent": "TargetPlanner-SkyMap/1.0"}


def get(url):
    t0 = time.time()
    try:
        with urllib.request.urlopen(urllib.request.Request(url, headers=UA), timeout=60) as r:
            return r.read(), time.time() - t0, r.status
    except Exception as e:
        return b"", time.time() - t0, str(e)[:80]


def main():
    rows = [json.loads(line) for line in (HERE / "requests.jsonl").read_text().splitlines()]
    rows = [r for r in rows if r["what"] == "dss384" and r["kind"] in ("dark", "reflection")]

    def run(r):
        q = dict(hips="CDS/P/AKARI/FIS/Color", ra=r["ra"], dec=r["dec"], fov=r["field"] / 60, width=192, height=192,
                 projection="TAN", format="jpg")
        data, seconds, status = get(f"{HOST}/hips-image-services/hips2fits?" + urllib.parse.urlencode(q))
        if data:
            (HERE / "images" / (r["id"].replace("/", "_").replace("+", "p") + "-akari.jpg")).write_bytes(data)
        return dict(id=r["id"], bytes=len(data), seconds=round(seconds, 2), status=status)

    with ThreadPoolExecutor(4) as pool:
        out = list(pool.map(run, rows))
    print(len(out), "failed:", [r for r in out if r["status"] != 200][:5])
    for name in ("DSS/DSSColor", "AKARI-FIS/ColorLSN60"):
        data, _, status = get(f"{HOST}/{name}/properties")
        (HERE / (name.replace("/", "_") + ".txt")).write_bytes(data)


if __name__ == "__main__":
    main()
