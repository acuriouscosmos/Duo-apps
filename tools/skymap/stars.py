"""Bundled star file for the sky map: HYG v4.1 (CC BY-SA 4.0) to magnitude 9, sorted by magnitude.

Writes apps/TargetPlanner/Resources/Sky/sky-stars.bin (little-endian):
  header, 16 bytes: magic "TPS1", UInt32 star count, Float32 magnitude limit, UInt32 0 (reserved)
  then one 12-byte row per star, brightest first:
    Float32 right ascension (J2000 degrees), Float32 declination (J2000 degrees),
    Int16 visual magnitude x 1000, Int16 B-V colour index x 1000 (32767 = unknown)
The Sun (HYG id 0) is left out.
Also writes Resources/Sky/sky-star-names.json: HYG's proper names for stars to magnitude NAME_LIMIT (map labels),
brightest first, as {"name", "ra", "dec", "mag"} rows. Runs in the cloud sandbox; the source is on GitHub:
    curl -sSLO https://raw.githubusercontent.com/astronexus/HYG-Database/main/hyg/CURRENT/hygdata_v41.csv
    python tools/skymap/stars.py hygdata_v41.csv
"""
from __future__ import annotations

import argparse
import csv
import json
import logging
import struct
from pathlib import Path

log = logging.getLogger("stars")
OUT = Path(__file__).resolve().parents[2] / "apps" / "TargetPlanner" / "Resources" / "Sky" / "sky-stars.bin"
NAMES_OUT = OUT.with_name("sky-star-names.json")
MAG_LIMIT = 9.0
NAME_LIMIT = 3.0
UNKNOWN = 32767


def rows(path: Path):
    with path.open(newline="") as f:
        for r in csv.DictReader(f):
            if r["id"] == "0":
                continue
            try:
                mag = float(r["mag"])
                ra = float(r["ra"]) * 15.0
                dec = float(r["dec"])
            except ValueError:
                continue
            if mag > MAG_LIMIT:
                continue
            try:
                ci = int(round(float(r["ci"]) * 1000))
            except ValueError:
                ci = UNKNOWN
            yield mag, ra % 360.0, dec, ci


def names(path: Path):
    """Proper names to NAME_LIMIT, brightest first (companions such as "Castor B" are left out)."""
    out = []
    with path.open(newline="") as f:
        for r in csv.DictReader(f):
            name = r["proper"].strip()
            if r["id"] == "0" or not name or name.endswith(" B"):
                continue
            mag = float(r["mag"])
            if mag <= NAME_LIMIT:
                out.append({"name": name, "ra": round(float(r["ra"]) * 15.0 % 360.0, 4),
                            "dec": round(float(r["dec"]), 4), "mag": round(mag, 2)})
    return sorted(out, key=lambda s: s["mag"])


def main():
    logging.basicConfig(level=logging.INFO, format="%(levelname)s %(message)s")
    ap = argparse.ArgumentParser()
    ap.add_argument("hyg", type=Path)
    ap.add_argument("--out", type=Path, default=OUT)
    ap.add_argument("--names-out", type=Path, default=NAMES_OUT)
    a = ap.parse_args()
    stars = sorted(rows(a.hyg), key=lambda s: s[0])
    a.out.parent.mkdir(parents=True, exist_ok=True)
    with a.out.open("wb") as f:
        f.write(b"TPS1" + struct.pack("<IfI", len(stars), MAG_LIMIT, 0))
        for mag, ra, dec, ci in stars:
            f.write(struct.pack("<ffhh", ra, dec, int(round(mag * 1000)), max(-32768, min(UNKNOWN, ci))))
    log.info("%d stars to magnitude %.1f -> %s (%d bytes)", len(stars), MAG_LIMIT, a.out, a.out.stat().st_size)
    named = names(a.hyg)
    doc = {"source": "HYG Database v4.1 (astronexus), CC BY-SA 4.0: proper names", "frame": "J2000, degrees",
           "magnitude_limit": NAME_LIMIT, "stars": named}
    a.names_out.write_text(json.dumps(doc, separators=(",", ":"), ensure_ascii=False) + "\n")
    log.info("%d star names to magnitude %.1f -> %s", len(named), NAME_LIMIT, a.names_out)
    for m in (4, 6, 7, 8, 9):
        log.info("  to magnitude %d: %d", m, sum(1 for s in stars if s[0] <= m))


if __name__ == "__main__":
    main()
