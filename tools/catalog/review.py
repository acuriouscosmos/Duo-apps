"""Review table for a catalog rebuild (audit package 2): every target whose size, angle, kind or hydrogen-alpha
changed by more than 30% against the previous targets.sqlite, plus every target whose survey-fitted outline
differs from its catalog size by a factor of two. Named targets come first, so the ones Jake knows are easy to
check before the catalog is merged.

    python tools/catalog/review.py --old /tmp/targets-before.sqlite --new apps/TargetPlanner/Resources/targets.sqlite

Writes tools/catalog/REVIEW.md (named targets, and the counts) and tools/catalog/review.csv (every row).
"""
from __future__ import annotations

import argparse
import csv
import math
import sqlite3
from pathlib import Path

HERE = Path(__file__).resolve().parent
REPO = HERE.parents[1]
DEFAULT_NEW = REPO / "apps/TargetPlanner/Resources/targets.sqlite"
CHANGE = 0.30
FIT_FACTOR = 2.0
COLS = ["id", "common_name", "kind", "maj_arcmin", "min_arcmin", "pa_deg", "ha_R"]


def load(path: Path) -> dict[str, dict]:
    con = sqlite3.connect(path)
    have = {r[1] for r in con.execute("pragma table_info(target)")}
    cols = COLS + [c for c in ("pa_source", "fit_maj_arcmin", "fit_min_arcmin", "fit_pa_deg", "fit_quality") if c in have]
    con.row_factory = sqlite3.Row
    return {r["id"]: dict(r) for r in con.execute(f"select {','.join(cols)} from target")}


def rel(a, b) -> float:
    if a is None and b is None:
        return 0.0
    if a is None or b is None or a == 0:
        return math.inf
    return abs(b - a) / abs(a)


def angle_change(a, b) -> float:
    if a is None and b is None:
        return 0.0
    if a is None or b is None:
        return 90.0
    d = abs(a - b) % 180
    return min(d, 180 - d)


def fmt_size(r: dict | None) -> str:
    if not r:
        return "(new)"
    s = f"{r['maj_arcmin']:.4g}′ × {r['min_arcmin']:.4g}′"
    return s + (f" at {r['pa_deg']:.0f}°" if r.get("pa_deg") is not None else "")


def changes(old: dict | None, new: dict) -> list[str]:
    if old is None:
        return ["new target"]
    out = []
    if old["kind"] != new["kind"]:
        out.append(f"kind {old['kind']} → {new['kind']}")
    if rel(old["maj_arcmin"], new["maj_arcmin"]) > CHANGE or rel(old["min_arcmin"], new["min_arcmin"]) > CHANGE:
        out.append("size")
    if angle_change(old["pa_deg"], new["pa_deg"]) > 0.3 * 90 and new["maj_arcmin"] > 1.2 * new["min_arcmin"]:
        out.append("angle" + (" from survey fit" if new.get("pa_source") == "survey fit" else ""))
    if rel(old["ha_R"], new["ha_R"]) > CHANGE:
        out.append("hydrogen-alpha")
    if (old.get("common_name") or "") != (new.get("common_name") or "") and new.get("common_name"):
        out.append("name")
    return out


def fit_flag(new: dict) -> str:
    fm = new.get("fit_maj_arcmin")
    if not fm or new.get("fit_quality") != "good":
        return ""
    ratio = fm / new["maj_arcmin"]
    return f"survey fit {fm:.3g}′ ({ratio:.1f}× catalog)" if ratio >= FIT_FACTOR or ratio <= 1 / FIT_FACTOR else ""


def main() -> None:
    ap = argparse.ArgumentParser()
    ap.add_argument("--old", type=Path, required=True)
    ap.add_argument("--new", type=Path, default=DEFAULT_NEW)
    ap.add_argument("--md", type=Path, default=HERE / "REVIEW.md")
    ap.add_argument("--csv", type=Path, default=HERE / "review.csv")
    args = ap.parse_args()
    old, new = load(args.old), load(args.new)

    rows = []
    for tid, n in new.items():
        o = old.get(tid)
        what, flag = changes(o, n), fit_flag(n)
        name_only = what == ["name"] and not flag
        if not what and not flag and not name_only:
            continue
        rows.append({
            "id": tid, "name": n.get("common_name") or "", "changes": "; ".join(what + ([flag] if flag else [])),
            "kind": n["kind"] if not o or o["kind"] == n["kind"] else f"{o['kind']} → {n['kind']}",
            "size_before": fmt_size(o), "size_after": fmt_size(n),
            "ha_before": "" if not o or o["ha_R"] is None else f"{o['ha_R']:.3g}",
            "ha_after": "" if n["ha_R"] is None else f"{n['ha_R']:.3g}",
            "name_only": name_only,
        })
    removed = sorted(set(old) - set(new))
    rows.sort(key=lambda r: (r["name"] == "", r["name_only"], r["id"]))
    with args.csv.open("w", newline="") as f:
        w = csv.DictWriter(f, fieldnames=[k for k in rows[0] if k != "name_only"] if rows else ["id"],
                           extrasaction="ignore")
        w.writeheader()
        w.writerows(r for r in rows if not r["name_only"])

    named = [r for r in rows if r["name"] and not r["name_only"]]
    counts: dict[str, int] = {}
    for r in rows:
        for c in r["changes"].split("; "):
            if c:
                key = c.split(" ")[0] if c.startswith(("kind", "survey")) else c
                counts[key] = counts.get(key, 0) + 1
    lines = ["# Catalog review (audit package 2)", "",
             f"Compared with the previous catalog: {len(old):,} → {len(new):,} targets; "
             f"{len(removed)} gone ({', '.join(removed[:20])}{'…' if len(removed) > 20 else ''}).",
             f"{sum(1 for r in rows if not r['name_only']):,} targets changed by more than 30% or carry a survey-fit flag "
             f"(all in review.csv); {sum(1 for r in rows if r['name_only'])} only gained a common name.", "",
             "| Change | Targets |", "|---|---|"] + [f"| {k} | {v:,} |" for k, v in sorted(counts.items())] + [
             "", "## Named targets", "",
             "| Target | Name | What changed | Kind | Before | After | Hα before → after (R) |",
             "|---|---|---|---|---|---|---|"]
    lines += [f"| {r['id']} | {r['name']} | {r['changes']} | {r['kind']} | {r['size_before']} | {r['size_after']} | "
              f"{r['ha_before'] or '–'} → {r['ha_after'] or '–'} |" for r in named]
    args.md.write_text("\n".join(lines) + "\n")
    print("\n".join(lines[:12]))
    print(f"{len(named)} named rows")


if __name__ == "__main__":
    main()
