"""Sulfur-rich review table (sulfur options A + C, 2026-12-20).

Mirrors the app's sulfur rules before and after the change, on two catalog files, and writes a review table:
Sulfur-rich tags gained and lost, targets that now show measured sulfur, survey sulfur dropped as an artefact, the
tag count at other minimum sulfur levels, and the Sulfur II sort on the outline mean against the peak (brightest
tenth). Nothing here feeds the app; the Swift code is the rule (SurveyEmission.swift, Estimate.swift,
BrightnessPresentation.swift), and PlannerCore tests pin the same examples.

    python tools/catalog/sulfur_review.py --old /tmp/targets-main.sqlite \
        --old-literature /tmp/SIILiterature-main.swift
"""
from __future__ import annotations

import argparse
import logging
import re
import sqlite3
from pathlib import Path

HERE = Path(__file__).resolve().parent
ROOT = HERE.parent.parent
DB = ROOT / "apps/TargetPlanner/Resources/targets.sqlite"
LITERATURE = ROOT / "apps/TargetPlanner/PlannerCore/Sources/PlannerCore/Imaging/SIILiterature.swift"
OUT = HERE / "SULFUR-REVIEW.md"
LINE_KINDS = ("emission", "snr", "pn", "cluster_neb")
GREEN_ONLY = re.compile(r"^G\d+\.\d[+-]\d+\.\d$")
WOLF_RAYET = {"NGC6888", "NGC2359", "Sh2-308", "NGC3199", "NGC6164"}
MIN_SNR, MIN_HA_SNR_RATIO, HA_EXCESS = 3.0, 5.0, 0.3
RICH_RATIO, RICH_MIN_R = 0.35, 3.0
log = logging.getLogger("sulfur_review")


def load(db: Path) -> list[dict]:
    con = sqlite3.connect(db)
    con.row_factory = sqlite3.Row
    rows = [dict(r) for r in con.execute(
        f"SELECT * FROM target WHERE kind IN ({','.join('?' * len(LINE_KINDS))}) AND ha_R IS NOT NULL", LINE_KINDS)]
    con.close()
    for r in rows:
        r["alias_list"] = [a for a in (r["aliases"] or "").split("|") if a]
        r.setdefault("survey_sii_p90", None)
    return rows


def literature(path: Path) -> dict[str, float]:
    """id -> published ratio, read from SIILiterature.swift."""
    out = {}
    for ids, ratio in re.findall(r'Entry\(ids: \[([^\]]*)\], ratio: ([0-9.]+)', path.read_text()):
        for i in re.findall(r'"([^"]+)"', ids):
            out[i] = float(ratio)
    return out


def published(r: dict, lit: dict[str, float]) -> float | None:
    for i in [r["id"], *r["alias_list"]]:
        if i in lit:
            return lit[i]
    return None


def nsns(r: dict) -> bool:
    return r["survey_source"] == "nsns"


def survey_ratio(r: dict) -> float | None:
    """SurveyEmission.siiRatio: outline means, Hα S/N >= 5 and [SII] S/N >= 3."""
    ha, hs, s, ss = r["survey_ha_R"], r["survey_ha_snr"] or 0, r["survey_sii_R"], r["survey_sii_snr"] or 0
    if nsns(r) and ha and ha > 0 and hs >= MIN_HA_SNR_RATIO and s is not None and ss >= MIN_SNR:
        return min(max(s / ha, 0.01), 3)
    return None


def sii_limit(r: dict) -> float | None:
    s, ss = r["survey_sii_R"], r["survey_sii_snr"]
    if not nsns(r) or not s or not ss:
        return None
    return 3 * abs(s / ss) if (ss < MIN_SNR or s <= 0) else None


def ha_is_limit(r: dict) -> bool:
    ha, hs = r["survey_ha_R"], r["survey_ha_snr"]
    return r["confidence"] == "measured" and nsns(r) and bool(ha) and bool(hs) and (hs < MIN_SNR or ha <= 0)


def type_default(r: dict) -> float:
    if r["id"] in WOLF_RAYET or any(a in WOLF_RAYET for a in r["alias_list"]):
        return 0.3
    return {"snr": 0.7, "pn": 0.1}.get(r["kind"], 0.1 if (r["ha_R"] or 0) >= 300 else 0.25)


def ha_ceiling(r: dict) -> float | None:
    ha, hs = r["survey_ha_R"], r["survey_ha_snr"]
    if not nsns(r) or ha is None or not hs:
        return None
    sigma = abs(ha / hs)
    return 3 * sigma if (hs < MIN_SNR or ha <= 0) else ha + 2 * sigma


def sii_detected(r: dict) -> float | None:
    s, ss = r["survey_sii_R"], r["survey_sii_snr"] or 0
    if not nsns(r) or s is None or s <= 0 or ss < MIN_SNR:
        return None
    if survey_ratio(r) is None:
        c = ha_ceiling(r)
        if c is None or c <= 0 or s > c:
            return None
    return s


def survey_sulfur(r: dict) -> float | None:
    """Target.surveySulfurR."""
    s = sii_detected(r)
    if s is None:
        return None
    radio = r["kind"] == "snr" and GREEN_ONLY.match(r["id"])
    return s if (survey_ratio(r) is not None or r["confidence"] == "measured" or radio) else None


# Before: SIIRatio.resolve and lineTags on main (PR 21).
def old_sulfur(r: dict, lit: dict) -> tuple[float, str]:
    """(rayleighs, kind) with kind measured / published / limit / estimate."""
    ha = r["ha_R"]
    s = survey_ratio(r)
    if s is not None:
        return ha * s, "measured"
    p = published(r, lit)
    ratio, kind = (p, "published") if p is not None else (type_default(r), "estimate")
    lim = sii_limit(r)
    if lim is not None and ha > 0 and ratio * ha > lim:
        return lim, "limit"
    return ha * ratio, kind


def old_tag(r: dict, lit: dict) -> bool:
    if r["confidence"] == "default" or ha_is_limit(r) or r["ha_R"] <= 0:
        return False
    v, kind = old_sulfur(r, lit)
    return kind in ("measured", "published") and v / r["ha_R"] >= RICH_RATIO


# After: this change.
def new_sulfur(r: dict, lit: dict) -> tuple[float, str]:
    if survey_ratio(r) is None and (s := survey_sulfur(r)) is not None and r["ha_R"] > 0:
        return r["ha_R"] * min(max(s / r["ha_R"], 0.01), 3), "measured"
    return old_sulfur(r, lit)


def sulfur_ratio(r: dict, lit: dict) -> tuple[float, str, float | None, float | None] | None:
    """Target.sulfurRatio: (value, basis, outline value, own sulfur)."""
    radio = bool(r["kind"] == "snr" and GREEN_ONLY.match(r["id"]))
    if survey_sulfur(r) is not None:
        s, ha, hb, sb = r["survey_sii_R"], r["survey_ha_R"], r["survey_ha_bg"], r["survey_sii_bg"]
        own = s if (radio or sb is None) else s - sb
        outline = survey_ratio(r)
        if outline is not None:
            stands = hb is not None and (hb <= 0 or ((ha if radio else ha - hb) / hb) >= HA_EXCESS)
            if stands and radio:
                return min(max(s / ha, 0.01), 3), "above", None, own
            if stands and sb is not None and ha - hb > 0:
                return min(max((s - sb) / (ha - hb), 0.01), 3), "above", outline, own
            return outline, "outline", None, own
        c = ha_ceiling(r)
        return (min(s / c, 3), "at least", None, own) if c and c > 0 else None
    v, kind = old_sulfur(r, lit)
    return (v / r["ha_R"], "published", None, None) if kind == "published" and r["ha_R"] > 0 else None


def new_tag(r: dict, lit: dict, min_r: float = RICH_MIN_R) -> bool:
    if r["confidence"] == "default" and not (r["kind"] == "snr" and GREEN_ONLY.match(r["id"])):
        return False
    sr = sulfur_ratio(r, lit)
    if sr is None or sr[0] < RICH_RATIO:
        return False
    return sr[1] == "published" or (sr[3] or 0) >= min_r


# FRA400 + 0.72x with the 2600MC Duo: 6248 x 4176 px at 2.77"/px. Rig.frames: Scorer.framing on the short side
# (fill at least 0.04) up to a mosaic of twice the long side.
FRA400_SHORT_ARCMIN, FRA400_LONG_ARCMIN = 4176 * 2.7698 / 60, 6248 * 2.7698 / 60


def fits_fra400(r: dict) -> bool:
    return 0.04 <= r["maj_arcmin"] / FRA400_SHORT_ARCMIN and r["maj_arcmin"] / FRA400_LONG_ARCMIN <= 2


def name(r: dict) -> str:
    cn = r["common_name"]
    if (not cn or cn == "Supernova remnant") and r["alias_list"]:
        cn = r["alias_list"][0]
    return f"{r['id']} ({cn})" if cn and cn != "Supernova remnant" else r["id"]


KIND = {"emission": "emission", "snr": "remnant", "pn": "planetary", "cluster_neb": "cluster nebula"}


def f(v: float | None, n: int = 1) -> str:
    return "—" if v is None else f"{v:.{n}f}"


def row_cells(r: dict, lit: dict) -> str:
    sr = sulfur_ratio(r, lit)
    ratio = "—" if sr is None else f"{sr[0]:.2f} {sr[1]}" + (f" ({sr[2]:.2f} outline)" if sr[2] is not None else "")
    return (f"| {name(r)} | {KIND[r['kind']]} | {r['dec_deg']:+.0f}° | {f(r['survey_ha_R'])} | "
            f"{f(r['survey_sii_R'])} | {f(r['survey_sii_p90'])} | {ratio} | {f(sr[3] if sr else None)} |")


HEAD = ("| Target | Kind | Dec | Hα mean | Sulfur mean | Sulfur peak | [SII]/Hα now (basis) | Own sulfur |\n"
        "|---|---|---|---|---|---|---|---|")


def main() -> None:
    ap = argparse.ArgumentParser()
    ap.add_argument("--old", type=Path, required=True, help="catalog before the change (main)")
    ap.add_argument("--old-literature", type=Path, required=True, help="SIILiterature.swift before the change")
    ap.add_argument("--new", type=Path, default=DB)
    ap.add_argument("--out", type=Path, default=OUT)
    args = ap.parse_args()
    logging.basicConfig(level=logging.INFO, format="%(message)s")

    old_lit, new_lit = literature(args.old_literature), literature(LITERATURE)
    old = {r["id"]: r for r in load(args.old)}
    new = {r["id"]: r for r in load(args.new)}
    before = {i for i, r in old.items() if old_tag(r, old_lit)}
    after = {i for i, r in new.items() if new_tag(r, new_lit)}
    gained, lost = sorted(after - before), sorted(before - after)
    by = lambda rows: sorted(rows, key=lambda r: -(sulfur_ratio(r, new_lit) or (0,))[0])

    newly_measured = sorted((r for i, r in new.items() if survey_sulfur(r) is not None and survey_ratio(r) is None),
                            key=lambda r: -r["survey_sii_R"])
    dropped = sorted((r for r in new.values() if nsns(r) and survey_ratio(r) is None and (r["survey_sii_snr"] or 0) >= MIN_SNR
                      and (r["survey_sii_R"] or 0) > 0 and survey_sulfur(r) is None), key=lambda r: -r["survey_sii_R"])
    new_published = sorted(i for i in new_lit if i not in old_lit and i in new)

    lines = ["# Sulfur-rich review (sulfur options A + C, 2026-12-20)", "",
             "Written by `tools/catalog/sulfur_review.py`, which mirrors the app's rules before (main, PR 21) and after "
             "this change. Rayleighs. Basis: *above* = each line's mean less its ring (Hα at least 30% over the ring); "
             "*outline* = outline means; *at least* = sulfur over Hα's ceiling (Hα too faint for a ratio); "
             "*published* = a paper's value. Own sulfur = sulfur mean less its ring (the tag needs "
             f"{RICH_MIN_R:g} R or more for a survey ratio).", "",
             "| | Before | After |", "|---|---|---|",
             f"| Sulfur-rich targets | {len(before)} | {len(after)} |",
             f"| Line targets with measured sulfur | {sum(1 for r in old.values() if old_sulfur(r, old_lit)[1] == 'measured')} "
             f"| {sum(1 for r in new.values() if new_sulfur(r, new_lit)[1] == 'measured')} |",
             f"| Line targets with a published ratio in use | {sum(1 for r in old.values() if old_sulfur(r, old_lit)[1] == 'published')} "
             f"| {sum(1 for r in new.values() if new_sulfur(r, new_lit)[1] == 'published')} |",
             "", f"Tags gained: {len(gained)}. Tags lost: {len(lost)}.", "",
             "Sulfur-rich count at other minimum levels of own sulfur (same 0.35 ratio):", "",
             "| Minimum own sulfur | Sulfur-rich |", "|---|---|"]
    for m in (0, 2, 3, 5, 10):
        lines.append(f"| {m} R{' (chosen)' if m == RICH_MIN_R else ''} | "
                     f"{sum(1 for r in new.values() if new_tag(r, new_lit, m))} |")
    for title, ids in (("Tags gained", gained), ("Tags lost", lost)):
        lines += ["", f"## {title} ({len(ids)})", "", HEAD]
        lines += [row_cells(new.get(i) or old[i], new_lit) for i in [r["id"] for r in by([new.get(i) or old[i] for i in ids])]]
    lines += ["", f"## Sulfur now measured without an Hα ratio ({len(newly_measured)})", "",
              "These showed a class estimate before; now their survey sulfur in rayleighs. Ratio is *at least*.", "", HEAD]
    lines += [row_cells(r, new_lit) for r in newly_measured]
    lines += ["", f"## Survey sulfur dropped as an artefact ({len(dropped)})", "",
              "Detected sulfur above Hα's ceiling with no Hα ratio, or a planetary under 1′ the survey isn't trusted for. "
              "They keep the class estimate.", "",
              "| Target | Kind | Outline | Hα mean (S/N) | Sulfur mean (S/N) | Hα ceiling |", "|---|---|---|---|---|---|"]
    lines += [f"| {name(r)} | {KIND[r['kind']]} | {r['maj_arcmin']:.1f}′ | {f(r['survey_ha_R'])} ({f(r['survey_ha_snr'])}) | "
              f"{f(r['survey_sii_R'])} ({f(r['survey_sii_snr'])}) | {f(ha_ceiling(r))} |" for r in dropped]
    lines += ["", f"## New published values ({len(new_published)})", "",
              "| Target | Dec | Ratio | Hα in catalog | Sulfur shown | Sulfur-rich |", "|---|---|---|---|---|---|"]
    for i in new_published:
        r = new[i]
        v, kind = new_sulfur(r, new_lit)
        lines.append(f"| {name(r)} | {r['dec_deg']:+.0f}° | {new_lit[i]:.2f} | {f(r['ha_R'], 0)} ({r['confidence']}) | "
                     f"{f(v)} ({kind}) | {'yes' if new_tag(r, new_lit) else 'no'} |")
    # The Sulfur II sort: outline mean (now) against the peak, among measured sulfur.
    measured = [r for r in new.values() if new_sulfur(r, new_lit)[1] == "measured" and fits_fra400(r)]
    by_mean = sorted(measured, key=lambda r: -new_sulfur(r, new_lit)[0])[:30]
    by_peak = sorted((r for r in measured if r["survey_sii_p90"] is not None), key=lambda r: -r["survey_sii_p90"])[:30]
    lines += ["", "## Sulfur II sort: outline mean or peak (top 30 measured that fit the FRA400)", "",
              "The app sorts on the mean today. Peak = brightest tenth of the outline. Targets that fit the FRA400 as a "
              "single frame or a mosaic (7.7′ to 9.6°); tonight's sky filters the real list further.", "",
              "| # | By mean | Mean | By peak | Peak |", "|---|---|---|---|---|"]
    for k in range(30):
        a, b = by_mean[k], by_peak[k]
        lines.append(f"| {k + 1} | {name(a)} | {f(new_sulfur(a, new_lit)[0])} | {name(b)} | {f(b['survey_sii_p90'])} |")
    args.out.write_text("\n".join(lines) + "\n")
    log.info("Sulfur-rich %d -> %d (gained %d, lost %d); %d newly measured; %d dropped; written %s",
             len(before), len(after), len(gained), len(lost), len(newly_measured), len(dropped), args.out)


if __name__ == "__main__":
    main()
