"""Bundled constellation lines and boundaries for the sky map, from d3-celestial (Olaf Frohn, BSD 3-Clause).

Writes apps/TargetPlanner/Resources/Sky/sky-constellation-lines.json and sky-constellation-bounds.json:
  {"source": ..., "licence": ..., "constellations": {"And": [[[ra, dec], ...], ...], ...}}
Right ascension in J2000 degrees 0..360 (d3-celestial stores it as longitude -180..180); declination in degrees.
Lines are polylines; each boundary is one closed ring (first point repeated at the end). Runs in the sandbox:
    curl -sSLO https://raw.githubusercontent.com/ofrohn/d3-celestial/master/data/constellations.lines.json
    curl -sSLO https://raw.githubusercontent.com/ofrohn/d3-celestial/master/data/constellations.bounds.json
    python tools/skymap/constellations.py constellations.lines.json constellations.bounds.json
"""
from __future__ import annotations

import argparse
import json
import logging
from pathlib import Path

log = logging.getLogger("constellations")
OUT = Path(__file__).resolve().parents[2] / "apps" / "TargetPlanner" / "Resources" / "Sky"
SOURCE = "d3-celestial by Olaf Frohn, https://github.com/ofrohn/d3-celestial (data/{name})"
LICENCE = "BSD 3-Clause, Copyright (c) 2015, Olaf Frohn"


def ra(lon: float) -> float:
    return round(lon % 360.0, 4)


def convert(path: Path, kind: str) -> dict:
    fc = json.loads(path.read_text())
    out = {}
    for feat in fc["features"]:
        g = feat["geometry"]
        if g["type"] == "MultiLineString":
            parts = g["coordinates"]
        elif g["type"] == "Polygon":
            parts = g["coordinates"]
        elif g["type"] == "MultiPolygon":
            parts = [ring for poly in g["coordinates"] for ring in poly]
        else:
            raise ValueError(g["type"])
        out[feat["id"]] = [[[ra(p[0]), round(p[1], 4)] for p in part] for part in parts]
    log.info("%s: %d constellations, %d %s", path.name, len(out), sum(len(v) for v in out.values()), kind)
    return out


def main():
    logging.basicConfig(level=logging.INFO, format="%(levelname)s %(message)s")
    ap = argparse.ArgumentParser()
    ap.add_argument("lines", type=Path)
    ap.add_argument("bounds", type=Path)
    a = ap.parse_args()
    OUT.mkdir(parents=True, exist_ok=True)
    for src, name, kind in ((a.lines, "sky-constellation-lines.json", "polylines"),
                            (a.bounds, "sky-constellation-bounds.json", "rings")):
        doc = {"source": SOURCE.format(name=src.name), "licence": LICENCE, "frame": "J2000, degrees",
               "constellations": convert(src, kind)}
        (OUT / name).write_text(json.dumps(doc, separators=(",", ":")))
        log.info("-> %s (%d bytes)", OUT / name, (OUT / name).stat().st_size)


if __name__ == "__main__":
    main()
