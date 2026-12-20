"""Speck toning (display, Jake 2026-12-20): reference for PlannerCore Sky/SpeckTone.swift.

The dot clip rule (dotclip.py) on sulfur and oxygen with the neighbour ring at 3 and 4 pixels instead of 1 and 2,
high side only, two passes, mirrored tile edges, in rayleighs on the pack curve. Code 0 is no data: never changed,
never a neighbour. It removes the star residues (30-40 arcsec) the order-5 dot clip leaves.

    python tools/skymap/speck_tone.py fixture --pack region-13-o5.sqlite --out .../Fixtures/sky/speck-tone.json
"""
import argparse, io, json, math, sqlite3
from pathlib import Path

import numpy as np

NEAR, FAR, PASSES, RELATIVE = 3, 4, 2, np.float32(0.03)
THRESHOLD = {"halpha": 0.3, "oiii": 0.1, "sii": 0.3}
BASE, SPAN, TOP = 16.0, 239.0, 5000.0
KNEE = {"halpha": 2.0, "oiii": 1.0, "sii": 1.0}
DIRS = ((0, 1), (1, 0), (1, 1), (1, -1))


def reflect(i, n):
    return np.where(i < 0, -i, np.where(i >= n, 2 * n - 2 - i, i))


def median4(q):
    """NaN-aware median of four stacked planes, (s1 + s2) * 0.5 in float32 like the Swift sorting network."""
    s = np.sort(q, axis=0)                  # NaN sorts last
    n = np.sum(np.isfinite(q), axis=0)
    two = (s[1] + s[2]) * np.float32(0.5)
    out = np.where(n == 4, two, np.nan)
    out = np.where(n == 3, s[1], out)
    out = np.where(n == 2, (s[0] + s[1]) * np.float32(0.5), out)
    out = np.where(n == 1, s[0], out)
    return out.astype(np.float32)


def clip(a, line):
    a = a.astype(np.float32).copy()
    h, w = a.shape
    ys, xs = np.mgrid[0:h, 0:w]
    thr = np.float32(THRESHOLD[line])
    for _ in range(PASSES):
        up = np.full(a.shape, -np.inf, np.float32)
        for dy, dx in DIRS:
            q = np.stack([a[reflect(ys + s * o * dy, h), reflect(xs + s * o * dx, w)]
                          for o, s in ((FAR, -1), (NEAR, -1), (NEAR, 1), (FAR, 1))])
            m = median4(q)
            up = np.where(np.isfinite(m), np.maximum(up, m), up)
        hi = np.isfinite(a) & np.isfinite(up) & (a - up > np.maximum(thr, RELATIVE * np.abs(up)))
        if not hi.any():
            break
        a = np.where(hi, up, a)
    return a


def to_r(codes, line):
    k = KNEE[line]
    r = (k * np.sinh((codes.astype(np.float64) - BASE) * math.asinh(TOP / k) / SPAN)).astype(np.float32)
    return np.where(codes == 0, np.nan, r).astype(np.float32)


def tone(codes, line):
    if line == "halpha":
        return codes.copy()
    k = KNEE[line]
    r = to_r(codes, line)
    v = clip(r, line)
    c = BASE + SPAN * np.arcsinh(v.astype(np.float64) / k) / math.asinh(TOP / k)
    new = np.clip(np.rint(np.nan_to_num(c)), 1, 255).astype(np.uint8)
    changed = np.isfinite(v) & (v != r)
    return np.where(changed, new, codes).astype(np.uint8)


def fixture(pack, out):
    from PIL import Image
    con = sqlite3.connect(pack)
    data = con.execute("select data from tiles where ord=5 and ipix=3515").fetchone()[0]
    a = np.array(Image.open(io.BytesIO(data)).convert("L"))
    cases = []
    for i, line in enumerate(["halpha", "oiii", "sii"]):
        p = a[i * 512:(i + 1) * 512][200:264, 200:264].copy()
        if line == "sii":
            p[10:14, 30:34] = 0          # a no-data hole
        cases.append({"name": f"sh2-124-{line}", "line": line, "width": 64,
                      "input": p.ravel().tolist(), "expected": tone(p, line).ravel().tolist()})
    Path(out).write_text(json.dumps({"near": NEAR, "far": FAR, "passes": PASSES, "cases": cases},
                                    separators=(",", ":")))
    for c in cases:
        d = np.abs(np.array(c["input"], int) - np.array(c["expected"], int))
        print(c["name"], "changed", int((d > 0).sum()), "max", int(d.max()))


if __name__ == "__main__":
    ap = argparse.ArgumentParser()
    ap.add_argument("stage", choices=["fixture"])
    ap.add_argument("--pack", required=True)
    ap.add_argument("--out", required=True)
    a = ap.parse_args()
    fixture(a.pack, a.out)
