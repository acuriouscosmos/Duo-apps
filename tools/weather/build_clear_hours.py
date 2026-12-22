#!/usr/bin/env python3
"""Hourly clear or cloudy record for the app's likely finish ranges (weather-aware runs, Phase B).

Source: NOAA Global Historical Climatology Network hourly (GHCNh), public bucket noaa-ghcnh-pds, one parquet file per
station and year. An hour is clear when Providence reports 2 oktas or less, unless Boston and Hartford both report 4 or
more (an airport's ceilometer misses high cloud; two neighbours seeing half the sky covered say it was there). Fully
automated stations never report cloud above 12,000 feet and must not be used here.

Output: magic "CLR1", the length of a JSON header (4 bytes, little endian), the header, then two bit rows, lowest bit
first: hours with a Providence report, and clear hours. Bit i is the hour `start` + i, in UTC; a report counts for
the full hour nearest to it.

    pip install pandas pyarrow
    python3 build_clear_hours.py --cache /tmp/ghcnh --out ../../apps/TargetPlanner/Resources/Weather/clear-hours.bin
"""
import argparse
import datetime as dt
import json
import logging
import struct
import urllib.request
from pathlib import Path

import numpy as np
import pandas as pd

URL = "https://noaa-ghcnh-pds.s3.amazonaws.com/hourly/access/by-year/{year}/parquet/GHCNh_{station}_{year}.parquet"
HOME, NEIGHBOURS = "USW00014765", ["USW00014739", "USW00014740"]     # Providence; Boston, Hartford
CLEAR_OKTAS, CLOUDY_OKTAS = 2, 4
LAYERS = [f"sky_cover_summation_{i}" for i in range(1, 5)]
log = logging.getLogger("clear-hours")


def fetch(station: str, year: int, cache: Path) -> Path:
    path = cache / f"GHCNh_{station}_{year}.parquet"
    if not path.exists() or path.stat().st_size == 0:
        log.info("download %s %d", station, year)
        path.write_bytes(urllib.request.urlopen(URL.format(year=year, station=station), timeout=120).read())
    return path


def oktas(station: str, years: range, hours: pd.DatetimeIndex, cache: Path) -> pd.Series:
    """Total sky cover at each full hour (the highest layer's running total), from the nearest report within 30 minutes."""
    d = pd.concat([pd.read_parquet(fetch(station, y, cache), columns=["DATE", *LAYERS]) for y in years])
    cover = pd.concat([pd.to_numeric(d[c].str.extract(r":(\d\d)")[0]) for c in LAYERS], axis=1).max(axis=1)
    r = pd.DataFrame({"t": pd.to_datetime(d["DATE"]), "oktas": cover}).dropna()
    r["hour"] = r["t"].dt.round("h")
    r["off"] = (r["t"] - r["hour"]).abs()
    return r.sort_values(["hour", "off"], kind="stable").groupby("hour")["oktas"].first().reindex(hours)


def main() -> None:
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("--cache", type=Path, required=True)
    p.add_argument("--out", type=Path, required=True)
    p.add_argument("--first", type=int, default=2010)
    p.add_argument("--last", type=int, default=2026)
    a = p.parse_args()
    logging.basicConfig(level=logging.INFO, format="%(levelname)s %(message)s")
    a.cache.mkdir(parents=True, exist_ok=True)

    years = range(a.first, a.last + 1)
    hours = pd.date_range(f"{a.first}-01-01", f"{a.last + 1}-01-01", freq="h", inclusive="left")
    home = oktas(HOME, years, hours, a.cache)
    hours = hours[: np.flatnonzero(home.notna())[-1] + 1]          # the last year ends at its last report
    home = home.reindex(hours)
    near = [oktas(s, years, hours, a.cache) for s in NEIGHBOURS]
    known = home.notna()
    clear = (home <= CLEAR_OKTAS) & ~((near[0] >= CLOUDY_OKTAS) & (near[1] >= CLOUDY_OKTAS))
    site = pd.read_parquet(fetch(HOME, a.last, a.cache), columns=["LATITUDE", "LONGITUDE"]).iloc[0].astype(float)
    header = json.dumps({
        "source": "NOAA GHCNh hourly reports: Providence, with Boston and Hartford for high cloud",
        "start": hours[0].strftime("%Y-%m-%dT%H:%M:%SZ"), "hours": len(hours),
        "firstYear": a.first, "lastYear": a.last,
        "latitude": round(float(site.LATITUDE), 3), "longitude": round(float(site.LONGITUDE), 3),
        "built": dt.date.today().isoformat(),
    }, separators=(",", ":")).encode()
    bits = [np.packbits(x.to_numpy(bool), bitorder="little").tobytes() for x in (known, clear)]
    a.out.write_bytes(b"CLR1" + struct.pack("<I", len(header)) + header + bits[0] + bits[1])
    log.info("%s", header.decode())
    log.info("%d hours, %.1f%% known, %.1f%% clear, %d bytes", len(hours), 100 * known.mean(), 100 * clear.mean(), a.out.stat().st_size)


if __name__ == "__main__":
    main()
