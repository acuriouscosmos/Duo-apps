#!/usr/bin/env python3
# Claude Science — the python cells of one conversation, exported 2026-12-20 17:47 UTC
# assembled by Claude Science from its record of each cell (the cell's code as read back after it ran) — the code that RAN, nothing re-derived but for ACCOUNT-ID-REMOVED, which stands for an account's folder in a path, and for a cell marked kept, which stands indented inside try/except and ends with the statement that failed; run it top to bottom in one interpreter

# ── cell 1 · run_5q2qstkkrwcv41022vc0n8nkfv · succeeded ─────────────────────────────────────────────
import os, json, io, numpy as np, healpy as hp
from pathlib import Path
from scipy import ndimage as ndi
SRC = Path("project/Duo-apps/tools/skymap/out/starprobe")
CACHE = Path(os.environ["CS_WORKDIR"]) / ".cache"; CACHE.mkdir(exist_ok=True)
META = json.loads((SRC / "fetch.json").read_text())
LINES = ["halpha", "oiii", "sii"]
STRETCH = {"halpha": (2.0, 800.0, 8.0), "oiii": (0.5, 80.0, 3.0), "sii": (0.5, 80.0, 3.0)}  # app defaults: black, white, soft (R)

def unzz(z, key):
    zz = z[key + "_zz"].astype(np.int64)
    d = np.where(zz % 2 == 0, zz // 2, -(zz + 1) // 2)
    a = (np.cumsum(d, axis=-1) * float(z[key + "_step"])).astype(np.float32)
    if key + "_bad" in z.files:
        bad = np.unpackbits(z[key + "_bad"])[:a.size].reshape(a.shape).astype(bool)
        a[bad] = np.nan
    return a

def place(tiles):
    """Four order-6 child tiles (k = 0..3) of one order-5 cell into a 1024 x 1024 array.
    FITS orientation from tools/skydata/out/orientation.json: row = 511 - x, col = y."""
    n = tiles[0].shape[0]
    m = np.full((2 * n, 2 * n), np.nan, np.float32)
    for k, t in enumerate(tiles):
        xk, yk = k & 1, (k >> 1) & 1
        m[(1 - xk) * n:(2 - xk) * n, yk * n:(yk + 1) * n] = t
    return m

def load(slug):
    info = META["fields"][slug]
    z = np.load(SRC / f"{slug}.npz")
    f = {"slug": slug, "info": info}
    for ln in LINES:
        f[ln] = place([unzz(z, f"{ln}_6_{t}") for t in info["tiles6"]])
    for nm in ["sn_halpha", "sn_oiii", "sn_sii", "vc", "sn_vc"]:
        f[nm] = z[f"{nm}_5_{info['cell5']}"].astype(np.float32)   # one order-5 tile, same footprint, 512 px
    ra, dec, g = z["gaia_ra"], z["gaia_dec"], z["gaia_g"]
    # sub-pixel position: HEALPix nested index 2 orders below the order-6 pixel grid
    extra = 3
    nside = 1 << (5 + 10 + extra)
    p = hp.ang2pix(nside, ra, dec, nest=True, lonlat=True).astype(np.int64)
    bits = 10 + extra
    inside = (p >> (2 * bits)) == info["cell5"]
    inner = p & ((1 << (2 * bits)) - 1)
    x = np.zeros_like(inner); y = np.zeros_like(inner)
    for b in range(bits):
        x |= ((inner >> (2 * b)) & 1) << b
        y |= ((inner >> (2 * b + 1)) & 1) << b
    xf = (x + 0.5) / (1 << extra); yf = (y + 0.5) / (1 << extra)      # in order-6 pixels, 0..1024
    f["stars"] = np.c_[1024 - xf, yf, g][inside]                       # row (float, pixel-edge coords), col, G
    return f

F = {s: load(s) for s in META["fields"]}
for s, f in F.items():
    st = f["stars"]
    print(s, {ln: (round(float(np.nanmedian(f[ln])), 2), round(float(np.nanpercentile(f[ln], 99.5)), 1), int(np.isnan(f[ln]).sum())) for ln in LINES},
          "stars in cell:", len(st), "G<16:", int((st[:, 2] < 16).sum()), "G<14:", int((st[:, 2] < 14).sum()))
# seam continuity check of the placement: mean |jump| across the two internal seams vs. one row inside
a = F["veil"]["halpha"]
print("seam jumps (row 511|512, col 511|512, inside row 300|301):", float(np.nanmean(np.abs(a[511] - a[512]))), float(np.nanmean(np.abs(a[:, 511] - a[:, 512]))), float(np.nanmean(np.abs(a[300] - a[301]))))

# ── cell 2 · run_twdm6pzpznhcf6pbw0ffsym97e · succeeded ─────────────────────────────────────────────
def fast_bg(img, k=4, size=9):
    """Coarse background: median of k x k block medians (about (k*size) px wide), bilinear back up."""
    h, w = img.shape
    b = np.nanmedian(img.reshape(h // k, k, w // k, k), axis=(1, 3))
    b = ndi.median_filter(b, size=size, mode="nearest")
    return ndi.zoom(b, k, order=1, mode="nearest", grid_mode=True)

HP = {(s, ln): F[s][ln] - fast_bg(F[s][ln]) for s in F for ln in LINES}
BINS = [(6, 9), (9, 11), (11, 12), (12, 13), (13, 14), (14, 15), (15, 16), (16, 17), (17, 18)]
STACK = {}
def cutouts(hpass, stars, lo, hi, half=10):
    sel = stars[(stars[:, 2] >= lo) & (stars[:, 2] < hi)]
    r = np.floor(sel[:, 0]).astype(int); c = np.floor(sel[:, 1]).astype(int)
    ok = (r >= half) & (r < 1024 - half) & (c >= half) & (c < 1024 - half)
    idx = np.arange(-half, half + 1)
    return hpass[r[ok][:, None, None] + idx[None, :, None], c[ok][:, None, None] + idx[None, None, :]]
for slug in ["blank", "sh2-240", "veil"]:
    for ln in LINES:
        h = HP[(slug, ln)]
        sig = 1.4826 * np.median(np.abs(h - np.median(h)))
        row = []
        for lo, hi in BINS:
            cut = cutouts(h, F[slug]["stars"], lo, hi)
            if len(cut) < 3: row.append(f"G{lo}-{hi}: -"); continue
            med = np.median(cut, axis=0); STACK[(slug, ln, lo)] = med
            row.append(f"G{lo}-{hi}: {med[9:12, 9:12].max():.2f}/{med.min():.2f} (n={len(cut)})")
        print(f"{slug:8s} {ln:6s} spread of high-pass {sig:5.2f} R; median stack peak/trough in R: " + " | ".join(row))

# ── cell 3 · run_ssapqv2ht3wvj2pzzj00n8bgbe · succeeded ─────────────────────────────────────────────
import os
try:  # load Claude Science's figure helpers
    exec(open(os.environ["CS_PLUGINS"] + "/claude-science/skills/sci-core-figure-style/kernel.py", "rb").read())
except (KeyError, OSError):
    print("figure helpers not loaded")
    apply_figure_style = set_frame = panel_letter = goodness_arrow = check_figure = render_check = panel_crops = lambda *a, **k: {}
import matplotlib
matplotlib.use("Agg")
import matplotlib.pyplot as plt

def disp(img, line, gain=1.0):
    """The app's emission stretch (Shaders.metal): asinh((R - black) / soft) / asinh((white - black) / soft)."""
    b, w, s = STRETCH[line]
    b, w, s = b / np.sqrt(gain), w / gain, s / gain
    return np.clip(np.arcsinh(np.maximum(img - b, 0) / s) / np.arcsinh((w - b) / s), 0, 1)

apply_figure_style()
r0, c0, n = 600, 300, 160
fig, axes = plt.subplots(1, 3, figsize=(7.2, 2.7))
st = F["blank"]["stars"]
m = (st[:, 0] > r0) & (st[:, 0] < r0 + n) & (st[:, 1] > c0) & (st[:, 1] < c0 + n)
for ax, ln, name in zip(axes, LINES, ["Hydrogen-alpha", "Oxygen III", "Sulfur II"]):
    ax.imshow(disp(F["blank"][ln][r0:r0 + n, c0:c0 + n], ln), cmap="gray", vmin=0, vmax=0.5, extent=(c0, c0 + n, r0 + n, r0), interpolation="nearest")
    for lo, hi, col, mk in [(0, 16, "#E69F00", "o"), (16, 18, "#56B4E9", "s")]:
        s = st[m & (st[:, 2] >= lo) & (st[:, 2] < hi)]
        ax.scatter(s[:, 1], s[:, 0], s=22, facecolors="none", edgecolors=col, marker=mk, linewidths=0.6, label=f"Gaia G {'under 16' if lo == 0 else '16 to 18'}")
    ax.set_title(name); ax.set_xticks([]); ax.set_yticks([]); set_frame(ax, "none")
axes[0].legend(loc="upper left", bbox_to_anchor=(0, -0.02), ncol=2)
# Shows: Blank field (RA 180, Dec 50), 17 arcmin crop of the survey's order 6 tiles in three lines, app stretch, with Gaia stars circled (under G 16) or boxed (G 16 to 18).
# Methods:
# 1. NSNS DR0.2 order 6 FITS tiles of the order 5 cell holding RA 180, Dec 50, placed with the repo's measured tile orientation.
# 2. Displayed with the app's default emission stretch per line (black, white, softening from SurveyTiles.swift), grey scale cut at half white.
# 3. Gaia DR3 positions (VizieR I/355, G under 18) projected to tile pixels through the HEALPix nested index.
p = CACHE / "look_blank_gaia.png"
fig.savefig(p); check_figure(fig, str(p), final_width_in=7.2, min_pt=7, pictures=False); plt.close(fig)

# ── cell 4 · run_2a32mdhhj3390r25x0t1beafx4 · succeeded ─────────────────────────────────────────────
def quick(panels, titles, name, ncols=3, size=2.4, cmap="gray", vmax=1.0, overlays=None):
    """Quick-look grid of display-stretched crops (nearest neighbour). overlays: per panel list of (rows, cols, colour, marker)."""
    apply_figure_style()
    n = len(panels); nrows = -(-n // ncols)
    fig, axes = plt.subplots(nrows, ncols, figsize=(size * ncols, size * nrows + 0.3 * nrows), squeeze=False)
    for i, ax in enumerate(axes.ravel()):
        set_frame(ax, "none"); ax.set_xticks([]); ax.set_yticks([])
        if i >= n: continue
        p = panels[i]
        ax.imshow(p, cmap=cmap if p.ndim == 2 else None, vmin=0, vmax=vmax, interpolation="nearest")
        if overlays and overlays[i]:
            for rr, cc, col, mk in overlays[i]:
                ax.scatter(cc, rr, s=30, facecolors="none", edgecolors=col, marker=mk, linewidths=0.5)
            ax.set_xlim(-0.5, p.shape[1] - 0.5); ax.set_ylim(p.shape[0] - 0.5, -0.5)
        ax.set_title(titles[i])
    fig.subplots_adjust(wspace=0.04, hspace=0.18)
    p = CACHE / f"{name}.png"
    fig.savefig(p, dpi=200); check_figure(fig, str(p), final_width_in=size * ncols, min_pt=7, pictures=False); plt.close(fig)
    return p

def crop(a, r0, c0, n): return a[r0:r0 + n, c0:c0 + n]
def stars_in(slug, r0, c0, n, lo, hi):
    st = F[slug]["stars"]; m = (st[:, 0] > r0) & (st[:, 0] < r0 + n) & (st[:, 1] > c0) & (st[:, 1] < c0 + n) & (st[:, 2] >= lo) & (st[:, 2] < hi)
    return st[m, 0] - r0 - 0.5, st[m, 1] - c0 - 0.5

# where is the bright Veil filament in this cell, and where does Gaia coverage (cone around the field centre) reach?
v = F["veil"]
print("brightest 64 px blocks, oiii:", [(int(i) * 64, int(j) * 64) for i, j in zip(*np.unravel_index(np.argsort(v["oiii"].reshape(16, 64, 16, 64).mean(axis=(1, 3)).ravel())[-5:], (16, 16)))])
st = v["stars"]; print("Gaia star rows", st[:, 0].min(), st[:, 0].max(), "cols", st[:, 1].min(), st[:, 1].max())
# Shows: Veil cell: whole 1.8 degree cell in three lines (binned 4x) at the app's default stretch.
# Methods:
# 1. NSNS DR0.2 order 6 tiles of the Veil test cell, block-averaged 4x4.
# 2. App default emission stretch per line.
ov = [v[ln].reshape(256, 4, 256, 4).mean(axis=(1, 3)) for ln in LINES]
quick([disp(o, ln) for o, ln in zip(ov, LINES)], ["Veil cell, hydrogen-alpha", "oxygen III", "sulfur II"], "look_veil_whole")

# ── cell 5 · run_6xwhbqks9gzk1r1pj304m4mwwk · succeeded ─────────────────────────────────────────────
r0, c0, n = 620, 80, 110
ps, ts, ovs = [], [], []
for ln, nm in zip(LINES, ["hydrogen-alpha", "oxygen III", "sulfur II"]):
    ps.append(disp(crop(v[ln], r0, c0, n), ln)); ts.append(f"Veil, {nm}"); ovs.append(None)
for ln in LINES:
    ps.append(disp(crop(v[ln], r0, c0, n), ln)); ts.append("Gaia stars marked")
    ovs.append([(*stars_in("veil", r0, c0, n, 0, 14), "#E69F00", "o"), (*stars_in("veil", r0, c0, n, 14, 16), "#D55E00", "^"), (*stars_in("veil", r0, c0, n, 16, 17), "#56B4E9", "s")])
# Shows: Veil, 12 arcmin crop at native order 6 pixels, three lines at app stretch; lower row marks Gaia stars: circles G under 14, triangles 14 to 16, squares 16 to 17.
# Methods:
# 1. NSNS DR0.2 order 6 tiles, Veil test cell, rows 620-730, columns 80-190, app default stretch per line.
# 2. Gaia DR3 stars projected to pixels through the HEALPix nested index.
quick(ps, ts, "look_veil_crop", size=3.2, overlays=ovs)
# numbers: how much of the high-pass power sits near Gaia stars?
yy, xx = np.mgrid[0:1024, 0:1024]
def near_mask(slug, lo, hi, rad):
    st = F[slug]["stars"]; s = st[(st[:, 2] >= lo) & (st[:, 2] < hi)]
    m = np.zeros((1024, 1024), bool); m[np.clip(np.floor(s[:, 0]).astype(int), 0, 1023), np.clip(np.floor(s[:, 1]).astype(int), 0, 1023)] = True
    return ndi.binary_dilation(m, iterations=rad)
def cover(slug):   # pixels inside the Gaia cone (stars only fetched within 1.45 deg of the field centre)
    st = F[slug]["stars"]; m = np.zeros((1024, 1024), bool); m[np.clip(st[:, 0].astype(int), 0, 1023), np.clip(st[:, 1].astype(int), 0, 1023)] = True
    return ndi.binary_fill_holes(ndi.binary_closing(ndi.binary_dilation(m, iterations=12), iterations=12)) & ndi.binary_erosion(np.ones_like(m), iterations=1)
for slug in F:
    cov = cover(slug)
    for ln in LINES:
        h = HP[(slug, ln)]
        sig = 1.4826 * np.median(np.abs(h[cov] - np.median(h[cov])))
        out = np.abs(h) > 4 * sig
        row = [f"{slug:8s} {ln:6s} cover {cov.mean():.2f} spread {sig:5.2f} R, pixels beyond 4 spreads {out[cov].mean() * 100:5.2f}%:"]
        for lo, hi, rad in [(0, 14, 4), (14, 16, 3), (16, 18, 2)]:
            nm_ = near_mask(slug, lo, hi, rad) & cov
            row.append(f"G{lo}-{hi} (r={rad}px) area {nm_.sum() / cov.sum() * 100:4.1f}% holds {(out & nm_).sum() / max(1, (out & cov).sum()) * 100:4.1f}% of them, {np.sum(h[nm_] ** 2) / np.sum(h[cov] ** 2) * 100:4.1f}% of high-pass power")
        print(" | ".join(row))

# ── cell 6 · run_z004e69tythfdr1w2frab2zrys · succeeded ─────────────────────────────────────────────
np.set_printoptions(precision=2, suppress=True, linewidth=200)
for key in [("blank", "halpha", 15), ("blank", "halpha", 16), ("blank", "halpha", 17), ("sh2-240", "halpha", 13), ("sh2-240", "halpha", 16), ("sh2-240", "oiii", 16), ("veil", "sii", 16)]:
    print(key); print(STACK[key][6:15, 6:15])
# finer magnitude bins: peak of the median stack and of the mean stack, blank + sh2-240 halpha
for slug in ["blank", "sh2-240"]:
    h = HP[(slug, "halpha")]
    print(slug, [(lo / 4, round(float(np.median(c := cutouts(h, F[slug]["stars"], lo / 4, lo / 4 + 0.25), axis=0)[9:12, 9:12].max()), 2), len(c)) for lo in range(56, 72)])

# ── cell 7 · run_jawj95dyjryxdp0693bsf5xegz · succeeded ─────────────────────────────────────────────
from scipy import sparse
from scipy.sparse.linalg import lsqr
S_OV, HALF_E, HALF_F = 4, 3, 2      # ePSF oversampling, ePSF half-width (px), fit window half-width (px)

def star_table(slug, lo, hi):
    st = F[slug]["stars"]; s = st[(st[:, 2] >= lo) & (st[:, 2] < hi)]
    ri = np.floor(s[:, 0]).astype(int); ci = np.floor(s[:, 1]).astype(int)
    ok = (ri >= 4) & (ri < 1020) & (ci >= 4) & (ci < 1020)
    s, ri, ci = s[ok], ri[ok], ci[ok]
    return dict(ri=ri, ci=ci, fr=s[:, 0] - ri - 0.5, fc=s[:, 1] - ci - 0.5, g=s[:, 2], p=10 ** (-0.4 * (s[:, 2] - 16.5)))

def build_epsf(H, T, slug, iso_lo=16.0, iso_hi=17.2, iso_r=4.0):
    """Median effective PSF (flux of a G 16.5 star = its sum) on a 4x oversampled grid from isolated stars."""
    from scipy.spatial import cKDTree
    allst = F[slug]["stars"]
    tree = cKDTree(allst[:, :2])
    pos = np.c_[T["ri"] + 0.5 + T["fr"], T["ci"] + 0.5 + T["fc"]]
    sel = np.where((T["g"] >= iso_lo) & (T["g"] < iso_hi))[0]
    cnt = np.array([len(x) for x in tree.query_ball_point(pos[sel], iso_r)])
    sel = sel[cnt == 1]
    n = (2 * HALF_E + 1) * S_OV + 1
    idx = np.arange(-HALF_E, HALF_E + 1)
    vals = H[T["ri"][sel][:, None, None] + idx[None, :, None], T["ci"][sel][:, None, None] + idx[None, None, :]] / T["p"][sel][:, None, None]
    by = np.rint((idx[None, :, None] - T["fr"][sel][:, None, None]) * S_OV).astype(int) + n // 2
    bx = np.rint((idx[None, None, :] - T["fc"][sel][:, None, None]) * S_OV).astype(int) + n // 2
    by = np.broadcast_to(by, vals.shape).ravel(); bx = np.broadcast_to(bx, vals.shape).ravel(); vv = vals.ravel()
    e = np.zeros((n, n)); flat = by * n + bx
    order = np.argsort(flat); flat, vv = flat[order], vv[order]
    starts = np.r_[0, np.flatnonzero(np.diff(flat)) + 1, len(flat)]
    for a, b in zip(starts[:-1], starts[1:]):
        e.flat[flat[a]] = np.median(vv[a:b])
    e = ndi.gaussian_filter(e, 0.7)
    return e, len(sel)

def psf_at(e, fr, fc, half=HALF_F):
    """PSF values on the (2 half + 1)^2 pixel window for stars with sub-pixel offsets fr, fc."""
    n = e.shape[0]; idx = np.arange(-half, half + 1)
    yy = (idx[None, :, None] - fr[:, None, None]) * S_OV + n // 2
    xx = (idx[None, None, :] - fc[:, None, None]) * S_OV + n // 2
    yy, xx = np.broadcast_arrays(yy, xx)
    return ndi.map_coordinates(e, [yy.ravel(), xx.ravel()], order=1, mode="constant").reshape(yy.shape)

def fit_subtract(img, slug, lo=16.0, hi=18.0, lam=0.5, bg_size=7, bounds=(0.0, 3.0)):
    H = img - ndi.median_filter(img, size=bg_size, mode="nearest")
    T = star_table(slug, lo, hi)
    e, niso = build_epsf(H, T, slug)
    P = psf_at(e, T["fr"], T["fc"])                      # per star, unit = G 16.5 star
    idx = np.arange(-HALF_F, HALF_F + 1); w = len(idx)
    rows = ((T["ri"][:, None, None] + idx[None, :, None]) * 1024 + (T["ci"][:, None, None] + idx[None, None, :])).ravel()
    cols = np.repeat(np.arange(len(T["g"])), w * w)
    ns = len(T["g"])
    A = sparse.csr_matrix(((P * T["p"][:, None, None]).ravel(), (rows, cols)), shape=(1024 * 1024, ns))   # column = predicted star image
    used = np.unique(rows)
    A_u = A[used]
    reg = sparse.identity(ns, format="csr") * np.sqrt(lam) * np.sqrt((A_u.multiply(A_u)).sum(axis=0)).A1.mean()
    # unknown s_i = amplitude relative to prediction; prior s_i = 1
    sol = lsqr(sparse.vstack([A_u, reg]), np.r_[H.ravel()[used], reg.diagonal()], atol=1e-6, btol=1e-6, iter_lim=300)[0]
    s = np.clip(sol, *bounds)
    model = (A @ s).reshape(1024, 1024)
    return img - model, dict(model=model, scale=s, table=T, epsf=e, niso=niso, H=H)

RES = {}
for slug in ["veil", "sh2-240", "blank"]:
    for ln in LINES:
        out, d = fit_subtract(F[slug][ln], slug)
        RES[(slug, ln)] = (out, d)
        s = d["scale"]; e = d["epsf"]
        print(f"{slug:8s} {ln:6s} isolated stars for PSF {d['niso']:5d}, PSF peak {e.max():6.2f} R per G16.5 star, sum {e.sum() / S_OV**2:6.1f}, "
              f"fitted/predicted amplitude: median {np.median(s):.2f}, 16-84% {np.percentile(s, 16):.2f}-{np.percentile(s, 84):.2f}, at bounds {np.mean((s <= 0) | (s >= 3)) * 100:.0f}%")

# ── cell 8 · run_cp4zm1mb2ecmhyhbcbekb1wnzd · succeeded ─────────────────────────────────────────────
def ba_panels(slug, ln, r0, c0, n, extra=None, names=("survey", "faint Gaia stars subtracted")):
    out = [disp(crop(F[slug][ln], r0, c0, n), ln), disp(crop(RES[(slug, ln)][0], r0, c0, n), ln)]
    return out
# Shows: Veil sulfur II and hydrogen-alpha, and Sh2-240 sulfur II, 14 arcmin crops: survey beside the same crop after subtracting Gaia G 16 to 18 stars.
# Methods:
# 1. NSNS DR0.2 order 6 tiles; app default stretch per line.
# 2. Star profile: median of isolated Gaia G 16.0 to 17.2 stars on a 4x oversampled grid, one per cell and line.
# 3. Amplitudes: regularised least squares on the image minus a 7 px median, prior = flux predicted from G alone, clipped to 0 to 3 times the prediction.
ps, ts = [], []
for slug, ln, r0, c0, nm in [("veil", "sii", 620, 80, "Veil, sulfur II"), ("veil", "halpha", 620, 80, "Veil, hydrogen-alpha"), ("sh2-240", "sii", 400, 400, "Sh2-240, sulfur II")]:
    a, b = ba_panels(slug, ln, r0, c0, 130)
    ps += [a, b]; ts += [f"{nm}: survey", "Gaia G 16 to 18 subtracted"]
quick(ps, ts, "look_fit1", ncols=2, size=4.0)

# ── cell 9 · run_hx31gr096sm5weghxs0smz9vvz · succeeded ─────────────────────────────────────────────
from scipy.spatial import cKDTree
def excess_profile(slug, ln, lo, hi, radii=(0, 1.5, 3, 5, 8, 12)):
    """Mean square of the high-pass image in rings around stars of a magnitude bin, relative to the cell-wide mean square (inside Gaia cover)."""
    h = HP[(slug, ln)]; cov = COV[slug]
    st = F[slug]["stars"]; s = st[(st[:, 2] >= lo) & (st[:, 2] < hi)]
    if len(s) < 5: return None
    d, _ = cKDTree(s[:, :2]).query(np.c_[yy.ravel() + 0.5, xx.ravel() + 0.5], distance_upper_bound=radii[-1] + 1)
    d = d.reshape(1024, 1024)
    ref = np.mean(h[cov] ** 2)
    return [round(float(np.mean(h[cov & (d >= a) & (d < b)] ** 2) / ref), 2) for a, b in zip(radii[:-1], radii[1:])], round(float(np.mean(cov & (d < 5)) / cov.mean()), 3)
COV = {s: cover(s) for s in F}
print("rings (px): 0-1.5, 1.5-3, 3-5, 5-8, 8-12 ; value = mean square of high-pass / cell mean ; last = area fraction within 5 px")
for slug in ["sh2-240", "veil", "squid", "blank"]:
    for ln in ["halpha", "sii", "oiii"]:
        print(slug, ln, " | ".join(f"G{lo}-{hi}: {excess_profile(slug, ln, lo, hi)}" for lo, hi in [(0, 12), (12, 14), (14, 16), (16, 17), (17, 18)]))

# ── cell 10 · run_1yhwkswjczeaxn79wb4y5t0gd2 · succeeded ────────────────────────────────────────────
def down2(a): return a.reshape(512, 2, 512, 2).mean(axis=(1, 3))
def hp5(a, size=9): return a - ndi.median_filter(a, size=size, mode="nearest")
for slug in F:
    f = F[slug]
    vc = hp5(f["vc"])
    row = []
    for ln in LINES:
        l5 = hp5(down2(f[ln]))
        m = np.isfinite(l5) & np.isfinite(vc)
        c = np.corrcoef(l5[m], vc[m])[0, 1]
        # robust (clip the brightest 2%) to keep single bright stars from driving it
        lim = np.percentile(np.abs(vc[m]), 98); m2 = m & (np.abs(vc) < lim) & (np.abs(l5) < np.percentile(np.abs(l5[m]), 98))
        row.append(f"{ln}: r={c:+.2f}, clipped r={np.corrcoef(l5[m2], vc[m2])[0, 1]:+.2f}")
    # between lines
    a, b, c_ = [hp5(down2(f[ln])) for ln in LINES]
    print(f"{slug:8s} line vs continuum high-pass: " + "; ".join(row) + f" | halpha-sii r={np.corrcoef(a.ravel(), c_.ravel())[0, 1]:+.2f}, halpha-oiii r={np.corrcoef(a.ravel(), b.ravel())[0, 1]:+.2f}",
          f"| median variance map (R^2 per 30 arcsec pixel) halpha {np.median(f['sn_halpha']):.3g}, oiii {np.median(f['sn_oiii']):.3g}, sii {np.median(f['sn_sii']):.3g}; vc median {np.median(f['vc']):.3g} R/nm")
# is the blotch amplitude what the survey's variance map predicts? compare the spread of 30 arcsec block means of the high-pass with sqrt(variance)
for slug in ["sh2-240", "veil", "blank"]:
    for ln in LINES:
        h = F[slug][ln] - fast_bg(F[slug][ln], k=8, size=5)
        b = h[:1020, :1020].reshape(204, 5, 204, 5).mean(axis=(1, 3))          # 5 px = 32 arcsec blocks
        print(slug, ln, "spread of 32 arcsec block means", round(float(1.4826 * np.median(np.abs(b - np.median(b)))), 3), "R; sqrt(median variance map)", round(float(np.sqrt(np.median(F[slug]["sn_" + ln]))), 3), "R")

# ── cell 11 · run_bvdhqgb90f9587rdwk5ykvefxg · succeeded ────────────────────────────────────────────
DIRS = [(0, 1), (1, 0), (1, 1), (1, -1)]
def line_stats(a, reach=2):
    """Per pixel and per orientation: median of the neighbours at +-1..reach along the line (centre excluded)."""
    p = np.pad(a, reach, mode="reflect"); h, w = a.shape
    out = []
    for dy, dx in DIRS:
        vals = np.stack([p[reach + k * dy: reach + k * dy + h, reach + k * dx: reach + k * dx + w] for k in range(-reach, reach + 1) if k != 0])
        out.append(np.median(vals, axis=0))
    return np.stack(out)

def spike_clip(img, abs_thr, rel_thr=0.03, iters=3, reach=2, both=False):
    """Blind removal of features sharper than anything line-like: clamp a pixel to the highest directional line median
    when it stands above it by more than the threshold. Returns the cleaned image and the removed part."""
    a = img.copy()
    for _ in range(iters):
        ls = line_stats(a, reach)
        up = ls.max(axis=0)
        thr = np.maximum(abs_thr, rel_thr * np.abs(up))
        hit = a - up > thr
        a = np.where(hit, up, a)
        if both:
            lo = ls.min(axis=0); hit2 = lo - a > np.maximum(abs_thr, rel_thr * np.abs(lo))
            a = np.where(hit2, lo, a)
    return a, img - a

ABS_THR = {"halpha": 0.3, "oiii": 0.1, "sii": 0.3}
BLIND = {}
def star_peaks(img_hp, slug, lo, hi):
    c = cutouts(img_hp, F[slug]["stars"], lo, hi, half=2)
    return np.median(c[:, 1:4, 1:4].max(axis=(1, 2))) if len(c) else np.nan
print("median peak (R above a 7 px median) at Gaia stars: survey -> after Gaia fit (G16-18 only) -> after blind spike clip; and share of all pixels changed by the blind clip")
for slug in ["veil", "sh2-240", "blank"]:
    for ln in LINES:
        img = F[slug][ln]
        cl, rem = spike_clip(img, ABS_THR[ln]); BLIND[(slug, ln)] = (cl, rem)
        hp0 = img - ndi.median_filter(img, 7); hp1 = RES[(slug, ln)][0] - ndi.median_filter(RES[(slug, ln)][0], 7); hp2 = cl - ndi.median_filter(cl, 7)
        row = " | ".join(f"G{lo}-{hi}: {star_peaks(hp0, slug, lo, hi):5.2f} -> {star_peaks(hp1, slug, lo, hi):5.2f} -> {star_peaks(hp2, slug, lo, hi):5.2f}" for lo, hi in [(16, 16.5), (16.5, 17), (17, 17.5), (17.5, 18)])
        cov = COV[slug]
        # how much of what the blind clip removed lies within 1.5 px of a Gaia G>=16 star (inside cover)?
        st = F[slug]["stars"]; s = st[st[:, 2] >= 16]
        d, _ = cKDTree(s[:, :2]).query(np.c_[yy.ravel() + 0.5, xx.ravel() + 0.5], distance_upper_bound=3); d = d.reshape(1024, 1024)
        near = d < 1.6
        print(f"{slug:8s} {ln:6s} {row} | changed {np.mean(rem != 0) * 100:4.1f}% of pixels; removed flux within 1.6 px of a G16-18 star: {rem[cov & near].sum() / max(1e-9, rem[cov].sum()) * 100:4.0f}% (those pixels are {near[cov].mean() * 100:4.1f}% of the area)")

# ── cell 12 · run_e2249rbdqaxd41q5sm3vg3a9s2 · succeeded ────────────────────────────────────────────
ps, ts = [], []
for slug, ln, r0, c0, nm in [("veil", "halpha", 690, 40, "Veil, hydrogen-alpha"), ("veil", "oiii", 690, 40, "Veil, oxygen III"), ("veil", "sii", 560, 100, "Veil, sulfur II"), ("sh2-240", "sii", 400, 400, "Sh2-240, sulfur II")]:
    n = 140
    img = F[slug][ln]; cl, rem = BLIND[(slug, ln)]
    b, w, s = STRETCH[ln]
    ps += [disp(crop(img, r0, c0, n), ln), disp(crop(cl, r0, c0, n), ln), np.clip(crop(rem, r0, c0, n) / (4 * ABS_THR[ln] * 4), 0, 1)]
    ts += [f"{nm}: survey", "after blind spike clip", f"what was removed (white = {16 * ABS_THR[ln]:.1f} R)"]
# Shows: Four 15 arcmin crops (Veil hydrogen-alpha, oxygen III, sulfur II; Sh2-240 sulfur II): survey, after the blind spike clip, and the removed part on a linear scale.
# Methods:
# 1. NSNS DR0.2 order 6 tiles; app default stretch per line for the first two columns.
# 2. Spike clip: a pixel more than a threshold (0.3 R hydrogen-alpha and sulfur, 0.1 R oxygen, or 3%) above the highest of four 5 px line medians through it is set to that median; three passes.
# 3. Third column: survey minus clipped, linear, white at 16 times the threshold.
quick(ps, ts, "look_blind", ncols=3, size=3.2)

# ── cell 13 · run_n74srghvacsgzbm4naz0gpm1zd · succeeded ────────────────────────────────────────────
B3 = np.array([1, 4, 6, 4, 1]) / 16.0
def starlet(a, nscales):
    """A trous B3-spline wavelet planes w[0..n-1] and the smooth remainder."""
    c = a.astype(np.float64); planes = []
    for j in range(nscales):
        k = np.zeros(4 * 2 ** j + 1); k[:: 2 ** j] = B3
        s = ndi.convolve1d(ndi.convolve1d(c, k, axis=0, mode="reflect"), k, axis=1, mode="reflect")
        planes.append(c - s); c = s
    return planes, c

def local_floor(e, win=128, q=20):
    """Low percentile of local energy in win-px blocks, smoothly interpolated: the noise floor where part of every block is empty."""
    h, w = e.shape; nb = h // win
    b = np.percentile(e[:nb * win, :nb * win].reshape(nb, win, nb, win).transpose(0, 2, 1, 3).reshape(nb, nb, -1), q, axis=2)
    b = ndi.uniform_filter(b, 3, mode="nearest")
    return ndi.zoom(b, win, order=1, mode="nearest", grid_mode=True)

def wiener_ms(a, nscales=4, strength=1.0, q=20, floor_gain=0.0):
    """Multi-scale local Wiener shrink: keep a wavelet plane where its local energy stands above the local noise floor."""
    planes, smooth = starlet(a, nscales)
    out = smooth.copy(); gains = []
    for j, wj in enumerate(planes):
        e = ndi.gaussian_filter(wj ** 2, 1.5 * 2 ** j, mode="reflect")
        nfl = local_floor(e, q=q) * (1.0 / 0.45) * strength     # 20th percentile of a chi-square-like local energy sits near 0.45 of its mean
        g = np.clip(1 - nfl / np.maximum(e, 1e-12), floor_gain, 1)
        out += g * wj; gains.append(g)
    return out.astype(np.float32), gains

CLEAN = {}
for slug in F:
    for ln in LINES:
        cl, rem = spike_clip(F[slug][ln], ABS_THR[ln], rel_thr=0.05, both=True)
        sm1, _ = wiener_ms(cl, strength=1.0); sm2, _ = wiener_ms(cl, strength=2.5)
        CLEAN[(slug, ln)] = dict(clip=cl, w1=sm1, w2=sm2, g15=ndi.gaussian_filter(cl, 1.5))
ps, ts = [], []
for slug, ln, r0, c0, nm in [("veil", "halpha", 690, 40, "Veil, hydrogen-alpha"), ("veil", "oiii", 690, 40, "Veil, oxygen III"), ("sh2-240", "sii", 400, 400, "Sh2-240, sulfur II"), ("squid", "oiii", 300, 500, "Squid field, oxygen III")]:
    n = 140; d = CLEAN[(slug, ln)]
    ps += [disp(crop(F[slug][ln], r0, c0, n), ln), disp(crop(d["clip"], r0, c0, n), ln), disp(crop(d["w1"], r0, c0, n), ln), disp(crop(d["w2"], r0, c0, n), ln)]
    ts += [f"{nm}: survey", "spikes clipped", "+ adaptive smoothing", "+ stronger smoothing"]
# Shows: Four 15 arcmin crops: survey, spikes clipped, and two strengths of multi-scale adaptive smoothing on top.
# Methods:
# 1. NSNS DR0.2 order 6 tiles; app default stretch per line.
# 2. Spike clip as before with a 5% relative threshold, both signs.
# 3. Adaptive smoothing: four B3-spline wavelet planes, each scaled by 1 - floor / local energy, floor = 20th percentile of local energy in 128 px blocks (times 1 or 2.5).
quick(ps, ts, "look_smooth", ncols=4, size=2.9)

# ── cell 14 · run_ywdkxx9ybj4qnjqbhxzfc52pv1 · succeeded ────────────────────────────────────────────
import io, pickle
from PIL import Image
KNEE = {"halpha": 2.0, "oiii": 1.0, "sii": 1.0}; TOP, BASE, SPAN = 5000.0, 16, 239
def encode_line(r, ln):
    c = BASE + SPAN * np.arcsinh(r / KNEE[ln]) / np.arcsinh(TOP / KNEE[ln])
    return np.clip(np.rint(c), 1, 255).astype(np.uint8)
def decode_line(c, ln): return KNEE[ln] * np.sinh((c.astype(np.float64) - BASE) * np.arcsinh(TOP / KNEE[ln]) / SPAN)
def jpeg_bytes(codes, q):
    b = io.BytesIO(); Image.fromarray(codes).save(b, "JPEG", quality=q); return b.getvalue()
def tiles_of(m, n=512): return [m[i:i + n, j:j + n] for i in (0, n) for j in (0, n)]
def down2f(a): return a.reshape(a.shape[0] // 2, 2, a.shape[1] // 2, 2).mean(axis=(1, 3))

# save the cleaned arrays so a kernel restart does not cost the 30 s again
pickle.dump({k: {kk: vv for kk, vv in v.items()} for k, v in CLEAN.items()}, open(CACHE / "clean.pkl", "wb"))

VARIANTS = {"survey": lambda s, ln: F[s][ln], "dots clipped": lambda s, ln: CLEAN[(s, ln)]["clip"],
            "clipped + light blur": lambda s, ln: ndi.gaussian_filter(CLEAN[(s, ln)]["clip"], 1.0), "clipped + adaptive": lambda s, ln: CLEAN[(s, ln)]["w1"]}
QS = [45, 60, 75, 85]
rows = []
for vname, fn in VARIANTS.items():
    for order in (6, 5):
        sizes = {q: [] for q in QS}; err = {q: [] for q in QS}
        for s in F:
            planes = {ln: (fn(s, ln) if order == 6 else down2f(fn(s, ln))) for ln in LINES}
            tl = {ln: (tiles_of(planes[ln]) if order == 6 else [planes[ln]]) for ln in LINES}
            for t in range(len(tl["halpha"])):
                codes = np.vstack([encode_line(tl[ln][t], ln) for ln in LINES])
                for q in QS:
                    jb = jpeg_bytes(codes, q); sizes[q].append(len(jb))
                    dec = np.asarray(Image.open(io.BytesIO(jb)))
                    err[q].append(float(np.sqrt(np.mean((dec.astype(float) - codes) ** 2))))
        rows.append((vname, order, {q: np.mean(sizes[q]) / 1024 for q in QS}, {q: np.mean(err[q]) for q in QS}, len(sizes[45])))
        print(f"{vname:22s} order {order} ({len(sizes[45]):2d} tiles): KB per tile " + ", ".join(f"q{q} {np.mean(sizes[q]) / 1024:6.1f}" for q in QS) + " | codec error (codes rms) " + ", ".join(f"q{q} {np.mean(err[q]):.2f}" for q in QS))
SIZES = rows
per_field = {s: np.mean([len(jpeg_bytes(np.vstack([encode_line(t, ln) for ln, t in zip(LINES, trio)]), 45)) for trio in zip(*[[down2f(F[s][ln])] for ln in LINES])]) / 1024 for s in F}
print("order 5, survey, q45, KB per field tile:", {k: round(v, 1) for k, v in per_field.items()}, "| v1 packs whole-survey average: 780 MB to order 5 minus 175 MB to order 4 over 7968 order-5 tiles =", round((780 - 175) * 1024 / 7968, 1), "KB")

# ── cell 15 · run_0ngjtskcsw1a09exavwzc0h3q5 · succeeded ────────────────────────────────────────────
rng = np.random.default_rng(1)
def peak_stat(img, pos_r, pos_c):
    h = img - ndi.median_filter(img, 7)
    r = np.clip(pos_r.astype(int), 2, 1021); c = np.clip(pos_c.astype(int), 2, 1021)
    idx = np.arange(-1, 2)
    return np.median(h[r[:, None, None] + idx[None, :, None], c[:, None, None] + idx[None, None, :]].max(axis=(1, 2)))
CHECK = []
print("field line | median 3x3 peak above a 7 px median (R): at G16-17 stars survey -> clipped | at G17-18 stars | at random positions survey -> clipped || 64 px block means: median change R (and % of block mean), worst block R || brightest 2% of pixels: median ratio clipped/survey, 1st percentile || pixels changed %, of which lowered %")
for slug in F:
    st = F[slug]["stars"]; cov = COV[slug]
    rr = rng.integers(8, 1016, 4000); cc = rng.integers(8, 1016, 4000); keep = cov[rr, cc]; rr, cc = rr[keep], cc[keep]
    for ln in LINES:
        img = F[slug][ln]; cl = CLEAN[(slug, ln)]["clip"]
        a = st[(st[:, 2] >= 16) & (st[:, 2] < 17)]; b = st[(st[:, 2] >= 17) & (st[:, 2] < 18)]
        p = [peak_stat(img, a[:, 0], a[:, 1]), peak_stat(cl, a[:, 0], a[:, 1]), peak_stat(img, b[:, 0], b[:, 1]), peak_stat(cl, b[:, 0], b[:, 1]), peak_stat(img, rr, cc), peak_stat(cl, rr, cc)]
        bm0 = img.reshape(16, 64, 16, 64).mean(axis=(1, 3)); bm1 = cl.reshape(16, 64, 16, 64).mean(axis=(1, 3)); d = bm1 - bm0
        bright = img > np.percentile(img, 98); ratio = cl[bright] / img[bright]
        ch = cl != img
        CHECK.append(dict(field=slug, line=ln, g16_before=p[0], g16_after=p[1], g17_before=p[2], g17_after=p[3], random_before=p[4], random_after=p[5],
                          block_change_R=float(np.median(d)), block_change_pct=float(np.median(d / np.maximum(np.abs(bm0), 1e-6)) * 100), worst_block_R=float(d.min()),
                          bright_ratio_median=float(np.median(ratio)), bright_ratio_p1=float(np.percentile(ratio, 1)), changed_pct=float(ch.mean() * 100), lowered_pct=float((cl < img).sum() / max(1, ch.sum()) * 100)))
        c_ = CHECK[-1]
        print(f"{slug:8s} {ln:6s} | {p[0]:6.2f} -> {p[1]:5.2f} | {p[2]:6.2f} -> {p[3]:5.2f} | {p[4]:5.2f} -> {p[5]:5.2f} || {c_['block_change_R']:+.3f} R ({c_['block_change_pct']:+.2f}%), worst {c_['worst_block_R']:+.2f} || {c_['bright_ratio_median']:.4f}, {c_['bright_ratio_p1']:.3f} || {c_['changed_pct']:.1f}%, {c_['lowered_pct']:.0f}%")
import pandas as pd
pd.DataFrame(CHECK).round(4).to_csv(CACHE / "clip_checks.csv", index=False)

# ── cell 16 · run_qjxwff5v6m9xvqk35vn8r3v37a · succeeded ────────────────────────────────────────────
# orientation check with Gaia: north should be array up-right (-row, +col), east array up-left (-row, -col)
z = np.load(SRC / "veil.npz"); info = F["veil"]["info"]
ra, dec = z["gaia_ra"], z["gaia_dec"]
p = hp.ang2pix(1 << 15, ra, dec, nest=True, lonlat=True).astype(np.int64); ins = (p >> 20) == info["cell5"]
inner = p[ins] & ((1 << 20) - 1); x = np.zeros_like(inner); y = np.zeros_like(inner)
for b in range(10):
    x |= ((inner >> (2 * b)) & 1) << b; y |= ((inner >> (2 * b + 1)) & 1) << b
row, col = 1023 - x, y
A = np.c_[row, col, np.ones(len(row))]
cd = np.linalg.lstsq(A, dec[ins], rcond=None)[0]; cr = np.linalg.lstsq(A, ra[ins] * np.cos(np.radians(31.6)), rcond=None)[0]
print("d(Dec)/d(row), d(Dec)/d(col) in arcsec per px:", np.round(cd[:2] * 3600, 2), "| d(RA cos Dec)/d(row), /d(col):", np.round(cr[:2] * 3600, 2))
# whole-cell overviews to choose sheet crops
# Shows: Whole test cells (1.8 degrees, binned 4x, array orientation) for Sh2-240, Squid, North America and the blank field in the line that matters most for each.
# Methods:
# 1. NSNS DR0.2 order 6 tiles, block-averaged 4x4, app default stretch.
ps, ts = [], []
for s, ln in [("sh2-240", "halpha"), ("sh2-240", "sii"), ("squid", "oiii"), ("squid", "halpha"), ("nan", "halpha"), ("nan", "sii"), ("blank", "halpha"), ("blank", "sii")]:
    ps.append(disp(F[s][ln].reshape(256, 4, 256, 4).mean(axis=(1, 3)), ln, gain=3 if (s, ln) == ("squid", "oiii") else 1)); ts.append(f"{s} {ln}")
quick(ps, ts, "look_cells", ncols=4, size=2.6)

# ── cell 17 · run_twtx99g10w7qvx28mtxsafetng · succeeded ────────────────────────────────────────────
REL = 0.03
FINAL = {}
for slug in F:
    for ln in LINES:
        cl, rem = spike_clip(F[slug][ln], ABS_THR[ln], rel_thr=REL, iters=3, both=True)
        FINAL[(slug, ln)] = cl
pickle.dump(FINAL, open(CACHE / "final_clip.pkl", "wb"))

def roundtrip(planes, q, n=512):
    """Through the pack format: asinh codes per line, three lines stacked per tile, JPEG at quality q, back to rayleighs."""
    out = {ln: np.zeros_like(planes[ln], dtype=np.float32) for ln in LINES}; size = 0
    H = planes["halpha"].shape[0]
    for i in range(0, H, n):
        for j in range(0, H, n):
            codes = np.vstack([encode_line(planes[ln][i:i + n, j:j + n], ln) for ln in LINES])
            if q is None: dec = codes
            else:
                jb = jpeg_bytes(codes, q); size += len(jb); dec = np.asarray(Image.open(io.BytesIO(jb)))
            for k, ln in enumerate(LINES):
                out[ln][i:i + n, j:j + n] = decode_line(dec[k * n:(k + 1) * n], ln)
    return out, size

def sky_matrix(slug):
    """Linear map from (d row, d col) to (north, east) in arcsec, from Gaia positions in the cell."""
    z = np.load(SRC / f"{slug}.npz"); info = F[slug]["info"]
    ra, dec = z["gaia_ra"], z["gaia_dec"]
    p = hp.ang2pix(1 << 15, ra, dec, nest=True, lonlat=True).astype(np.int64); ins = (p >> 20) == info["cell5"]
    inner = p[ins] & ((1 << 20) - 1); x = np.zeros_like(inner); y = np.zeros_like(inner)
    for b in range(10):
        x |= ((inner >> (2 * b)) & 1) << b; y |= ((inner >> (2 * b + 1)) & 1) << b
    A = np.c_[1023 - x, y, np.ones(len(x))]
    dra = ((ra[ins] - info["ra"] + 180) % 360 - 180) * np.cos(np.radians(dec[ins]))
    n_ = np.linalg.lstsq(A, dec[ins] * 3600, rcond=None)[0][:2]; e_ = np.linalg.lstsq(A, dra * 3600, rcond=None)[0][:2]
    return np.array([n_, e_])
SKYM = {s: sky_matrix(s) for s in F}

def sky_view(img, slug, centre, fov_arcmin, out_px, order=1):
    """North-up, east-left view: bilinear sampling of the tile data, as the map draws it."""
    Minv = np.linalg.inv(SKYM[slug])                      # (north, east) arcsec -> (d row, d col)
    s = fov_arcmin * 60 / out_px
    v, u = np.mgrid[0:out_px, 0:out_px]
    north = (out_px / 2 - v - 0.5) * s; east = (out_px / 2 - u - 0.5) * s      # east to the left
    dr = Minv[0, 0] * north + Minv[0, 1] * east; dc = Minv[1, 0] * north + Minv[1, 1] * east
    return ndi.map_coordinates(img, [centre[0] + dr, centre[1] + dc], order=order, mode="nearest")

OWN = {"halpha": (1, 0.25, 0.2), "oiii": (0.25, 0.9, 1), "sii": (1, 0.6, 0.2)}
def colour(v, ln): return np.clip(v[..., None] * np.array(OWN[ln])[None, None, :], 0, 1)
print({s: np.round(SKYM[s], 2).tolist() for s in F})
print("pixels changed by the final clip, %:", {f"{s}/{ln}": round(float((FINAL[(s, ln)] != F[s][ln]).mean() * 100), 1) for s in F for ln in LINES})

# ── cell 18 · run_tdrq3tqc2wkkz30vtt49fk34cv · succeeded ────────────────────────────────────────────
NAMES = {"halpha": "Hydrogen-alpha", "oiii": "Oxygen III", "sii": "Sulfur II"}
OUT = Path("star-removal"); OUT.mkdir(exist_ok=True)
def sheet(path, title, grid, col_titles, row_titles, W=640, gap=16, top=92, left=14, head=44, dpi=200, note=None):
    """Pixel-exact contact sheet: grid[r][c] is an RGB array W x W drawn 1:1."""
    apply_figure_style(); plt.rcParams["savefig.bbox"] = "standard"
    nr, nc = len(grid), len(grid[0])
    Wpx = left * 2 + nc * W + (nc - 1) * gap; Hpx = top + nr * (W + head) + (56 if note else 14)
    fig = plt.figure(figsize=(Wpx / dpi, Hpx / dpi), dpi=dpi, facecolor="white")
    fig.text(left / Wpx, 1 - 34 / Hpx, title, fontsize=10, va="center", ha="left")
    for c, ct in enumerate(col_titles):
        fig.text((left + c * (W + gap)) / Wpx, 1 - 74 / Hpx, ct, fontsize=9, va="center", ha="left", color="#333333")
    for r in range(nr):
        y_top = top + r * (W + head)
        fig.text(left / Wpx, 1 - (y_top + head / 2) / Hpx, row_titles[r], fontsize=8, va="center", ha="left", color="#6B6B6B")
        for c in range(nc):
            ax = fig.add_axes([(left + c * (W + gap)) / Wpx, 1 - (y_top + head + W) / Hpx, W / Wpx, W / Hpx])
            ax.imshow(grid[r][c], interpolation="nearest", aspect="auto"); ax.set_axis_off()
    if note: fig.text(left / Wpx, 22 / Hpx, note, fontsize=7, va="center", ha="left", color="#6B6B6B")
    fig.savefig(path, dpi=dpi); res = check_figure(fig, str(path), final_width_in=Wpx / dpi, min_pt=7, pictures=False); plt.close(fig)
    return path

FIELD_VIEWS = {  # centre (row, col) in the cell, field of view in arcmin, brightness gain, title
    "veil": ((750, 150), 22, 1, "Veil, east (NGC 6992)"),
    "sh2-240": ((300, 620), 24, 1, "Sh2-240 (Simeis 147)"),
    "squid": ((620, 250), 26, 3, "Squid (Ou 4) in Sh2-129"),
    "nan": ((500, 600), 22, 1, "North America nebula"),
    "blank": ((500, 500), 22, 1, "Blank field, high galactic latitude"),
}
Q_NEW = 60
RT = {}
for slug in F:
    now, _ = roundtrip({ln: F[slug][ln] for ln in LINES}, None)
    new, _ = roundtrip({ln: FINAL[(slug, ln)] for ln in LINES}, Q_NEW)
    RT[slug] = (now, new)

# Shows: per test field, 22 to 26 arcmin north-up views at the map's finest level in three lines: the survey as the app shows it now, and with dots removed.
# Methods:
# 1. NSNS DR0.2 order 6 FITS tiles for the order 5 cell holding each field centre.
# 2. Now: survey values through the pack's 8-bit asinh codes, no JPEG. Dots removed: spike clip (pixel more than 0.3 R, 0.1 R for oxygen, or 3% above the highest or below the lowest of four 5 px line medians is set to that median; three passes), then the pack codes and JPEG quality 60.
# 3. Drawn north up and east left with bilinear sampling at about 2 arcsec per screen pixel, the app's default stretch per line (brightness gain 3 for the Squid) and each line's own app colour.
made = []
for slug, (ctr, fov, gain, title) in FIELD_VIEWS.items():
    now, new = RT[slug]
    grid = [[colour(disp(sky_view(v[ln], slug, ctr, fov, 640), ln, gain), ln) for v in (now, new)] for ln in LINES]
    made.append(sheet(OUT / f"sheet-{slug}.png", f"{title}: finest map level, {fov} arcmin across, north up",
                      grid, ["Now (survey tiles as they are)", "Dots removed"], [NAMES[ln] for ln in LINES],
                      note=f"App default brightness{' x3' if gain != 1 else ''}. Right column includes JPEG quality {Q_NEW} as a pack would."))
print(made)

# ── cell 19 · run_1gxage9gw2k7k7my9xcpb2qw6j · succeeded ────────────────────────────────────────────
made = []
# --- North America again with the brightness turned down so the panels are not saturated
slug = "nan"; ctr, fov, _, title = FIELD_VIEWS[slug]; now, new = RT[slug]
grid = [[colour(disp(sky_view(v[ln], slug, ctr, fov, 640), ln, 0.2), ln) for v in (now, new)] for ln in LINES]
made.append(sheet(OUT / "sheet-nan.png", f"{title}: finest map level, {fov} arcmin across, north up", grid,
                  ["Now (survey tiles as they are)", "Dots removed"], [NAMES[ln] for ln in LINES],
                  note=f"Brightness turned down to a fifth (the default saturates here). Right column includes JPEG quality {Q_NEW}."))

# --- smoothing on top: what was tried
# Shows: Veil hydrogen-alpha and Sh2-240 sulfur II: dots removed, plus a light blur, plus adaptive smoothing.
# Methods:
# 1. Dots removed as on the field sheets (no JPEG here).
# 2. Light blur: Gaussian, sigma 1 pixel (6.4 arcsec). Adaptive: four wavelet planes, each kept by 1 - noise floor / local energy, floor = 20th percentile of local energy in 128 px blocks.
# 3. Same north-up view, app default stretch and colours.
SM = {}
for slug, ln in [("veil", "halpha"), ("sh2-240", "sii"), ("sh2-240", "halpha")]:
    c = FINAL[(slug, ln)]; SM[(slug, ln)] = (c, ndi.gaussian_filter(c, 1.0), wiener_ms(c, strength=1.0)[0])
grid = [[colour(disp(sky_view(v, slug, FIELD_VIEWS[slug][0], FIELD_VIEWS[slug][1], 440), ln), ln) for v in SM[(slug, ln)]] for slug, ln in [("veil", "halpha"), ("sh2-240", "sii"), ("sh2-240", "halpha")]]
made.append(sheet(OUT / "sheet-smoothing.png", "Smoothing on top of dot removal (tested, not recommended)", grid,
                  ["Dots removed", "+ light blur", "+ adaptive smoothing"], ["Veil, hydrogen-alpha", "Sh2-240, sulfur II", "Sh2-240, hydrogen-alpha"], W=440,
                  note="Adaptive smoothing cleans bright filaments but flattens faint ones and leaves islands."))

# --- the downloaded packs (order 5): now against rebuilt
# Shows: Veil and Sh2-240 at the pack level (order 5, 13 arcsec pixels), 44 arcmin views: the v1 pack encoding against a rebuild from dot-removed tiles.
# Methods:
# 1. Packs now: 2x2 means of the survey's order 6 tiles, pack codes, JPEG quality 45 (the v1 release setting).
# 2. Rebuilt: 2x2 means of the dot-removed order 6 tiles, pack codes, JPEG quality 60.
# 3. North up, bilinear sampling, app default stretch and colours.
def sky_view5(img5, slug, ctr, fov, out_px):
    Minv = np.linalg.inv(SKYM[slug] * 2); s = fov * 60 / out_px
    v, u = np.mgrid[0:out_px, 0:out_px]; north = (out_px / 2 - v - 0.5) * s; east = (out_px / 2 - u - 0.5) * s
    return ndi.map_coordinates(img5, [ctr[0] / 2 - 0.25 + Minv[0, 0] * north + Minv[0, 1] * east, ctr[1] / 2 - 0.25 + Minv[1, 0] * north + Minv[1, 1] * east], order=1, mode="nearest")
P5 = {}
for slug in ["veil", "sh2-240"]:
    a, sa = roundtrip({ln: down2f(F[slug][ln]) for ln in LINES}, 45); b, sb = roundtrip({ln: down2f(FINAL[(slug, ln)]) for ln in LINES}, 60)
    P5[slug] = (a, b); print(slug, "order 5 tile KB: v1 setting", round(sa / 1024, 1), "rebuilt q60", round(sb / 1024, 1))
rowsdef = [("veil", "halpha", (700, 240)), ("veil", "sii", (700, 240)), ("sh2-240", "sii", (420, 560))]
grid = [[colour(disp(sky_view5(v[ln], slug, ctr, 44, 640), ln), ln) for v in P5[slug]] for slug, ln, ctr in rowsdef]
made.append(sheet(OUT / "sheet-packs-order5.png", "Downloaded packs, one level out: 44 arcmin across, north up", grid,
                  ["Packs now (v1, JPEG quality 45)", "Rebuilt from dot-removed tiles (quality 60)"], ["Veil, hydrogen-alpha", "Veil, sulfur II", "Sh2-240, sulfur II"],
                  note="Both columns are 2 x 2 means of the finest tiles, as the pack build makes them."))
print(made)

# ── cell 20 · run_cr10fzcngrngtg4nswsp16nmp4 · succeeded ────────────────────────────────────────────
import pandas as pd
# ---- 1. star peak against Gaia magnitude (survey and after the clip), 0.25 mag bins
HPF = {(s, ln): FINAL[(s, ln)] - fast_bg(FINAL[(s, ln)]) for s in ["blank", "sh2-240", "veil"] for ln in ["halpha", "sii"]}
rec = []
for slug in ["blank", "sh2-240", "veil"]:
    for ln in ["halpha", "sii"]:
        for lo4 in range(52, 72):
            lo = lo4 / 4
            c0 = cutouts(HP[(slug, ln)], F[slug]["stars"], lo, lo + 0.25); c1 = cutouts(HPF[(slug, ln)], F[slug]["stars"], lo, lo + 0.25)
            if len(c0) >= 20:
                rec.append(dict(field=slug, line=ln, g_mid=lo + 0.125, n=len(c0), peak_survey=float(np.median(c0, axis=0)[9:12, 9:12].max()), peak_clipped=float(np.median(c1, axis=0)[9:12, 9:12].max())))
PK = pd.DataFrame(rec); PK.round(3).to_csv(OUT / "star-peak-by-gaia-magnitude.csv", index=False)
print(PK[PK.line == "halpha"].pivot(index="g_mid", columns="field", values="peak_survey").round(2).to_string())
print(PK[PK.line == "halpha"].pivot(index="g_mid", columns="field", values="peak_clipped").round(2).to_string())

# ---- 2. ridge check: bright filament crests away from Gaia stars keep their value
rows = []
for slug, ln in [("veil", "halpha"), ("veil", "oiii"), ("veil", "sii"), ("sh2-240", "halpha"), ("sh2-240", "sii"), ("nan", "halpha"), ("nan", "sii")]:
    img, cl = F[slug][ln], FINAL[(slug, ln)]
    sm = ndi.gaussian_filter(img, 2.0); bright = (sm > np.percentile(sm, 95)) & COV[slug]
    st = F[slug]["stars"]; m = np.zeros((1024, 1024), bool); m[np.clip(st[:, 0].astype(int), 0, 1023), np.clip(st[:, 1].astype(int), 0, 1023)] = True
    away = bright & ~ndi.binary_dilation(m, iterations=2)
    r = cl[away] / img[away]
    blk0 = img.reshape(16, 64, 16, 64).mean(axis=(1, 3)); blk1 = cl.reshape(16, 64, 16, 64).mean(axis=(1, 3))
    rows.append(dict(field=slug, line=ln, bright_px_away_from_stars=int(away.sum()), ratio_median=float(np.median(r)), ratio_p1=float(np.percentile(r, 1)), ratio_p99=float(np.percentile(r, 99)),
                     changed_pct=float((cl != img).mean() * 100), block_change_median_R=float(np.median(blk1 - blk0)), block_change_worst_R=float((blk1 - blk0).min()), block_median_R=float(np.median(blk0))))
RIDGE = pd.DataFrame(rows); RIDGE.round(4).to_csv(OUT / "clip-checks.csv", index=False); print(RIDGE.round(3).to_string())

# ---- 3. sizes with the final clip
rows = []
for vname, fn in {"survey": lambda s, ln: F[s][ln], "dots removed": lambda s, ln: FINAL[(s, ln)]}.items():
    for order in (6, 5):
        for q in (45, 60, 75):
            sz = []
            for s in F:
                planes = {ln: (fn(s, ln) if order == 6 else down2f(fn(s, ln))) for ln in LINES}
                sz.append(roundtrip(planes, q)[1] / (4 if order == 6 else 1))
            rows.append(dict(variant=vname, order=order, quality=q, kb_per_tile=float(np.mean(sz) / 1024)))
SZ = pd.DataFrame(rows); SZ.round(1).to_csv(OUT / "tile-sizes.csv", index=False)
print(SZ.pivot_table(index=["variant", "order"], columns="quality", values="kb_per_tile").round(1).to_string())

# ── cell 21 · run_cxebm9ghj5jy07x91q49y41xz1 · succeeded ────────────────────────────────────────────
apply_figure_style(); plt.rcParams["savefig.bbox"] = "tight"
fig, axes = plt.subplots(1, 2, figsize=(7.2, 3.0), sharey=True)
for ax, col, ttl in zip(axes, ["peak_survey", "peak_clipped"], ["Survey tiles: faint stars left in", "After dot removal"]):
    for f in labels:
        g = d[d.field == f]
        ax.plot(g.g_mid, g[col], marker=mk[f], ms=3, lw=1.2, color=cols[f], label=labels[f])
    ax.axvline(16.0, color="#6B6B6B", lw=0.8, ls="--")
    ax.set_title(ttl); ax.set_xlabel("Gaia G magnitude of the star"); ax.margins(0.04)
axes[0].set_ylabel("Median peak at the star (rayleighs)")
axes[0].annotate("survey's own star\nsubtraction stops here", xy=(16.0, 13.2), xytext=(13.05, 12.2), fontsize=8, color="#6B6B6B", arrowprops=dict(arrowstyle="-", color="#6B6B6B", lw=0.6))
axes[1].legend(loc="upper left", bbox_to_anchor=(0.02, 0.98))
# Shows: Star dots by magnitude: two line panels, Gaia G magnitude across, median hydrogen-alpha peak at the star up, for Sh2-240 (circles), Veil (squares) and the blank field (triangles); left = survey tiles, right = after dot removal. Left peaks jump from under 2.3 R below G 16 to 11.2-14.6 R just past it (Sh2-240 and blank).
# Changed: shorter left title, legend in the right panel instead of labels at the line ends.
# Methods:
# 1. NSNS DR0.2 order 6 hydrogen-alpha tiles for three test cells, minus a coarse background (median of 4x4 block medians over 36 px).
# 2. Gaia DR3 stars (VizieR I/355) inside each cell, grouped in 0.25 magnitude bins with at least 20 stars.
# 3. Per bin: median 21 px cut-out centred on the stars, then the highest value in its central 3x3 pixels.
# 4. Right panel: the same after the spike clip (0.3 R or 3% above or below four 5 px line medians, three passes).
p = OUT / "chart-star-peak-by-magnitude.png"
fig.savefig(p); check_figure(fig, str(p), final_width_in=7.2, min_pt=7, pictures=False); plt.close(fig)
# copy deliverables for the project library
import shutil
DEST = Path("/mnt/project-files/sky-map/star-removal"); DEST.mkdir(parents=True, exist_ok=True)
for f in sorted(OUT.iterdir()):
    shutil.copy(f, DEST / f.name)
print(sorted(x.name for x in DEST.iterdir()))

