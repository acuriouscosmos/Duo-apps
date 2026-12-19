"""Season fixture (audit F2): nightly dark hours above a flat 30-degree horizon, astropy reference.
Usage: python -I season_fixture.py 41.81 -71.37 apps/TargetPlanner/PlannerCore/Tests/PlannerCoreTests/Fixtures/astropy-season.json
Same sampling as SeasonSky: local noon of each date, 144 ten-minute steps sampled at their middles; a step is dark
when the Sun's geometric altitude is below -18; the target counts when its altitude plus Bennett refraction is above
30; the Moon is up when its topocentric altitude plus the same refraction is above 0."""
import json, sys
from datetime import datetime, timedelta
from zoneinfo import ZoneInfo
import numpy as np
from astropy.utils import iers
iers.conf.auto_download = False
from astropy.time import Time
from astropy.coordinates import EarthLocation, AltAz, SkyCoord, get_body, get_sun
import astropy.units as u

lat, lon, elev = float(sys.argv[1]), float(sys.argv[2]), 15.0
tz = ZoneInfo("America/New_York")
first = datetime(2026, 12, 20, 12, 0, tzinfo=tz)
nights = 365
targets = {"Sh2-240": (85.250833, 28.103889), "M31": (10.684792, 41.269056), "NGC6888": (303.027292, 38.354944),
           "M42": (83.818667, -5.389667), "NGC2276": (111.809833, 85.754556)}
loc = EarthLocation(lat=lat * u.deg, lon=lon * u.deg, height=elev * u.m)

def bennett(h):
    h = np.asarray(h)
    r = 1.02 / np.tan(np.radians(h + 10.3 / (h + 5.11))) / 60
    return np.where(h > -1, r, 0.0)

noons = [datetime.combine((first + timedelta(days=k)).date(), datetime.min.time(), tz).replace(hour=12) for k in range(nights)]
stamps = np.array([[n.timestamp() + (i + 0.5) * 600 for i in range(144)] for n in noons])
t = Time(stamps.ravel(), format="unix")
frame = AltAz(obstime=t, location=loc, pressure=0)
sun = get_sun(t).transform_to(frame).alt.deg.reshape(stamps.shape)
moon = get_body("moon", t, loc).transform_to(frame).alt.deg
moon = (moon + bennett(moon)).reshape(stamps.shape)
dark = sun < -18
out = {"source": "astropy 8.0.3, tools/season/season_fixture.py; pressure=0, Bennett refraction added",
       "observer": {"latitude": lat, "longitude": lon, "elevation": elev}, "timeZone": "America/New_York",
       "horizon": 30, "firstNightNoonUnix": noons[0].timestamp(), "nights": nights,
       "darkHours": (dark.sum(axis=1) / 6).round(3).tolist(), "targets": {}}
for name, (ra, dec) in targets.items():
    alt = SkyCoord(ra * u.deg, dec * u.deg).transform_to(frame).alt.deg.reshape(stamps.shape)
    up = dark & (alt + bennett(alt) > 30)
    out["targets"][name] = {"ra": ra, "dec": dec, "upHours": (up.sum(axis=1) / 6).round(3).tolist(),
                            "moonlessHours": ((up & (moon <= 0)).sum(axis=1) / 6).round(3).tolist()}
json.dump(out, open(sys.argv[3], "w"), separators=(",", ":"))
for name, d in out["targets"].items():
    ups = d["upHours"]
    end = next((k for k in range(1, nights) if ups[k] < 2), None)
    print(name, ups[0], "end", end, noons[end].date() if end else None)
