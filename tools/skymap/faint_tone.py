"""Faint sulfur and oxygen toning (display, Jake 2026-12-20): reference for PlannerCore Sky/FaintTone.swift.

Each pixel moves toward a Gaussian blur of its neighbourhood (sigma 2 px, radius 6, mirrored edges), by
w = amount / (1 + (g / (reach * noise))^2), in rayleighs on the pack curve. Code 0 (no data) is left alone and
left out of the blur. Hydrogen-alpha is not touched.

    python tools/skymap/faint_tone.py fixture --pack region-13-o5.sqlite --out .../Fixtures/sky/faint-tone.json
"""
import argparse, io, json, math, sqlite3
from pathlib import Path

import numpy as np
from scipy.ndimage import correlate1d

SIGMA, AMOUNT, REACH = 2.0, 0.85, 8.0
NOISE = {"sii": 1.3, "oiii": 0.55}
BASE, SPAN, TOP = 16.0, 239.0, 5000.0
KNEE = {"halpha": 2.0, "oiii": 1.0, "sii": 1.0}


def kernel(sigma=SIGMA):
    r = math.ceil(3 * sigma)
    k = np.exp(-np.arange(-r, r + 1) ** 2 / (2 * sigma * sigma))
    return (k / k.sum()).astype(np.float32)


def blur(a):
    k = kernel()
    t = correlate1d(a, k, axis=1, mode="mirror")
    return correlate1d(t, k, axis=0, mode="mirror")


def to_r(codes, line):
    k = KNEE[line]
    r = k * np.sinh((codes.astype(np.float64) - BASE) * math.asinh(TOP / k) / SPAN)
    return np.where(codes == 0, 0.0, r).astype(np.float32)


def tone(codes, line):
    if line not in NOISE:
        return codes.copy()
    k = KNEE[line]
    m = (codes != 0).astype(np.float32)
    r = to_r(codes, line)
    g = blur(r) / np.maximum(blur(m), 1e-12)
    q = np.maximum(g, 0) / (REACH * NOISE[line])
    w = AMOUNT / (1 + q * q)
    v = r + w * (g - r)
    c = BASE + SPAN * np.arcsinh(v.astype(np.float64) / k) / math.asinh(TOP / k)
    out = np.clip(np.rint(c), 1, 255).astype(np.uint8)
    return np.where(codes == 0, 0, out).astype(np.uint8)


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
    Path(out).write_text(json.dumps({"sigma": SIGMA, "amount": AMOUNT, "reach": REACH, "noise": NOISE,
                                     "cases": cases}, separators=(",", ":")))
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
