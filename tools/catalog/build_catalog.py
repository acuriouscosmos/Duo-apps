#!/usr/bin/env python3
"""Build TargetPlanner's bundled catalog, targets.sqlite, from the pinned source tables.

Sources (tools/catalog/sources, fetched by .github/workflows/catalog-sources.yml):
  OpenNGC NGC.csv + addendum.csv (CC BY-SA 4.0, Mattia Verga), HEASARC hiiregion (Sharpless),
  lbn, ldn, refnebulae (vdB rows), plnebulae (Abell rows). HEASARC coordinates come as J2000.

Steps follow the spec's "Target catalogs" section: filter OpenNGC types, cross-match within
max(2', 0.25 x the smaller size), primary designation Messier > NGC/IC > Sh2 > vdB > Abell > LBN > LDN,
fill sizes, assign emission intensity, write SQLite. Prints a row-count report.

Usage: python3 build_catalog.py [--out PATH] [--report PATH]   (needs astropy for constellations)
"""
from __future__ import annotations

import argparse
import csv
import logging
import math
import re
import sqlite3
from dataclasses import dataclass, field
from pathlib import Path

log = logging.getLogger("catalog")
HERE = Path(__file__).resolve().parent
SRC = HERE / "sources"
DEFAULT_OUT = HERE.parents[1] / "apps/TargetPlanner/Resources/targets.sqlite"

# OpenNGC type -> kind. DrkN is kept (dark nebulae are in scope; the addendum has B33, the Horsehead).
OPENNGC_KINDS = {
    "G": "galaxy", "GPair": "galaxy", "GTrpl": "galaxy", "GGroup": "galaxy",
    "OCl": "open_cluster", "GCl": "globular", "Cl+N": "cluster_neb", "PN": "pn",
    "HII": "emission", "EmN": "emission", "Neb": "emission", "RfN": "reflection", "SNR": "snr",
    "DrkN": "dark",
}
NEBULA_KINDS = {"emission", "reflection", "snr", "pn", "cluster_neb", "dark"}
PRIORITY = {"M": 0, "NGC": 1, "IC": 1, "Sh2": 2, "vdB": 3, "Abell": 4, "LBN": 5, "LDN": 6, "other": 7, "Green": 8, "NSNS": 9,
            "Supp": 10}

SHARPLESS_HA = {1: 40.0, 2: 120.0, 3: 300.0}
LBN_HA = {1: 800.0, 2: 300.0, 3: 120.0, 4: 50.0, 5: 20.0, 6: 8.0}
DEFAULT_HA = 60.0
GREEN_HA = 10.0       # most of Green's SNRs are radio-only; the survey measurement replaces this
RATIOS = {  # kind -> (OIII/Ha, SII/Ha)
    "emission": (0.15, 0.1), "cluster_neb": (0.15, 0.1), "snr": (1.0, 0.5), "pn": (2.0, 0.0),
}
V_BAND_NM = 88.0
PHOTONS_V0 = 1.008e4
RAYLEIGH = 1.87e-6


@dataclass
class Obj:
    name: str                     # designation, e.g. "NGC6888", "Sh2-105", "LBN203"
    family: str                   # key into PRIORITY
    kind: str
    ra: float                     # J2000 degrees
    dec: float
    maj: float | None = None      # arcmin
    minor: float | None = None
    pa: float | None = None
    vmag: float | None = None
    bmag: float | None = None
    surfbr: float | None = None   # OpenNGC SurfBr (B mag/arcsec², galaxies)
    common: list[str] = field(default_factory=list)
    aliases: list[str] = field(default_factory=list)
    constellation: str | None = None
    sh2_bright: int | None = None
    lbn_bright: int | None = None
    lbn_color: int | None = None
    ldn_opacity: int | None = None
    messier: int | None = None
    no_merge: bool = False        # curated supplementary objects: never merged by position
    own_maj: float | None = None  # the primary's size before a merged entry's extent replaced it
    size_from: str | None = None  # the merged entry whose extent was kept (audit B9), for the review table

    def sort_key(self):
        n = re.sub(r"\D", "", self.name)
        return (PRIORITY.get(self.family, 9), int(n) if n else 0)


# ---------- parsing ----------

def sexagesimal(text: str, hours: bool) -> float | None:
    text = text.strip().replace(":", " ")
    if not text:
        return None
    sign = -1.0 if text.startswith("-") else 1.0
    parts = [float(p) for p in text.lstrip("+-").split()]
    value = sum(p / 60 ** i for i, p in enumerate(parts))
    return sign * value * (15.0 if hours else 1.0)


def num(text: str | None) -> float | None:
    try:
        return float(text) if text not in (None, "") else None
    except ValueError:
        return None


def read_heasarc(path: Path) -> list[dict[str, str]]:
    rows, header = [], None
    for line in path.read_text(errors="replace").splitlines():
        if not line.startswith("|"):
            continue
        cells = [c.strip() for c in line.strip().strip("|").split("|")]
        if header is None:
            header = cells
        else:
            rows.append(dict(zip(header, cells)))
    log.info("%s: %d rows", path.name, len(rows))
    return rows


def ngc_name(raw: str) -> tuple[str, str]:
    m = re.match(r"^(NGC|IC)0*(\d+)(.*)$", raw)
    if m:
        return f"{m.group(1)}{m.group(2)}{m.group(3)}", m.group(1)
    m = re.match(r"^([A-Za-z]+)0*(\d+)$", raw)          # addendum: B033 -> B33, Mel022 -> Mel22
    return (f"{m.group(1)}{m.group(2)}" if m else raw), "other"


def normalize_alias(a: str) -> str:
    a = a.strip()
    a = re.sub(r"^SH ?2-0*(\d+)", r"Sh2-\1", a, flags=re.I)
    a = re.sub(r"^(LBN|LDN|NGC|IC|vdB|VDB|Abell|PGC|UGC|C|B|Mel|Cr|Cl) +0*(\d)", r"\1\2", a)
    return a.replace("VDB", "vdB")


def load_openngc() -> list[Obj]:
    out = []
    for fname in ("openngc-NGC.csv", "openngc-addendum.csv"):
        with open(SRC / fname, newline="", encoding="utf-8") as fh:
            for r in csv.DictReader(fh, delimiter=";"):
                typ, m = r["Type"], r["M"].strip()
                messier = int(m) if m.isdigit() else None
                if typ == "Dup" or (typ not in OPENNGC_KINDS and messier is None):
                    continue
                kind = OPENNGC_KINDS.get(typ, "open_cluster")   # a Messier star or asterism (M40)
                ra, dec = sexagesimal(r["RA"], True), sexagesimal(r["Dec"], False)
                if ra is None or dec is None:
                    continue
                name, family = ngc_name(r["Name"])
                o = Obj(name, family, kind, ra, dec, num(r["MajAx"]), num(r["MinAx"]), num(r["PosAng"]),
                        num(r["V-Mag"]), num(r["B-Mag"]), num(r["SurfBr"]), constellation=r["Const"] or None)
                o.common = [c.strip() for c in r["Common names"].split(",") if c.strip()]
                o.aliases = [normalize_alias(a) for a in r["Identifiers"].split(",") if a.strip()]
                for col, prefix in (("NGC", "NGC"), ("IC", "IC")):
                    for v in r.get(col, "").split(","):
                        digits = re.sub(r"\D", "", v)
                        if digits:
                            o.aliases.append(prefix + str(int(digits)))
                if messier:
                    o.messier = messier
                    if o.maj is None:            # M40 (a double star) has no size; the spec wants it listed
                        o.maj = o.minor = 1.0
                    o.aliases.append(o.name)
                    o.name, o.family = f"M{messier}", "M"
                out.append(o)
    log.info("OpenNGC kept: %d", len(out))
    return out


def load_sharpless() -> list[Obj]:
    out = []
    for r in read_heasarc(SRC / "heasarc-hiiregion.txt"):
        n = re.sub(r"\D", "", r["name"])
        o = Obj(f"Sh2-{int(n)}", "Sh2", "emission", sexagesimal(r["ra"], True), sexagesimal(r["dec"], False),
                maj=num(r["diameter"]))
        o.minor = o.maj
        o.sh2_bright = int(r["bright"]) if r["bright"].isdigit() else None
        out.append(o)
    return out


def load_lbn() -> list[Obj]:
    out = []
    for r in read_heasarc(SRC / "heasarc-lbn.txt"):
        n = re.sub(r"\D", "", r["name"])
        color = int(r["color"]) if r["color"].isdigit() else None
        kind = "reflection" if color in (1, 2) else "emission"
        o = Obj(f"LBN{int(n)}", "LBN", kind, sexagesimal(r["ra"], True), sexagesimal(r["dec"], False),
                maj=num(r["large_dimension"]), minor=num(r["small_dimension"]))
        o.lbn_bright = int(r["brightness"]) if r["brightness"].isdigit() else None
        o.lbn_color = color
        if r.get("alt_name"):
            o.aliases.append(normalize_alias(r["alt_name"]))
        out.append(o)
    return out


def load_ldn() -> list[Obj]:
    out = []
    for r in read_heasarc(SRC / "heasarc-ldn.txt"):
        n = re.sub(r"\D", "", r["name"])
        if not n:            # "NN" rows have no LDN number
            continue
        area = num(r["cloud_area"])
        size = 2 * math.sqrt(area / math.pi) * 60 if area else None
        o = Obj(f"LDN{int(n)}", "LDN", "dark", sexagesimal(r["ra"], True), sexagesimal(r["dec"], False),
                maj=size, minor=size)
        o.ldn_opacity = int(r["opacity"]) if r["opacity"].isdigit() else None
        for b in re.split(r"[,\s]+", r.get("barnard_ids", "")):   # space-separated, e.g. "7  10 211"
            if re.search(r"\d", b):
                o.aliases.append("B" + re.sub(r"\D", "", b))
        out.append(o)
    return out


def load_vdb() -> list[Obj]:
    out = []
    for r in read_heasarc(SRC / "heasarc-refnebulae.txt"):
        if not re.search(r"\d", r.get("vdb_name", "")):
            continue
        n = re.sub(r"\D", "", r["vdb_name"])
        o = Obj(f"vdB{int(n)}", "vdB", "reflection", sexagesimal(r["ra"], True), sexagesimal(r["dec"], False))
        for col in ("ngc_ic_names", "ced_name", "alt_names"):
            for a in re.split(r"[;,]", r.get(col, "")):
                if a.strip():
                    o.aliases.append(normalize_alias(a))
        out.append(o)
    return out


def load_abell() -> list[Obj]:
    out = []
    pat = re.compile(r"^A\s*(\d+)$")
    for r in read_heasarc(SRC / "heasarc-plnebulae.txt"):
        names = [r.get(k, "") for k in ("name", "alt_name_1", "alt_name_2", "alt_name_3", "alt_name_4")]
        hit = next((pat.match(x.strip()) for x in names if pat.match(x.strip())), None)
        if not hit:
            continue
        d = num(r.get("opt_diameter"))
        size = d / 60 if d else None
        o = Obj(f"Abell{int(hit.group(1))}", "Abell", "pn", sexagesimal(r["ra"], True), sexagesimal(r["dec"], False),
                maj=size, minor=size)
        o.aliases += [normalize_alias(x) for x in names if x.strip() and not pat.match(x.strip())]
        if r.get("pn_name"):
            o.aliases.append(r["pn_name"])
        out.append(o)
    return out


def load_green() -> list[Obj]:
    """Green's catalogue of Galactic supernova remnants, 2024 October version (310 SNRs;
    www.mrao.cam.ac.uk/surveys/snrs/snrs.data.html). Sizes are arcmin, "AxB" or one value;
    names with lowercase letters (Cygnus Loop, Crab Nebula) are common names, the rest are aliases;
    names in parentheses are uncertain identifications and are left out."""
    path = SRC / "green-2024-data.html"
    if not path.exists():
        return []
    row_re = re.compile(r"^\s*(\d+\.\d)\s+([+-]\d+\.\d)\s+(\d\d \d\d \d\d)\s+([+-]\d\d \d\d)\s+(\S+)\s+(\S+)\s+(\S+)\s+(\S+)\s*(.*)$")
    out = []
    for line in path.read_text(errors="replace").splitlines():
        m = row_re.match(re.sub(r"<[^>]+>", "", line))
        if not m:
            continue
        l, b, ra, dec, size, _type, _flux, _index, names = m.groups()
        dims = [num(x.rstrip("?")) for x in size.split("x")]
        if not dims or dims[0] is None:
            continue
        o = Obj(f"G{l}{b}", "Green", "snr", sexagesimal(ra, True), sexagesimal(dec.replace(" ", ":"), False),
                maj=max(d for d in dims if d), minor=min(d for d in dims if d))
        for n in (x.strip() for x in names.split(",")):
            if not n or n.startswith("("):
                continue
            if re.search(r"[a-z]", n):
                o.common.append(n)
            else:
                o.aliases.append(normalize_alias(n))
        if "S147" in o.aliases:
            o.common.insert(0, "Simeis 147")
        out.append(o)
    log.info("Green SNRs: %d", len(out))
    return out


def load_nsns_discoveries() -> list[Obj]:
    """Uncatalogued Hα and [OIII] regions found in the Northern Sky Narrowband Survey
    (github.com/stzie/simg.de-discoveries, new2/h.md and o.md; www.simg.de/catalog). Rows in
    parentheses are possible ionising stars, not nebulae. Bubbles (b.md) wait for the discovery phase."""
    out = []
    for fname, prefix in (("h.md", "H"), ("o.md", "O")):
        path = SRC / "nsns-discoveries" / fname
        if not path.exists():
            continue
        lines = [[c.strip() for c in line.split("|")] for line in path.read_text(errors="replace").splitlines()]
        lines = [c for c in lines if len(c) >= 8 and c[0].startswith(prefix)]
        seen: dict[str, int] = {}
        for c in lines:
            seen[c[0]] = seen.get(c[0], 0) + 1
        for cells in lines:
            name, ra, dec, maj, minor, pa = cells[0], cells[1], cells[2], num(cells[5]), num(cells[6]), num(cells[7])
            if seen[name] > 1 and "+" not in name[1:] and "-" not in name[1:]:   # same name twice (O190.7)
                b = num(cells[4])
                name = f"{name}{b:+.1f}" if b is not None else name
            if not maj:
                continue
            o = Obj(f"NSNS-{name}", "NSNS", "emission", sexagesimal(ra, True), sexagesimal(dec, False),
                    maj=maj, minor=minor or maj, pa=pa)
            comment = cells[10] if len(cells) > 10 else ""
            o.common = [f"Uncatalogued {'oxygen III' if prefix == 'O' else 'hydrogen-alpha'} region"]
            if comment:
                o.common.append(comment)
            out.append(o)
    log.info("NSNS discoveries: %d", len(out))
    return out


def load_supplement() -> list[Obj]:
    """Well-known faint targets no source catalog has (audit D7), hand-kept with sources in
    sources/supplementary-targets.csv. They are added last and never merged by position: Ou4 sits inside
    Sh2-129 and would otherwise be absorbed by it."""
    path = SRC / "supplementary-targets.csv"
    if not path.exists():
        return []
    out = []
    with path.open(newline="", encoding="utf-8") as fh:
        for r in csv.DictReader(fh):
            o = Obj(r["id"], "Supp", r["kind"], sexagesimal(r["ra"], True), sexagesimal(r["dec"], False),
                    maj=num(r["maj_arcmin"]), minor=num(r["min_arcmin"]), pa=num(r["pa_deg"]), no_merge=True)
            if r["common_name"]:
                o.common = [r["common_name"]]
            o.aliases = [normalize_alias(a) for a in r["aliases"].split(";") if a.strip()]
            out.append(o)
    log.info("Supplementary targets: %d", len(out))
    return out


def resolve_keys(rows: list[dict]) -> tuple[dict[str, int], dict[str, set[int]]]:
    """Row index by id, and by alias (an alias can name several rows)."""
    by_id = {r["id"]: i for i, r in enumerate(rows)}
    by_alias: dict[str, set[int]] = {}
    for i, r in enumerate(rows):
        for a in (r["aliases"] or "").split("|"):
            if a:
                by_alias.setdefault(a, set()).add(i)
    return by_id, by_alias


def _fold(name: str) -> str:
    return re.sub(r"\W", "", name.lower())


PLACEHOLDER_NAMES = {"Supernova remnant", "Uncatalogued hydrogen-alpha region", "Uncatalogued oxygen III region"}


def apply_names(rows: list[dict]) -> dict[str, int]:
    """Common names and missing cross-references (audit D6) from sources/common-names.csv. A key is matched
    to a row id first, then to a unique alias; unmatched or ambiguous keys are reported, never guessed."""
    path = SRC / "common-names.csv"
    counts = {"names applied": 0, "new common names": 0, "aliases added": 0, "unmatched keys": 0}
    if not path.exists():
        return counts
    by_id, by_alias = resolve_keys(rows)
    with path.open(newline="", encoding="utf-8") as fh:
        for e in csv.DictReader(fh):
            key = e["key"].strip()
            i = by_id.get(key)
            if i is None:
                hits = by_alias.get(key, set())
                if len(hits) != 1:
                    log.warning("common-names: %s %s", key, "ambiguous" if hits else "not found")
                    counts["unmatched keys"] += 1
                    continue
                i = next(iter(hits))
            r = rows[i]
            counts["names applied"] += 1
            # A type description standing in for a name ("Supernova remnant" on Green's remnants) gives way.
            names = [n for n in [r["common_name"]] + (r["other_names"] or "").split("|")
                     if n and n not in PLACEHOLDER_NAMES]
            folded = {_fold(n) for n in names}
            lead = e["common_name"].strip()
            for n in [lead] + [x.strip() for x in e["other_names"].split(";")]:
                if n and _fold(n) not in folded:
                    folded.add(_fold(n))
                    names.append(n)
                    counts["new common names"] += 1
            # The table's name leads: it is the name imagers use (IC 443 is the Jellyfish Nebula, not "Gem A").
            if lead:
                names = [lead] + [n for n in names if _fold(n) != _fold(lead)]
            r["common_name"] = names[0] if names else None
            r["other_names"] = "|".join(names[1:]) or None
            aliases = [a for a in (r["aliases"] or "").split("|") if a]
            for a in e["aliases"].split(";"):
                a = normalize_alias(a) if a.strip() else ""
                if a and a != r["id"] and a not in aliases:
                    aliases.append(a)
                    counts["aliases added"] += 1
            r["aliases"] = "|".join(aliases)
    return counts


FITS = SRC / "outline-fits.csv"   # written by tools/skydata/fit_outlines.py in .github/workflows/sky-data.yml
ELONGATED = 1.5                   # major at least this times minor: the catalog's own shape has an angle to find


def apply_fits(rows: list[dict]) -> dict[str, int]:
    """Outlines fitted to the survey's Hα (audit D1). Every fit is stored with its quality; a good fit gives
    the angle to an elongated target the catalogs left without one, so the survey measurement, framing and
    mosaics use an oriented outline. Sizes stay the catalogs' (the review table flags a factor of two)."""
    counts = {"fits read": 0, "good fits": 0, "angles from fit": 0}
    for r in rows:
        for c in FIT_COLUMNS:
            r.setdefault(c, None)
    if not FITS.exists():
        return counts
    by_id = {r["id"]: r for r in rows}
    with FITS.open() as f:
        for m in csv.DictReader(f):
            r = by_id.get(m["id"])
            if r is None:
                continue
            counts["fits read"] += 1
            r["fit_quality"] = m["quality"] or None
            r["fit_maj_arcmin"], r["fit_min_arcmin"], r["fit_pa_deg"] = _num(m["maj"]), _num(m["min"]), _num(m["pa"])
            if m["quality"] != "good":
                continue
            counts["good fits"] += 1
            if r["pa_deg"] is None and r["maj_arcmin"] >= ELONGATED * r["min_arcmin"] and r["fit_pa_deg"] is not None:
                r["pa_deg"], r["pa_source"] = round(r["fit_pa_deg"], 1), "survey fit"
                counts["angles from fit"] += 1
    return counts


# ---------- merge ----------

def sep_arcmin(a: Obj, b: Obj) -> float:
    ra1, d1, ra2, d2 = map(math.radians, (a.ra, a.dec, b.ra, b.dec))
    c = math.sin(d1) * math.sin(d2) + math.cos(d1) * math.cos(d2) * math.cos(ra1 - ra2)
    return math.degrees(math.acos(max(-1.0, min(1.0, c)))) * 60


def compatible(a: Obj, b: Obj) -> bool:
    if a.kind == "dark" or b.kind == "dark":
        return a.kind == b.kind
    return a.kind in NEBULA_KINDS and b.kind in NEBULA_KINDS


def merge(sources: list[list[Obj]]) -> list[Obj]:
    merged: list[Obj] = []
    grid: dict[int, list[int]] = {}
    names: dict[str, int] = {}                   # every name and alias already merged -> index
    by_name = 0
    for objs in sources:                         # in priority order
        for o in sorted(objs, key=Obj.sort_key):
            band = int(math.floor(o.dec))
            best, best_d = None, None
            if o.no_merge:
                grid.setdefault(band, []).append(len(merged))
                for n in [o.name] + o.aliases:
                    names.setdefault(n, len(merged))
                merged.append(o)
                continue
            # A catalog cross-reference (e.g. LBN 948's alt name NGC 2238) wins over position, since
            # a big nebula's centre differs between catalogs by more than the match radius.
            for n in [o.name] + o.aliases:
                j = names.get(n)
                if j is None or "galaxy" in (merged[j].kind, o.kind):
                    continue
                if sep_arcmin(merged[j], o) <= max(60.0, merged[j].maj or 0, o.maj or 0):
                    best, best_d = j, -1.0
                    break
            if best is not None:
                by_name += 1
                absorb(merged[best], o)
                for n in [o.name] + o.aliases:
                    names.setdefault(n, best)
                continue
            for b in (band - 1, band, band + 1):
                for i in grid.get(b, []):
                    m = merged[i]
                    if not compatible(m, o):
                        continue
                    smaller = min(x for x in (m.maj or 0, o.maj or 0)) if (m.maj and o.maj) else 0
                    radius = max(2.0, 0.25 * smaller)
                    d = sep_arcmin(m, o)
                    if d <= radius and (best_d is None or d < best_d):
                        best, best_d = i, d
            if best is None:
                best = len(merged)
                grid.setdefault(band, []).append(best)
                merged.append(o)
            else:
                absorb(merged[best], o)
            for n in [o.name] + o.aliases:
                names.setdefault(n, best)
    log.info("merged by catalog cross-reference: %d", by_name)
    return merged


def nebular(kind: str) -> bool:
    return kind in NEBULA_KINDS and kind != "dark"


def takes_extent(m: Obj, o: Obj) -> bool:
    """Audit B9: whether a merged entry's larger extent replaces the primary's. Sharpless, Green and Abell sizes
    are the nebula's own; an LBN outline often covers a whole complex (LBN 977 around NGC 1980, LBN 1077 at
    14 degrees), so it only counts within 3x the primary's own size. A planetary nebula keeps its own size when it
    sits in a cluster with nebulosity (NGC 2818)."""
    if not (nebular(m.kind) and nebular(o.kind) and o.maj):
        return False
    if m.maj is None:
        return True
    if o.maj <= m.maj or (m.kind == "pn" and o.kind != "pn"):
        return False
    own = m.own_maj if m.own_maj is not None else m.maj
    if o.family == "LBN" and o.maj > 3 * own:
        return False
    # A circle (Sharpless gives one diameter) doesn't replace an elongated outline whose long axis is within
    # 2.5x of it: the elongated entry carries the shape (California Nebula 160' x 40' against Sh2-220's 320').
    circle = not o.minor or o.minor >= o.maj
    elongated = m.minor is not None and m.maj >= 1.5 * m.minor
    return not (circle and elongated and m.maj >= o.maj / 2.5)


def absorb(m: Obj, o: Obj) -> None:
    m.aliases += [o.name] + o.aliases
    # Audit B9: for nebulae keep the largest extent among the merged entries, as one set of axes and angle
    # (IC 1396 kept its 14' cluster size although Sh2-131 is 170'; mixing one entry's major axis with
    # another's minor gave NGC 2264 11.4' x 250').
    if takes_extent(m, o):
        if m.maj is not None:
            m.size_from = o.name
            if m.own_maj is None:
                m.own_maj = m.maj
        m.maj, m.minor, m.pa = o.maj, o.minor, o.pa
    # An outline is one entry's set of axes and angle: another entry's minor axis or angle never fills a gap in
    # it (audit B9/B16: NGC 1980's 9.3' cluster got LBN 977's 180' minor axis).
    shape = ("maj", "minor", "pa") if m.maj is None else ()
    for attr in shape + ("vmag", "bmag", "sh2_bright", "lbn_bright", "lbn_color", "ldn_opacity"):
        if getattr(m, attr) is None and getattr(o, attr) is not None:
            setattr(m, attr, getattr(o, attr))
    if m.kind == "emission" and o.kind == "reflection" and o.family == "vdB" and m.family in ("NGC", "IC", "M"):
        pass  # keep the NGC type
    if not m.common and o.common:
        m.common = o.common
    # A Green SNR that lands on a nebula of about its size is that remnant (M1, IC443, Sh2-240).
    if o.family == "Green" and m.kind in ("emission", "cluster_neb") and m.maj and o.maj and 1 / 3 <= m.maj / o.maj <= 3:
        m.kind = "snr"


# ---------- derived values ----------

def ellipse_mu(mag: float, maj: float, minor: float) -> float:
    area = math.pi / 4 * (maj * 60) * (minor * 60)
    return mag + 2.5 * math.log10(area)


def finish(o: Obj) -> dict | None:
    if not o.maj or o.maj <= 0:
        return None
    minor = o.minor if o.minor and o.minor > 0 else o.maj
    maj, pa = o.maj, o.pa
    if minor > maj:   # audit B16: 13 rows had the axes inverted
        log.info("axes swapped for %s: %s x %s", o.name, maj, minor)
        maj, minor = minor, maj
        pa = (pa + 90) % 180 if pa is not None else None
    row = dict(id=o.name, kind=o.kind, ra_deg=round(o.ra, 6), dec_deg=round(o.dec, 6),
               maj_arcmin=round(maj, 3), min_arcmin=round(minor, 3), pa_deg=pa, vmag=o.vmag, bmag=o.bmag,
               sb_v=None, ha_R=None, oiii_ratio=None, sii_ratio=None, bright_class=None, confidence=None,
               constellation=o.constellation, pa_source="catalog" if pa is not None else None, continuum=0,
               size_from=o.size_from, lbn_bright=o.lbn_bright)
    if o.kind == "galaxy":
        if o.surfbr is not None:
            row["sb_v"], row["confidence"] = o.surfbr - 0.8, "catalog"
        elif o.vmag is not None or o.bmag is not None:
            mag = o.vmag if o.vmag is not None else o.bmag - 0.8
            row["sb_v"], row["confidence"] = ellipse_mu(mag, maj, minor), "derived"
    elif o.kind in ("reflection", "open_cluster", "globular"):
        mag = o.vmag if o.vmag is not None else (o.bmag - 0.5 if o.bmag is not None else None)
        if mag is not None:
            row["sb_v"], row["confidence"] = ellipse_mu(mag, maj, minor), "derived"
        elif o.kind == "reflection":
            b = o.lbn_bright or 4
            row["sb_v"], row["confidence"] = 21.5 + 0.4 * (b - 1), "default"
    elif o.kind == "dark":
        op = o.ldn_opacity or 3
        row["sb_v"], row["confidence"], row["bright_class"] = 22.5 + 0.3 * (6 - op), "default", o.ldn_opacity
    else:  # emission, cluster_neb, snr, pn
        oiii, sii = RATIOS.get(o.kind, (0.15, 0.1))
        if o.kind == "pn" and o.vmag is not None:
            area = math.pi / 4 * (o.maj * 60) * (minor * 60)
            total_r = PHOTONS_V0 * 10 ** (-0.4 * o.vmag) * V_BAND_NM / area / RAYLEIGH
            row["ha_R"], oiii, row["confidence"] = 0.3 * total_r, 0.7 / 0.3, "derived"
        elif o.kind == "pn" and o.family == "Abell":
            row["ha_R"], oiii, row["confidence"] = 30.0, 1.5, "default"
        elif o.sh2_bright in SHARPLESS_HA:
            row["ha_R"], row["confidence"], row["bright_class"] = SHARPLESS_HA[o.sh2_bright], "catalog", o.sh2_bright
        elif o.family == "Green":
            row["ha_R"], row["confidence"] = GREEN_HA, "default"
        elif o.lbn_bright in LBN_HA:
            row["ha_R"], row["confidence"], row["bright_class"] = LBN_HA[o.lbn_bright], "catalog", o.lbn_bright
        else:
            row["ha_R"], row["confidence"] = DEFAULT_HA, "default"
        # sii_ratio stays NULL (audit B21): the app resolves SII as survey, then literature, then its own class
        # value, and the old column disagreed with those class values (remnants 0.5 against 0.7).
        row["oiii_ratio"] = oiii
    seen, aliases = {o.name}, []
    for a in o.aliases:
        if a and a not in seen:
            seen.add(a)
            aliases.append(a)
    row["aliases"] = "|".join(aliases)
    common = o.common or (["Supernova remnant"] if o.family == "Green" else [])
    row["common_name"] = common[0] if common else None
    row["other_names"] = "|".join(common[1:]) or None
    return row


def fill_constellations(rows: list[dict]) -> None:
    missing = [r for r in rows if not r["constellation"]]
    if not missing:
        return
    from astropy.coordinates import SkyCoord, get_constellation
    import astropy.units as u
    c = SkyCoord([r["ra_deg"] for r in missing] * u.deg, [r["dec_deg"] for r in missing] * u.deg, frame="icrs")
    for r, abbr in zip(missing, get_constellation(c, short_name=True)):
        r["constellation"] = str(abbr)


SURVEY_COLUMNS = ["survey_source", "survey_ha_R", "survey_oiii_R", "survey_sii_R", "survey_ha_snr", "survey_oiii_snr",
                  "survey_sii_snr", "survey_ha_fill", "catalog_ha_R", "survey_ha_median",
                  # audit D3, D4 (2026-12-18): ring background, bright parts and typical oxygen and sulfur
                  "survey_ha_bg", "survey_oiii_bg", "survey_sii_bg", "survey_ha_p90", "survey_oiii_median",
                  "survey_sii_median",
                  # Sulfur options A (2026-12-20): the brightest tenth of sulfur, so filamentary remnants show their
                  # filaments beside the outline mean
                  "survey_sii_p90"]
FIT_COLUMNS = ["fit_maj_arcmin", "fit_min_arcmin", "fit_pa_deg", "fit_quality"]
# Audit D5 (2026-12-19): Planck 857 GHz dust inside dark and reflection outlines (MJy/sr) and the visual extinction
# it implies (magnitudes), written by tools/skydata/measure_dust.py.
DUST_COLUMNS = ["dust_857", "dust_857_bg", "dust_857_p90", "dust_av", "dust_av_bg", "dust_av_p90"]
DUST = SRC / "dust-measured.csv"
DUST_KINDS = ("dark", "reflection")
MEASURED = SRC / "emission-measured.csv"   # written by tools/skydata/measure.py in .github/workflows/sky-data.yml
LINE_KINDS = ("emission", "snr", "pn", "cluster_neb")
MIN_SNR, MIN_HA_SNR_RATIO = 3.0, 5.0       # same thresholds as SurveyEmission.swift
# The survey's variance maps are photon noise only; over a large outline that falls to hundredths of a
# rayleigh, far below background-subtraction and calibration residuals. Each line's noise gets this floor
# (rayleighs) before any signal-to-noise test, and the stored S/N is the floored one.
NOISE_FLOOR_R = {"halpha": 1.0, "oiii": 0.5, "sii": 0.5}
FINKBEINER_MIN_ARCMIN = 10.0               # its 6' beam dilutes anything smaller


def _num(s: str) -> float | None:
    try:
        v = float(s)
    except (TypeError, ValueError):
        return None
    return v if math.isfinite(v) else None


def _floored(m: dict, line: str) -> tuple[float | None, float | None]:
    """Mean and signal-to-noise with the noise floor added in quadrature."""
    mean, snr = _num(m[f"{line}_mean"]), _num(m[f"{line}_snr"])
    if mean is None or snr is None:
        return mean, None
    sigma = abs(mean / snr) if snr else 0.0
    sigma = math.hypot(sigma, NOISE_FLOOR_R[line])
    return mean, round(mean / sigma, 2)


GREEN_ONLY = re.compile(r"^G\d+\.\d[+-]\d+\.\d$")   # a Green SNR with no optical catalog entry
BG_STRUCTURE = 0.2                                    # ring-background structure, as a share of the background


def _excess(m: dict) -> dict:
    """A remnant's own light: the mean over the ring background, with the background's structure counted
    as noise. Most of Green's remnants are radio-only and sit on the Galactic plane's diffuse Hα, so the
    plain mean would rank the plane's glow as the remnant (G83.0-0.3: mean 239 R, ring 260 R)."""
    out = dict(m)
    for line in ("halpha", "oiii", "sii"):
        mean, snr, bg = _num(m[f"{line}_mean"]), _num(m[f"{line}_snr"]), _num(m[f"{line}_bg"])
        if mean is None or snr is None or bg is None:
            continue
        sigma = math.hypot(abs(mean / snr) if snr else 0.0, BG_STRUCTURE * abs(bg))
        out[f"{line}_mean"] = mean - bg
        for stat in ("median", "p90"):
            v = _num(m.get(f"{line}_{stat}"))
            if v is not None:
                out[f"{line}_{stat}"] = v - bg
        out[f"{line}_snr"] = (mean - bg) / sigma if sigma else 0.0
    return out


def apply_survey(rows: list[dict]) -> dict[str, int]:
    """Replace class or default Hα with the survey measurement (sky map plan, Phase 1).

    NSNS: a detected target (Hα S/N >= 3) takes its measured mean; an undetected one takes 3 sigma as an
    upper limit, since the survey shows it is that faint. Planetary nebulae under 1' keep their derived
    value (NSNS star removal can eat compact objects). Finkbeiner (south of NSNS) only for targets of 10'
    or more. [OIII]/Hα becomes the survey ratio when both lines are measured, or is capped at the 3 sigma
    limit when [OIII] is not detected. [SII] stays raw: the app takes the survey's sulfur first (in rayleighs,
    whether or not Hα is measured well enough for a ratio; sulfur options A, 2026-12-20), then literature, then its
    class default (Jake, 2026-12-17). Green-only remnants use their excess over the ring background
    and keep the default when that excess is not detected; Finkbeiner's 6' map can't separate them at all.
    """
    counts = {"nsns detected": 0, "nsns upper limit": 0, "finkbeiner": 0, "kept catalog value": 0,
              "remnant not separable (default kept)": 0}
    for r in rows:
        for c in SURVEY_COLUMNS:
            r.setdefault(c, None)
    if not MEASURED.exists():
        log.warning("no %s; survey columns left empty", MEASURED.name)
        return counts
    with MEASURED.open() as f:
        measured = {m["id"]: m for m in csv.DictReader(f)}
    for r in rows:
        m = measured.get(r["id"])
        if m is None or r["kind"] not in LINE_KINDS or m["source"] not in ("nsns", "finkbeiner"):
            continue
        green_only = bool(GREEN_ONLY.match(r["id"]))
        if green_only:
            m = _excess(m)
        ha, ha_snr = _floored(m, "halpha")
        oiii, oiii_snr = _floored(m, "oiii")
        sii, sii_snr = _floored(m, "sii")
        r["catalog_ha_R"] = r["ha_R"]
        if m["source"] == "finkbeiner":
            fk = _num(m["finkbeiner_mean"])
            if fk is None or fk <= 0 or r["maj_arcmin"] < FINKBEINER_MIN_ARCMIN or green_only:
                counts["kept catalog value"] += 1
                continue
            r.update(survey_source="finkbeiner", survey_ha_R=round(fk, 2), ha_R=round(fk, 2), confidence="measured")
            counts["finkbeiner"] += 1
            continue
        r.update(survey_source="nsns", survey_ha_R=ha, survey_oiii_R=oiii, survey_sii_R=sii, survey_ha_snr=ha_snr,
                 survey_oiii_snr=oiii_snr, survey_sii_snr=sii_snr, survey_ha_fill=_num(m["halpha_fill5"]),
                 survey_ha_median=_num(m["halpha_median"]),
                 survey_ha_bg=_num(m["halpha_bg"]), survey_oiii_bg=_num(m["oiii_bg"]), survey_sii_bg=_num(m["sii_bg"]),
                 survey_ha_p90=_num(m["halpha_p90"]), survey_oiii_median=_num(m["oiii_median"]),
                 survey_sii_median=_num(m["sii_median"]), survey_sii_p90=_num(m["sii_p90"]))
        if ha is None or ha_snr is None or (r["kind"] == "pn" and r["maj_arcmin"] < 1.0):
            counts["kept catalog value"] += 1
            continue
        if ha_snr >= MIN_SNR and ha > 0:
            r["ha_R"], r["confidence"] = round(ha, 2), "measured"
            counts["nsns detected"] += 1
        elif green_only:
            counts["remnant not separable (default kept)"] += 1
            continue
        else:
            sigma = abs(ha / ha_snr) if ha_snr else None
            if not sigma:
                counts["kept catalog value"] += 1
                continue
            r["ha_R"], r["confidence"] = round(max(1.0, 3 * sigma), 2), "measured"
            counts["nsns upper limit"] += 1
        if ha_snr >= MIN_HA_SNR_RATIO and ha > 0 and oiii is not None and oiii_snr is not None:
            if oiii_snr >= MIN_SNR and oiii > 0:
                r["oiii_ratio"] = round(min(max(oiii / ha, 0.01), 5.0), 3)
            elif oiii_snr:
                limit = 3 * abs(oiii / oiii_snr) / ha
                r["oiii_ratio"] = round(min(r["oiii_ratio"] or limit, limit), 3)
    return counts


def outline_key(maj, mn, pa) -> str:
    """The outline a row was measured with, as the skydata scripts write it (maj/min/pa)."""
    f = lambda v: "" if v in (None, "") else f"{float(v):.4g}"
    return f"{f(maj)}/{f(mn)}/{f(pa)}"


def apply_dust(rows: list[dict]) -> dict[str, int]:
    """Audit D5: the dust measured inside dark and reflection outlines. Only a measurement of the row's current
    outline is used (a changed outline waits for the next measurement). The app ranks dark nebulae on it (Jake,
    2026-12-19); reflection nebulae show it only."""
    counts = {"dust measured": 0, "dust outline changed (skipped)": 0}
    for r in rows:
        for c in DUST_COLUMNS:
            r.setdefault(c, None)
    if not DUST.exists():
        log.warning("no %s; dust columns left empty", DUST.name)
        return counts
    with DUST.open() as f:
        measured = {m["id"]: m for m in csv.DictReader(f)}
    for r in rows:
        m = measured.get(r["id"])
        if m is None or r["kind"] not in DUST_KINDS:
            continue
        if m.get("outline") != outline_key(r["maj_arcmin"], r["min_arcmin"], r["pa_deg"]):
            counts["dust outline changed (skipped)"] += 1
            continue
        mean = _num(m["dust_mean"])
        if mean is None:
            continue
        r.update(dust_857=round(mean, 3), dust_857_bg=_round(_num(m["dust_bg"]), 3), dust_857_p90=_round(_num(m["dust_p90"]), 3),
                 dust_av=_round(_num(m["av_mean"]), 3), dust_av_bg=_round(_num(m["av_bg"]), 3),
                 dust_av_p90=_round(_num(m["av_p90"]), 3))
        counts["dust measured"] += 1
    return counts


def _round(v: float | None, n: int) -> float | None:
    return None if v is None else round(v, n)


VDB = re.compile(r"^vdB\d+$")
REFLECTION_MAX_SIZE = 30.0  # arcmin; larger vdB-alias rows are H II regions with a reflection part
REFLECTION_EXCESS = 0.3   # outline mean at most 30% over its ring: the line light is the sight line's, not its own


def classify_reflection(rows: list[dict]) -> dict[str, int]:
    """Audit B10: emission-kind rows that are also van den Bergh reflection nebulae. Where the survey shows the
    outline barely above its surroundings in Hα, it is a reflection nebula: kind reflection, no line values.
    Otherwise it shines both ways: it keeps its line values and gets a continuum brightness too (Jake,
    2026-12-17: a target may carry both). Runs after apply_survey."""
    counts = {"vdB rows of emission kinds": 0, "now reflection": 0, "continuum and line": 0}
    for r in rows:
        if r["kind"] not in LINE_KINDS or r["kind"] == "pn":
            continue
        if not any(VDB.match(a) for a in (r["aliases"] or "").split("|")):
            continue
        counts["vdB rows of emission kinds"] += 1
        if (r["maj_arcmin"] or 0) > REFLECTION_MAX_SIZE:
            # A large H II region holding a small reflection nebula (IC 1396 around vdB 142) stays emission:
            # its outline's ring is H-alpha bright too, so the excess test can't tell.
            r.update(continuum=1, sb_v=reflection_sb(r)[0])
            counts["continuum and line"] += 1
            continue
        mean, bg = r.get("survey_ha_R"), r.get("survey_ha_bg")
        sb = reflection_sb(r)
        if r.get("survey_source") == "nsns" and mean is not None and bg and bg > 0 and (mean - bg) / bg < REFLECTION_EXCESS:
            log.info("reflection: %s (Ha %.1f over ring %.1f)", r["id"], mean, bg)
            r.update(kind="reflection", ha_R=None, oiii_ratio=None, sii_ratio=None, sb_v=sb[0], confidence=sb[1],
                     continuum=1)
            counts["now reflection"] += 1
        else:
            r.update(continuum=1, sb_v=sb[0])
            counts["continuum and line"] += 1
    return counts


def reflection_sb(r: dict) -> tuple[float, str]:
    """Surface brightness for reflected light: from the catalog magnitude over the outline, else the reflection
    default by LBN brightness (as for other reflection nebulae)."""
    mag = r["vmag"] if r["vmag"] is not None else (r["bmag"] - 0.5 if r["bmag"] is not None else None)
    if mag is not None:
        return round(ellipse_mu(mag, r["maj_arcmin"], r["min_arcmin"]), 2), "derived"
    b = r.get("lbn_bright") or 4
    return 21.5 + 0.4 * (b - 1), "default"


SCHEMA = """
CREATE TABLE target (
  id TEXT PRIMARY KEY, aliases TEXT, common_name TEXT, other_names TEXT, kind TEXT NOT NULL,
  ra_deg REAL NOT NULL, dec_deg REAL NOT NULL, maj_arcmin REAL NOT NULL, min_arcmin REAL NOT NULL, pa_deg REAL,
  vmag REAL, bmag REAL, sb_v REAL, ha_R REAL, oiii_ratio REAL, sii_ratio REAL,
  bright_class INTEGER, confidence TEXT, constellation TEXT,
  survey_source TEXT, survey_ha_R REAL, survey_oiii_R REAL, survey_sii_R REAL, survey_ha_snr REAL,
  survey_oiii_snr REAL, survey_sii_snr REAL, survey_ha_fill REAL, catalog_ha_R REAL,
  survey_ha_median REAL, survey_ha_bg REAL, survey_oiii_bg REAL, survey_sii_bg REAL, survey_ha_p90 REAL,
  survey_oiii_median REAL, survey_sii_median REAL, survey_sii_p90 REAL,
  pa_source TEXT, continuum INTEGER, fit_maj_arcmin REAL, fit_min_arcmin REAL, fit_pa_deg REAL, fit_quality TEXT,
  dust_857 REAL, dust_857_bg REAL, dust_857_p90 REAL, dust_av REAL, dust_av_bg REAL, dust_av_p90 REAL
);
CREATE INDEX target_dec ON target(dec_deg);
CREATE TABLE meta (key TEXT PRIMARY KEY, value TEXT);
"""
COLUMNS = ["id", "aliases", "common_name", "other_names", "kind", "ra_deg", "dec_deg", "maj_arcmin", "min_arcmin",
           "pa_deg", "vmag", "bmag", "sb_v", "ha_R", "oiii_ratio", "sii_ratio", "bright_class", "confidence",
           "constellation"] + SURVEY_COLUMNS + ["pa_source", "continuum"] + FIT_COLUMNS + DUST_COLUMNS


def write_db(rows: list[dict], out: Path, manifest: str) -> None:
    out.parent.mkdir(parents=True, exist_ok=True)
    if out.exists():
        out.unlink()
    con = sqlite3.connect(out)
    con.executescript(SCHEMA)
    con.executemany(f"INSERT INTO target ({','.join(COLUMNS)}) VALUES ({','.join('?' * len(COLUMNS))})",
                    [[r[c] for c in COLUMNS] for r in rows])
    con.executemany("INSERT INTO meta VALUES (?, ?)", [
        ("schema", "1"), ("sources", manifest),
        ("attribution", "OpenNGC by Mattia Verga, CC BY-SA 4.0; HEASARC tables (U.S. Government works); "
                        "Northern Sky Narrowband Survey DR0.2 by Stefan Ziegenbalg, CC BY-NC-SA 4.0; "
                        "Finkbeiner (2003) H-alpha map; Green (2024) catalogue of Galactic supernova remnants; "
                        "Planck PR2 HFI 857 GHz map (ESA and the Planck Collaboration), HiPS by CDS"),
    ])
    con.commit()
    con.execute("VACUUM")
    con.close()


def main() -> None:
    ap = argparse.ArgumentParser()
    ap.add_argument("--out", type=Path, default=DEFAULT_OUT)
    ap.add_argument("--report", type=Path, default=HERE / "REPORT.md")
    args = ap.parse_args()
    logging.basicConfig(level=logging.INFO, format="%(message)s")

    openngc, sh2, vdb, abell, lbn, ldn = (load_openngc(), load_sharpless(), load_vdb(), load_abell(),
                                          load_lbn(), load_ldn())
    nsns, green, supp = load_nsns_discoveries(), load_green(), load_supplement()
    counts = {"OpenNGC kept": len(openngc), "Sharpless": len(sh2), "vdB": len(vdb), "Abell PN": len(abell),
              "LBN": len(lbn), "LDN": len(ldn), "NSNS discoveries": len(nsns), "Green SNRs": len(green),
              "Supplementary": len(supp)}
    merged = merge([openngc, sh2, vdb, abell, lbn, ldn, green, nsns, supp])
    rows, dropped, by_family = [], 0, {}
    for o in merged:
        r = finish(o)
        if r is None:
            dropped += 1
        else:
            rows.append(r)
            by_family[o.family] = by_family.get(o.family, 0) + 1
    ids = [r["id"] for r in rows]
    assert len(ids) == len(set(ids)), "duplicate ids"
    fill_constellations(rows)
    name_counts = apply_names(rows)
    fit_counts = apply_fits(rows)
    survey_counts = apply_survey(rows)
    survey_counts.update(classify_reflection(rows))
    survey_counts.update(apply_dust(rows))
    manifest = (SRC / "MANIFEST.txt").read_text().splitlines()[0]
    write_db(rows, args.out, manifest)

    by_kind: dict[str, int] = {}
    for r in rows:  # after classify_reflection, so reclassified kinds count where they ended up
        by_kind[r["kind"]] = by_kind.get(r["kind"], 0) + 1
    lines = ["# targets.sqlite build report", "", manifest, "",
             "| Source | Rows read |", "|---|---|"] + [f"| {k} | {v:,} |" for k, v in counts.items()] + [
             "", f"Merged objects: {len(merged):,}; dropped without a size: {dropped:,}; written: {len(rows):,}",
             f"File size: {args.out.stat().st_size / 1e6:.2f} MB", "",
             "| Primary family | Rows |", "|---|---|"] + [f"| {k} | {v:,} |" for k, v in sorted(by_family.items())] + [
             "", "| Kind | Rows |", "|---|---|"] + [f"| {k} | {v:,} |" for k, v in sorted(by_kind.items())] + [
             "", "| Survey measurements | Rows |", "|---|---|"] + [f"| {k} | {v:,} |" for k, v in survey_counts.items()] + [
             "", "| Names and outlines | Rows |", "|---|---|"] + [f"| {k} | {v:,} |" for k, v in {**name_counts, **fit_counts}.items()] + [
             "", f"Sizes taken from a larger merged entry (audit B9): {sum(1 for r in rows if r.get('size_from')):,}"]
    args.report.write_text("\n".join(lines) + "\n")
    print("\n".join(lines))


if __name__ == "__main__":
    main()
