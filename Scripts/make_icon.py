#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""Lid Accordion — 黑白极简应用图标生成脚本（macOS）。

用法：
    python3 Scripts/make_icon.py

产物（全部在图标写作用域内）：
    Artwork/AppIcon-1024.png      1024×1024 RGBA 母版
    Artwork/AppIcon.iconset/      16/32/128/256/512 × 1x/2x 共 10 张 PNG
    Artwork/icon-preview.png      512/256/128/64/32/16 审阅拼图（中性色）
    Resources/AppIcon.icns        由 iconutil 打包的 ICNS

设计语言（黑白极简 / Monochrome Geometric）：
    与重做后的界面一致 —— 白底、黑色舞台、白色/灰色几何手风琴、黑白钢琴键、系统无衬线字体。
    图标 = 黑色圆角舞台（superellipse，n=5）+ 中央白色/灰色粗线条几何手风琴：
      · 两翼：白色圆角琴箱（左：3×4 黑色低音珠扣；右：黑色圆形格栅 + 三枚音栓 + 黑白钢琴键）
      · 风箱：白/浅灰交替的折纸风箱，锯齿上下沿 + 黑色折痕
      · 纯黑白灰，无酒红/金色、无音符、无星芒、无装饰纹理、无文字
    全部图形由代码绘制（Pillow + numpy），3× 超采样后 Lanczos 缩小；固定随机种子，可重复运行。

依赖：Python 3、Pillow、numpy；macOS 的 iconutil（位于 /usr/bin/iconutil）。
"""

from __future__ import annotations

import argparse
import math
import shutil
import subprocess
from pathlib import Path

import numpy as np
from PIL import Image, ImageChops, ImageDraw, ImageFilter, ImageFont

ROOT = Path(__file__).resolve().parent.parent
ARTWORK_DIR = ROOT / "Artwork"
RESOURCES_DIR = ROOT / "Resources"
ICONSET_DIR = ARTWORK_DIR / "AppIcon.iconset"
MASTER_PATH = ARTWORK_DIR / "AppIcon-1024.png"
PREVIEW_PATH = ARTWORK_DIR / "icon-preview.png"
ICNS_PATH = ROOT / "Resources" / "AppIcon.icns"

W = 1024
SS = 3                # supersampling factor
S = W * SS
SEED = 20261228

# ---------------------------------------------------------------- fonts ----
# 预览拼图：拉丁/数字用 Avenir Next，中文用 Hiragino Sans GB 逐字混排（避免豆腐块）。
AVENIR = "/System/Library/Fonts/Avenir Next.ttc"
HIRAGINO = "/System/Library/Fonts/Hiragino Sans GB.ttc"
GEORGIA = "/System/Library/Fonts/Supplemental/Georgia.ttf"

# ---------------------------------------------------------------- palette ---
INK = "#0C0C0C"          # buttons, grille, keys, hard details

# ---------------------------------------------------------------- layout ---
TILE_HALF = 412.0
TILE_N = 5.0

# 手风琴整体（1024 设计坐标）：x 140..884（宽 744），y 284..740（高 456），居中于 (512, 512)
LEFT_BOX = (140, 284, 352, 740)
RIGHT_BOX = (672, 284, 884, 740)
BOX_RADIUS = 48.0

BELLOWS = (360, 326, 664, 698)   # x0, y_base_top, x1, y_base_bottom（锯齿再向外 30px）
BELLOWS_ZIG = 24.0
BELLOWS_FOLDS = 6
BELLOWS_GAP = 8.0                # 琴箱与风箱之间的黑色留缝

BASS_COLS = [188.0, 246.0, 304.0]
BASS_ROWS = [414.5, 479.5, 544.5, 609.5]
BASS_R = 20.5

GRILLE_CX, GRILLE_CY, GRILLE_R = 778.0, 448.0, 88.0
PIANO_CX, PIANO_TOP, PIANO_W, PIANO_H = 778.0, 596.0, 154.0, 64.0

# 结构自检：风箱与两翼之间保持 8px 黑色留缝
assert BELLOWS[0] - LEFT_BOX[2] == BELLOWS_GAP and RIGHT_BOX[0] - BELLOWS[2] == BELLOWS_GAP


# ============================================================ color utils ==
def col(c) -> np.ndarray:
    """Hex string / array → float32 RGB in [0, 1]."""
    if isinstance(c, str):
        h = c.lstrip("#")
        return np.array([int(h[i:i + 2], 16) for i in (0, 2, 4)], dtype=np.float32) / 255.0
    return np.asarray(c, dtype=np.float32)


def to255(arr) -> np.ndarray:
    return np.clip(np.asarray(arr, dtype=np.float32) * 255.0 + 0.5, 0.0, 255.0).astype(np.uint8)


def rgb255(c):
    if isinstance(c, str):
        return tuple(int(round(float(v))) for v in col(c) * 255.0)
    return tuple(int(round(float(v) * 255.0)) for v in c)


def smoothstep(e0: float, e1: float, x):
    t = np.clip((x - e0) / (e1 - e0), 0.0, 1.0)
    return t * t * (3.0 - 2.0 * t)


def eval_stops(t, stops):
    """Interpolate color stops [(pos, hex_or_rgb), ...] over array t."""
    ts = np.array([s[0] for s in stops], dtype=np.float32)
    cs = np.stack([col(s[1]) for s in stops])
    out = np.empty(t.shape + (3,), dtype=np.float32)
    for k in range(3):
        out[..., k] = np.interp(t, ts, cs[:, k])
    return out


def lin_grad(w: int, h: int, stops, p0=(0.0, 0.0), p1=(1.0, 1.0)) -> np.ndarray:
    """Linear gradient in normalized local coordinates; returns float (h, w, 3)."""
    xs = (np.arange(w, dtype=np.float32) + 0.5) / w
    ys = (np.arange(h, dtype=np.float32) + 0.5) / h
    X, Y = np.meshgrid(xs, ys)
    dx, dy = p1[0] - p0[0], p1[1] - p0[1]
    t = ((X - p0[0]) * dx + (Y - p0[1]) * dy) / (dx * dx + dy * dy)
    return eval_stops(np.clip(t, 0.0, 1.0), stops)


# ============================================================ mask helpers =
def P(v: float) -> int:
    return int(round(float(v) * SS))


def rounded_mask(w: int, h: int, radius: float) -> Image.Image:
    m = Image.new("L", (w, h), 0)
    ImageDraw.Draw(m).rounded_rectangle([0, 0, w - 1, h - 1], radius=int(round(radius)), fill=255)
    return m


def ellipse_mask(w: int, h: int, cx: float, cy: float, rx: float, ry: float,
                 angle_deg: float = 0.0) -> Image.Image:
    """Anti-aliased ellipse coverage mask in local pixel units (analytic AA)."""
    ys, xs = np.mgrid[0:h, 0:w].astype(np.float32) + 0.5
    a = math.radians(angle_deg)
    ca, sa = math.cos(a), math.sin(a)
    dx, dy = xs - cx, ys - cy
    xr = dx * ca + dy * sa
    yr = -dx * sa + dy * ca
    q = np.sqrt((xr / max(rx, 1e-3)) ** 2 + (yr / max(ry, 1e-3)) ** 2)
    dist = (1.0 - q) * min(rx, ry)
    return Image.fromarray(to255(np.clip(dist + 0.5, 0.0, 1.0)), "L")


def paste_rgb_ss(canvas: Image.Image, x_ss: int, y_ss: int, arr: np.ndarray, mask=None):
    img = Image.fromarray(to255(arr), "RGB")
    if mask is None:
        canvas.paste(img, (int(x_ss), int(y_ss)))
    else:
        canvas.paste(img, (int(x_ss), int(y_ss)), mask)


def paste_rr_grad(canvas: Image.Image, box, radius: float, stops, p0=(0.08, 0.0), p1=(0.92, 1.0)):
    x0, y0, x1, y1 = box
    lw, lh = P(x1 - x0), P(y1 - y0)
    arr = lin_grad(lw, lh, stops, p0=p0, p1=p1)
    canvas.paste(Image.fromarray(to255(arr)), (P(x0), P(y0)), rounded_mask(lw, lh, radius * SS))


def paste_flat_rr(canvas: Image.Image, box, radius: float, color: str, pad: float = 2.0):
    x0, y0, x1, y1 = box
    px0, py0 = P(x0 - pad), P(y0 - pad)
    lw, lh = P(x1 - x0 + 2 * pad), P(y1 - y0 + 2 * pad)
    arr = np.empty((lh, lw, 3), dtype=np.float32)
    arr[:] = col(color)
    mask = Image.new("L", (lw, lh), 0)
    ImageDraw.Draw(mask).rounded_rectangle(
        [P(pad), P(pad), P(x1 - x0 + pad) - 1, P(y1 - y0 + pad) - 1],
        radius=int(round(radius * SS)), fill=255)
    paste_rgb_ss(canvas, px0, py0, arr, mask)


def paste_poly_grad(canvas: Image.Image, pts, stops, p0=(0.0, 0.0), p1=(0.0, 1.0), pad: float = 2.0):
    xs = [p[0] for p in pts]
    ys = [p[1] for p in pts]
    bx0, by0, bx1, by1 = min(xs) - pad, min(ys) - pad, max(xs) + pad, max(ys) + pad
    x0, y0 = P(bx0), P(by0)
    lw, lh = P(bx1) - x0, P(by1) - y0
    m = Image.new("L", (lw, lh), 0)
    ImageDraw.Draw(m).polygon([(P(px) - x0, P(py) - y0) for px, py in pts], fill=255)
    arr = lin_grad(lw, lh, stops, p0=p0, p1=p1)
    paste_rgb_ss(canvas, x0, y0, arr, m)


def paste_flat_poly(canvas: Image.Image, pts, color: str, pad: float = 2.0):
    xs = [p[0] for p in pts]
    ys = [p[1] for p in pts]
    bx0, by0, bx1, by1 = min(xs) - pad, min(ys) - pad, max(xs) + pad, max(ys) + pad
    x0, y0 = P(bx0), P(by0)
    lw, lh = P(bx1) - x0, P(by1) - y0
    m = Image.new("L", (lw, lh), 0)
    ImageDraw.Draw(m).polygon([(P(px) - x0, P(py) - y0) for px, py in pts], fill=255)
    arr = np.empty((lh, lw, 3), dtype=np.float32)
    arr[:] = col(color)
    paste_rgb_ss(canvas, x0, y0, arr, m)


def paste_disc(canvas: Image.Image, cx: float, cy: float, r: float, color: str, pad: float = 2.5):
    x0, y0 = P(cx - r - pad), P(cy - r - pad)
    lw = P(2 * (r + pad))
    mask = ellipse_mask(lw, lw, P(cx) - x0, P(cy) - y0, r * SS, r * SS, 0.0)
    arr = np.empty((lw, lw, 3), dtype=np.float32)
    arr[:] = col(color)
    paste_rgb_ss(canvas, x0, y0, arr, mask)


def paste_disc_grad(canvas: Image.Image, cx: float, cy: float, r: float, stops,
                    hl=(-0.28, -0.32), r0: float = 0.6, r_scale: float = 1.35, pad: float = 3.0):
    x0, y0 = P(cx - r - pad), P(cy - r - pad)
    lw = P(2 * (r + pad))
    mask = ellipse_mask(lw, lw, P(cx) - x0, P(cy) - y0, r * SS, r * SS, 0.0)
    ys, xs = np.mgrid[0:lw, 0:lw].astype(np.float32) + 0.5
    d = np.hypot(xs - (P(cx) - x0 + hl[0] * r * SS), ys - (P(cy) - y0 + hl[1] * r * SS))
    t = np.clip((d - r0 * SS) / max(1e-6, (r * r_scale - r0) * SS), 0.0, 1.0)
    arr = eval_stops(t, stops)
    paste_rgb_ss(canvas, x0, y0, arr, mask)


def paste_ring(canvas: Image.Image, cx: float, cy: float, r_out: float, r_in: float, color: str, pad: float = 2.5):
    x0, y0 = P(cx - r_out - pad), P(cy - r_out - pad)
    lw = P(2 * (r_out + pad))
    c = (P(cx) - x0, P(cy) - y0)
    mo = ellipse_mask(lw, lw, c[0], c[1], r_out * SS, r_out * SS, 0.0)
    mi = ellipse_mask(lw, lw, c[0], c[1], r_in * SS, r_in * SS, 0.0)
    mask = ImageChops.subtract(mo, mi)
    arr = np.empty((lw, lw, 3), dtype=np.float32)
    arr[:] = col(color)
    paste_rgb_ss(canvas, x0, y0, arr, mask)


# ============================================================ squircle =====
def squircle_coverage(half: float, n: float = TILE_N, cx: float = 512.0, cy: float = 512.0,
                      size: int = W) -> np.ndarray:
    """Anti-aliased coverage of |x/a|^n + |y/b|^n <= 1 (squircle ≈ Apple continuous corner)."""
    xs = np.arange(size, dtype=np.float32) + 0.5
    X, Y = np.meshgrid(xs, xs)
    a = np.abs(X - cx) / half
    b = np.abs(Y - cy) / half
    f = a ** n + b ** n
    gx = n * (a ** (n - 1.0)) / half
    gy = n * (b ** (n - 1.0)) / half
    g = np.sqrt(gx * gx + gy * gy) + 1e-6
    d = (f - 1.0) / g  # approximate signed distance (px, positive outside)
    return np.clip(0.5 - d, 0.0, 1.0).astype(np.float32)


# ============================================================ background ===
def build_background() -> np.ndarray:
    """Black 'stage' tile: near-black diagonal gradient + soft top-left sheen + vignette."""
    xs = (np.arange(W, dtype=np.float32) + 0.5) / W
    ys = (np.arange(W, dtype=np.float32) + 0.5) / W
    X, Y = np.meshgrid(xs, ys)
    t = np.clip((X + Y) * 0.5, 0.0, 1.0)
    bg = eval_stops(t, [
        (0.00, "#2A2A2A"), (0.20, "#1D1D1D"), (0.46, "#131313"), (0.74, "#0C0C0C"), (1.00, "#060606"),
    ])
    # soft stage light behind the instrument (subtle; not a decoration)
    d = np.hypot((X - 0.5) / 0.52, (Y - 0.5) / 0.46)
    bg += (col("#323232") - bg) * (0.34 * np.exp(-(d / 0.64) ** 2))[..., None]
    # top-left lacquer sheen
    sh = np.exp(-(((X - 0.16) / 0.42) ** 2 + ((Y - 0.08) / 0.32) ** 2))
    bg += (col("#FFFFFF") - bg) * (0.050 * sh)[..., None]
    # vignette
    r = np.hypot((X - 0.5) / 0.5, (Y - 0.5) / 0.5) / math.sqrt(2.0)
    bg *= (1.0 - 0.24 * smoothstep(0.42, 1.02, r))[..., None]
    return np.clip(bg, 0.0, 1.0)


# ============================================================ glyph ========
def draw_bellows(canvas: Image.Image):
    """Pleated paper bellows: alternating white / light-gray folds with zigzag top & bottom."""
    x0, y0, x1, y1 = BELLOWS
    zig = BELLOWS_ZIG
    n = BELLOWS_FOLDS
    fw = (x1 - x0) / n
    for i in range(n):
        xa = x0 + i * fw
        xb = xa + fw
        if i % 2 == 0:
            top_l, top_r = y0, y0 + zig
            bot_l, bot_r = y1, y1 - zig
            stops = [(0.00, "#FFFFFF"), (0.42, "#F9F9F9"), (0.78, "#EDEDED"), (1.00, "#E0E0E0")]
        else:
            top_l, top_r = y0 + zig, y0
            bot_l, bot_r = y1 - zig, y1
            stops = [(0.00, "#D9D9D9"), (0.42, "#C8C8C8"), (0.78, "#B6B6B6"), (1.00, "#A5A5A5")]
        pts = [(xa, top_l), (xb, top_r), (xb, bot_r), (xa, bot_l)]
        paste_poly_grad(canvas, pts, stops, p0=(0.0, 0.0), p1=(0.0, 1.0), pad=1.5)
    # crisp black crease lines on the fold boundaries
    d = ImageDraw.Draw(canvas)
    for i in range(1, n):
        xb = x0 + i * fw
        if i % 2 == 1:
            yt, yb = y0 + zig, y1 - zig
        else:
            yt, yb = y0, y1
        d.line([(P(xb), P(yt)), (P(xb), P(yb))], fill=INK, width=max(1, P(6.0)))


def draw_box(canvas: Image.Image, box):
    """White rounded end-box with a subtle lacquer gradient."""
    x0, y0, x1, y1 = box
    lw, lh = P(x1 - x0), P(y1 - y0)
    arr = lin_grad(lw, lh, [
        (0.00, "#FFFFFF"), (0.38, "#FCFCFC"), (0.72, "#F2F2F2"), (1.00, "#E3E3E3"),
    ], p0=(0.10, 0.0), p1=(0.90, 1.0))
    U = ((np.arange(lw, dtype=np.float32) + 0.5) / lw)[None, :]
    V = ((np.arange(lh, dtype=np.float32) + 0.5) / lh)[:, None]
    arr += (col("#FFFFFF") - arr) * (0.40 * np.exp(-(((U - 0.16) / 0.42) ** 2 + ((V - 0.07) / 0.22) ** 2)))[..., None]
    arr *= (1.0 - 0.055 * smoothstep(0.45, 1.05, 0.55 * U + 0.55 * V))[..., None]
    arr *= (0.965 + 0.035 * smoothstep(0.0, 0.05, np.minimum(U, 1.0 - U)))[..., None]
    canvas.paste(Image.fromarray(to255(np.clip(arr, 0.0, 1.0))), (P(x0), P(y0)),
                 rounded_mask(lw, lh, BOX_RADIUS * SS))


def draw_bass_buttons(canvas: Image.Image):
    hollow = {(1, 1), (2, 0)}
    for r, yy in enumerate(BASS_ROWS):
        for c, xx in enumerate(BASS_COLS):
            if (r, c) in hollow:
                paste_ring(canvas, xx, yy, BASS_R, BASS_R * 0.46, INK)
            else:
                paste_disc(canvas, xx, yy, BASS_R, INK)


def draw_grille(canvas: Image.Image, cx: float, cy: float, R: float = GRILLE_R):
    """Black circular grille on the white box: white bezel, rings, 12 spokes and a rosette."""
    d = ImageDraw.Draw(canvas)
    paste_disc_grad(canvas, cx, cy, R, [
        (0.00, "#212121"), (0.55, "#121212"), (1.00, "#070707"),
    ], hl=(-0.26, -0.30), r0=2.0, r_scale=1.25)
    # outer white bezel ring
    rr = R - 8.0
    d.ellipse([P(cx - rr), P(cy - rr), P(cx + rr), P(cy + rr)], outline="#FFFFFF", width=max(1, P(7.4)))
    # concentric rings
    r_mid, r_in = 0.65 * R, 0.42 * R
    d.ellipse([P(cx - r_mid), P(cy - r_mid), P(cx + r_mid), P(cy + r_mid)], outline="#F5F5F5", width=max(1, P(5.2)))
    d.ellipse([P(cx - r_in), P(cy - r_in), P(cx + r_in), P(cy + r_in)], outline="#EAEAEA", width=max(1, P(4.4)))
    # 12 spokes
    r1, r2 = 0.17 * R, R - 12.5
    for k in range(12):
        a = math.radians(k * 30.0)
        d.line([(P(cx + math.cos(a) * r1), P(cy + math.sin(a) * r1)),
                (P(cx + math.cos(a) * r2), P(cy + math.sin(a) * r2))],
               fill="#FFFFFF", width=max(1, P(5.6)))
    # center rosette with black hole
    r_ros = 0.245 * R
    paste_disc(canvas, cx, cy, r_ros, "#FFFFFF")
    paste_disc(canvas, cx, cy, 0.095 * R, INK)


def draw_piano(canvas: Image.Image, cx: float, top: float, w: float = PIANO_W, h: float = PIANO_H):
    """Black key-strip with 7 white keys and 5 black keys (negative keyboard)."""
    x0, x1 = cx - w / 2.0, cx + w / 2.0
    y0, y1 = top, top + h
    # black backing strip
    lw, lh = P(w), P(h)
    arr = lin_grad(lw, lh, [(0.0, "#242424"), (0.32, "#121212"), (1.0, "#090909")], p0=(0.1, 0.0), p1=(0.9, 1.0))
    canvas.paste(Image.fromarray(to255(arr)), (P(x0), P(y0)), rounded_mask(lw, lh, 11.0 * SS))
    # white keys
    n = 7
    pad_x, pad_top, pad_bot = 7.0, 7.0, 7.0
    wx0, wx1 = x0 + pad_x, x1 - pad_x
    pitch = (wx1 - wx0) / n
    gap = 2.8
    ky0, ky1 = y0 + pad_top, y1 - pad_bot
    key_h = ky1 - ky0
    for i in range(n):
        ka = wx0 + i * pitch + gap / 2.0
        kb = wx0 + (i + 1) * pitch - gap / 2.0
        kw, kh = P(kb - ka), P(key_h)
        g = lin_grad(kw, kh, [(0.0, "#FFFFFF"), (0.50, "#F9F9F9"), (0.82, "#EBEBEB"), (1.0, "#D7D7D7")],
                     p0=(0.0, 0.0), p1=(0.0, 1.0))
        U = ((np.arange(kw, dtype=np.float32) + 0.5) / kw)[None, :]
        g *= (1.0 - 0.07 * U)[..., None]
        canvas.paste(Image.fromarray(to255(np.clip(g, 0.0, 1.0))), (P(ka), P(ky0)), rounded_mask(kw, kh, 2.6 * SS))
    # black keys (C#, D#, F#, G#, A#)
    for i in (0, 1, 3, 4, 5):
        ba = wx0 + (i + 0.68) * pitch
        bb = ba + 0.58 * pitch
        bh = key_h * 0.58
        kw, kh = P(bb - ba), P(bh)
        g = lin_grad(kw, kh, [(0.0, "#3C3C3C"), (0.30, "#1B1B1B"), (1.0, "#090909")], p0=(0.0, 0.0), p1=(0.0, 1.0))
        canvas.paste(Image.fromarray(to255(g)), (P(ba), P(ky0)), rounded_mask(kw, kh, 2.5 * SS))


def draw_accordion(canvas: Image.Image):
    draw_bellows(canvas)
    draw_box(canvas, LEFT_BOX)
    draw_box(canvas, RIGHT_BOX)
    draw_bass_buttons(canvas)
    draw_grille(canvas, GRILLE_CX, GRILLE_CY, GRILLE_R)
    draw_piano(canvas, PIANO_CX, PIANO_TOP, PIANO_W, PIANO_H)


# ============================================================ post-process =
def post_process(art: np.ndarray) -> np.ndarray:
    H, Wd = art.shape[:2]
    xs = (np.arange(Wd, dtype=np.float32) + 0.5) / Wd
    ys = (np.arange(H, dtype=np.float32) + 0.5) / H
    X, Y = np.meshgrid(xs, ys)

    # gentle top-left lacquer sheen
    sheen = np.exp(-(((X - 0.16) / 0.42) ** 2 + ((Y - 0.08) / 0.34) ** 2))
    art = art + (col("#FFFFFF") - art) * (0.030 * sheen)[..., None]
    # vignette
    r = np.hypot((X - 0.5) / 0.5, (Y - 0.5) / 0.5) / math.sqrt(2.0)
    art = art * (1.0 - 0.14 * smoothstep(0.45, 1.02, r))[..., None]
    art = np.clip(art, 0.0, 1.0)

    # dithering only (sub-LSB noise to avoid gradient banding; no visible texture)
    rng = np.random.default_rng(SEED + 3)
    art = art + rng.normal(0.0, 0.0016, (H, Wd, 1)).astype(np.float32)
    art = np.clip(art, 0.0, 1.0)

    # directional factor: 0 at top-left → 1 at bottom-right
    t = np.clip(((X - 0.5) + (Y - 0.5)) * 0.5 + 0.5, 0.0, 1.0)

    # tile rim: cool silver highlight on the upper-left, fading around the edge
    rim = np.clip(squircle_coverage(TILE_HALF) - squircle_coverage(TILE_HALF - 2.8), 0.0, 1.0)
    rim_col = eval_stops(t, [(0.00, "#FFFFFF"), (0.48, "#CBCBCB"), (1.00, "#797979")])
    rim_a = rim * (0.40 - 0.31 * smoothstep(0.14, 0.95, t))
    art = art * (1.0 - rim_a[..., None]) + rim_col * rim_a[..., None]

    # thin dark outer edge for a crisp silhouette
    edge = np.clip(squircle_coverage(TILE_HALF) - squircle_coverage(TILE_HALF - 1.3), 0.0, 1.0) * 0.42
    art = art * (1.0 - edge[..., None])

    return np.clip(art, 0.0, 1.0)


def compose_icon(tile: np.ndarray) -> Image.Image:
    cov = squircle_coverage(TILE_HALF)
    H, Wd = cov.shape
    L = Image.fromarray((cov * 255.0 + 0.5).astype(np.uint8), "L")

    def shift_mask(im: Image.Image, dx: int, dy: int) -> Image.Image:
        out = Image.new("L", im.size, 0)
        out.paste(im, (dx, dy))
        return out

    def blurred(dx: int, dy: int, radius: float) -> np.ndarray:
        im = shift_mask(L, dx, dy).filter(ImageFilter.GaussianBlur(radius))
        return np.asarray(im, dtype=np.float32) / 255.0

    broad = blurred(0, 22, 28) * 0.50
    contact = blurred(0, 9, 10) * 0.36
    shadow_a = np.clip(broad + contact * (1.0 - broad), 0.0, 0.82)
    shadow_col = col("#000000")

    out_a = cov + shadow_a * (1.0 - cov)
    out_rgb = (tile * cov[..., None] + shadow_col * (shadow_a * (1.0 - cov))[..., None]) / np.maximum(out_a, 1e-6)[..., None]

    rgba = np.zeros((H, Wd, 4), dtype=np.uint8)
    rgba[..., :3] = to255(np.clip(out_rgb, 0.0, 1.0))
    rgba[..., 3] = np.clip(out_a * 255.0 + 0.5, 0.0, 255.0).astype(np.uint8)
    return Image.fromarray(rgba, "RGBA")


def render_master() -> Image.Image:
    bg = build_background()
    canvas = Image.fromarray(to255(bg), "RGB").resize((S, S), Image.Resampling.BICUBIC).convert("RGB")
    draw_accordion(canvas)
    art = np.asarray(canvas.resize((W, W), Image.Resampling.LANCZOS), dtype=np.float32) / 255.0
    tile = post_process(art)
    return compose_icon(tile)


# ============================================================ typography ===
def _font(path: str, size: int, index: int = 0):
    try:
        return ImageFont.truetype(path, size, index=index)
    except Exception:
        try:
            return ImageFont.truetype(GEORGIA, size)
        except Exception:
            return ImageFont.load_default()


def tracked_text(draw: ImageDraw.ImageDraw, x: float, baseline_y: float, text: str, font, fill,
                 tracking: float = 0.0, anchor: str = "left") -> float:
    widths = [draw.textlength(ch, font=font) for ch in text]
    total = sum(widths) + tracking * max(0, len(text) - 1)
    if anchor == "center":
        x -= total / 2.0
    elif anchor == "right":
        x -= total
    cur = x
    for ch, w in zip(text, widths):
        draw.text((cur, baseline_y), ch, font=font, fill=fill, anchor="ls")
        cur += w + tracking
    return total


def is_cjk(ch: str) -> bool:
    o = ord(ch)
    return ((0x2E80 <= o <= 0x9FFF) or (0x3000 <= o <= 0x303F) or
            (0xF900 <= o <= 0xFAFF) or (0xFF00 <= o <= 0xFFEF) or (0x20000 <= o <= 0x2FA1F))


def mixed_text(draw: ImageDraw.ImageDraw, x: float, baseline_y: float, text: str, latin_font, cjk_font,
               fill, tracking: float = 0.0, anchor: str = "left") -> float:
    """Draw Latin + CJK text with per-script fonts (avoids tofu when the Latin face lacks CJK glyphs)."""
    glyphs = []
    for ch in text:
        use_cjk = is_cjk(ch) or ch in "→"
        f = cjk_font if use_cjk else latin_font
        glyphs.append((ch, f, draw.textlength(ch, font=f)))
    total = sum(w for _, _, w in glyphs) + tracking * max(0, len(glyphs) - 1)
    if anchor == "center":
        x -= total / 2.0
    elif anchor == "right":
        x -= total
    cur = x
    for ch, f, w in glyphs:
        draw.text((cur, baseline_y), ch, font=f, fill=fill, anchor="ls")
        cur += w + tracking
    return total


# ============================================================ preview sheet
def make_preview(master: Image.Image, out_path: Path):
    PW, PH = 1600, 1250
    rng = np.random.default_rng(SEED + 7)
    xs = (np.arange(PW, dtype=np.float32) + 0.5) / PW
    ys = (np.arange(PH, dtype=np.float32) + 0.5) / PH
    X, Y = np.meshgrid(xs, ys)
    # neutral gallery wall
    bg = eval_stops(np.clip(0.45 * X + 0.55 * Y, 0.0, 1.0),
                    [(0.0, "#F9F9F9"), (0.42, "#F3F3F3"), (0.78, "#EDEDED"), (1.0, "#E5E5E5")])
    bg += (col("#FFFFFF") - bg) * (0.40 * np.exp(-(((X - 0.18) / 0.48) ** 2 + ((Y - 0.10) / 0.38) ** 2)))[..., None]
    rr = np.hypot((X - 0.5) / 0.64, (Y - 0.5) / 0.64)
    bg *= (1.0 - 0.08 * smoothstep(0.55, 1.05, rr))[..., None]
    bg += rng.normal(0.0, 0.0040, (PH, PW, 1)).astype(np.float32)
    lo = rng.normal(0.0, 1.0, (34, 44)).astype(np.float32)
    lo = np.asarray(Image.fromarray(lo).resize((PW, PH), Image.Resampling.BICUBIC))[..., None]
    bg += lo * 0.0045
    img = Image.fromarray(to255(np.clip(bg, 0.0, 1.0)), "RGB").convert("RGBA")

    def soft_shadow(box, radius, dy=12, blur=22, alpha=34):
        nonlocal img
        m = Image.new("L", (PW, PH), 0)
        ImageDraw.Draw(m).rounded_rectangle([box[0], box[1] + dy, box[2], box[3] + dy], radius=radius, fill=alpha)
        m = m.filter(ImageFilter.GaussianBlur(blur))
        lay = Image.new("RGBA", (PW, PH), (18, 18, 18, 0))
        lay.putalpha(m)
        img = Image.alpha_composite(img, lay)

    def icons_for(s: int) -> Image.Image:
        return master.resize((s, s), Image.Resampling.LANCZOS)

    # ---------------- fonts (Avenir Next for Latin, Hiragino Sans GB for CJK)
    def L(size, idx=5):
        return _font(AVENIR, size, idx)

    def H(size, bold=False):
        return _font(HIRAGINO, size, 2 if bold else 0)

    f_cn_title = H(58, True)
    f_en_title = L(24, 2)
    f_sub_lat, f_sub_cjk = L(15, 5), H(14)
    f_lat_label, f_cjk_label = L(11, 2), H(12, True)
    f_lat_body, f_cjk_body = L(13, 5), H(13)
    f_demi = L(15, 2)
    f_demi_s = L(12, 5)
    f_hex = L(13, 5)
    f_panel_cn = H(18, True)
    f_quote_lat, f_quote_cjk = L(14, 5), H(14)
    f_note = H(14)

    # ================= header
    d = ImageDraw.Draw(img)
    base_y = 132
    w_cn = tracked_text(d, 86, base_y, "手风琴", f_cn_title, "#0C0C0C", tracking=2.0)
    x_en = 86 + w_cn + 28
    w_en = tracked_text(d, x_en, base_y, "LID ACCORDION", f_en_title, "#333333", tracking=6.4)
    bx = x_en + w_en + 24
    d.rounded_rectangle([bx, base_y - 30, bx + 104, base_y + 2], radius=16, fill="#0C0C0C")
    tracked_text(d, bx + 52, base_y - 8, "APP ICON", f_lat_label, "#FFFFFF", tracking=2.4, anchor="center")
    mixed_text(d, 88, 176, "应用图标设计稿  ·  黑白极简  ·  几何手风琴", f_sub_lat, f_sub_cjk, "#575757", tracking=2.0)
    tracked_text(d, 1514, 110, "macOS App Icon", f_demi, "#0C0C0C", tracking=1.4, anchor="right")
    tracked_text(d, 1514, 136, "1024 master  ·  iconset 16–512", f_lat_body, "#575757", tracking=0.9, anchor="right")
    tracked_text(d, 1514, 162, "Monochrome  /  Geometric  /  Bold", f_lat_label, "#7C7C7C", tracking=1.8, anchor="right")

    # header divider with a small black diamond
    d.line([(86, 204), (1514, 204)], fill="#CDCDCD", width=2)
    d.line([(86, 208), (1514, 208)], fill=(255, 255, 255, 200), width=1)
    d.polygon([(800, 204 - 8.5), (806.5, 204), (800, 204 + 8.5), (793.5, 204)], fill="#0C0C0C")
    for dx in (-22, 22):
        d.ellipse([800 + dx - 2.0, 204 - 2.0, 800 + dx + 2.0, 204 + 2.0], fill="#8C8C8C")

    # ================= left: 512 hero
    img.alpha_composite(icons_for(512), (86, 238))
    d = ImageDraw.Draw(img)
    w_512 = tracked_text(d, 86, 800, "512 × 512", f_demi, "#0C0C0C", tracking=0.8)
    mixed_text(d, 86 + w_512 + 16, 800, "Master  ·  1024 → 512 (Lanczos)", f_lat_body, f_cjk_body, "#6C6C6C", tracking=0.6)
    mixed_text(d, 86, 828, "superellipse 圆角  ·  纯黑白双色  ·  粗线条几何  ·  无文字 / 无装饰",
               f_lat_body, f_cjk_body, "#575757", tracking=0.6)
    mixed_text(d, 86, 858, "把 MacBook 的铰链，变成一架会呼吸的手风琴。", f_quote_lat, f_quote_cjk, "#6C6C6C", tracking=1.0)

    # ================= right: size ladder card
    card = (640, 238, 1516, 882)
    soft_shadow(card, radius=26, dy=16, blur=26, alpha=34)
    d = ImageDraw.Draw(img)
    d.rounded_rectangle(card, radius=26, fill="#FFFFFF", outline="#DFDFDF", width=1)
    d.rounded_rectangle([card[0] + 1, card[1] + 1, card[2] - 1, card[3] - 1], radius=25, outline=(255, 255, 255, 255), width=1)

    w_lbl = mixed_text(d, 676, 280, "尺寸阶梯", f_lat_label, f_cjk_label, "#505050", tracking=2.2)
    tracked_text(d, 676 + w_lbl + 18, 280, "SIZE LADDER", f_lat_label, "#8C8C8C", tracking=2.6)

    ladder = [(256, 692), (128, 1006), (64, 1178), (32, 1278), (16, 1350)]
    base_line = 594
    for s, lx in ladder:
        img.alpha_composite(icons_for(s), (lx, base_line - s))
        d = ImageDraw.Draw(img)
        tracked_text(d, lx + s / 2.0, 628, f"{s} px", f_demi_s, "#686868", tracking=0.9, anchor="center")
    d.line([(676, 662), (1482, 662)], fill="#EBEBEB", width=1)

    w_lbl2 = mixed_text(d, 676, 700, "调色板", f_lat_label, f_cjk_label, "#505050", tracking=2.2)
    tracked_text(d, 676 + w_lbl2 + 18, 700, "PALETTE", f_lat_label, "#8C8C8C", tracking=2.6)

    palette = [
        ("Ink 墨黑", "#0C0C0C", "#0C0C0C"),
        ("Graphite 炭黑", "#242424", "#242424"),
        ("White 纯白", "#FFFFFF", "#FFFFFF"),
        ("Fold 风箱灰", "#CBCBCB", "#CBCBCB"),
        ("Edge 描边灰", "#707070", "#707070"),
        ("Canvas 底色", "#F3F3F3", "#F3F3F3"),
    ]
    sw_x0, sw_gap, sw_y = 676, 136, 722
    for i, (name, swatch, hexv) in enumerate(palette):
        sx = sw_x0 + i * sw_gap
        d.rounded_rectangle([sx, sw_y, sx + 46, sw_y + 46], radius=13, fill=swatch,
                            outline=(0, 0, 0, 38) if swatch in ("#FFFFFF", "#F3F3F3") else (255, 255, 255, 30), width=1)
        if swatch in ("#0C0C0C", "#242424"):
            d.arc([sx + 2, sw_y + 2, sx + 44, sw_y + 44], start=190, end=265, fill=(255, 255, 255, 60), width=1)
        mixed_text(d, sx, sw_y + 68, name, _font(AVENIR, 11, 2), _font(HIRAGINO, 11, 2), "#212121", tracking=0.4)
        tracked_text(d, sx, sw_y + 87, hexv, _font(AVENIR, 11, 5), "#797979", tracking=0.7)

    d.line([(676, 834), (1482, 834)], fill="#EBEBEB", width=1)
    mixed_text(d, 676, 860, "设计要素：黑色圆角舞台 · 白色两翼 · 灰白折纸风箱 · 黑色格栅 · 珠扣 · 黑白琴键 · 无文字 / 无装饰",
               f_note, f_note, "#575757", tracking=0.5)

    # ================= bottom: actual-size checks on three backgrounds
    w_s = mixed_text(d, 86, 926, "实际尺寸 · 多背景检查", f_lat_label, f_cjk_label, "#505050", tracking=2.2)
    tracked_text(d, 86 + w_s + 26, 926, "ACTUAL SIZE  ·  128 / 64 / 32 / 16", f_lat_label, "#8C8C8C", tracking=2.4)

    panels = [
        ("纯白", "#FFFFFF", "#FFFFFF", "#0C0C0C", "#797979", "light"),
        ("浅灰", "#F0F0F0", "#F0F0F0", "#0C0C0C", "#797979", "light"),
        ("纯黑", "#0C0C0C", "#0C0C0C", "#FFFFFF", "#AAAAAA", "dark"),
    ]
    pw, gap, py0, py1 = 460, 23, 954, 1204
    for i, (name, fillc, hexv, name_col, sub_col, kind) in enumerate(panels):
        px0 = 86 + i * (pw + gap)
        px1 = px0 + pw
        soft_shadow((px0, py0, px1, py1), radius=20, dy=6, blur=12, alpha=22 if kind == "light" else 46)
        d = ImageDraw.Draw(img)
        d.rounded_rectangle([px0, py0, px1, py1], radius=20, fill=fillc,
                            outline="#DCDCDC" if kind == "light" else "#2D2D2D", width=1)
        w_name = tracked_text(d, px0 + 28, py0 + 40, name, f_panel_cn, name_col, tracking=1.6)
        tracked_text(d, px0 + 28 + w_name + 12, py0 + 40, hexv, f_hex, sub_col, tracking=1.2)
        tracked_text(d, px1 - 28, py0 + 40, "128 · 64 · 32 · 16", f_demi_s, sub_col, tracking=1.1, anchor="right")
        baseline = py0 + 190
        items = [(128, 67), (64, 229), (32, 321), (16, 377)]
        for s, off in items:
            img.alpha_composite(icons_for(s), (px0 + off, baseline - s))
            d = ImageDraw.Draw(img)
            lab_col = "#575757" if kind == "light" else "#CBCBCB"
            tracked_text(d, px0 + off + s / 2.0, baseline + 28, f"{s}", _font(AVENIR, 11, 5), lab_col,
                         tracking=0.6, anchor="center")

    # ================= footer
    d = ImageDraw.Draw(img)
    mixed_text(d, 86, 1232, "手风琴  ·  LID ACCORDION  —  App Icon Sheet", f_lat_label, f_cjk_label, "#8C8C8C", tracking=1.6)
    mixed_text(d, 1514, 1232, "Scripts/make_icon.py  ·  Pillow + numpy  ·  iconset → iconutil",
               _font(AVENIR, 11, 7), _font(HIRAGINO, 11), "#8C8C8C", tracking=1.0, anchor="right")

    # outer hairline frame
    ov = Image.new("RGBA", (PW, PH), (0, 0, 0, 0))
    od = ImageDraw.Draw(ov)
    od.rounded_rectangle([26, 26, PW - 27, PH - 27], radius=24, outline=(40, 40, 40, 52), width=2)
    od.rounded_rectangle([34, 34, PW - 35, PH - 35], radius=19, outline=(40, 40, 40, 22), width=1)
    img = Image.alpha_composite(img, ov)

    img.convert("RGB").save(out_path, "PNG", optimize=True)


# ============================================================ iconset/icns =
ICONSET_SPECS = [
    ("icon_16x16.png", 16),
    ("icon_16x16@2x.png", 32),
    ("icon_32x32.png", 32),
    ("icon_32x32@2x.png", 64),
    ("icon_128x128.png", 128),
    ("icon_128x128@2x.png", 256),
    ("icon_256x256.png", 256),
    ("icon_256x256@2x.png", 512),
    ("icon_512x512.png", 512),
    ("icon_512x512@2x.png", 1024),
]


def export_iconset_and_icns(master: Image.Image):
    if ICONSET_DIR.exists():
        shutil.rmtree(ICONSET_DIR)
    ICONSET_DIR.mkdir(parents=True, exist_ok=True)
    for name, size in ICONSET_SPECS:
        ico = master.copy() if size == 1024 else master.resize((size, size), Image.Resampling.LANCZOS)
        ico.save(ICONSET_DIR / name, "PNG")
    iconutil = shutil.which("iconutil") or "/usr/bin/iconutil"
    if not Path(iconutil).exists():
        raise RuntimeError("iconutil not found; cannot build AppIcon.icns")
    RESOURCES_DIR.mkdir(parents=True, exist_ok=True)
    subprocess.run([iconutil, "-c", "icns", str(ICONSET_DIR), "-o", str(ICNS_PATH)], check=True)
    if not ICNS_PATH.exists() or ICNS_PATH.stat().st_size == 0:
        raise RuntimeError("iconutil did not produce AppIcon.icns")


def verify_outputs(check_icns: bool = True, check_preview: bool = True):
    """Lightweight self-check so a broken run can never pass silently."""
    master = Image.open(MASTER_PATH)
    assert master.size == (1024, 1024), f"master size {master.size}"
    assert master.mode == "RGBA", f"master mode {master.mode}"
    if check_icns:
        for name, size in ICONSET_SPECS:
            p = ICONSET_DIR / name
            assert p.exists(), f"missing {p}"
            with Image.open(p) as im:
                assert im.size == (size, size), f"{name}: {im.size} != {(size, size)}"
        assert ICNS_PATH.exists() and ICNS_PATH.stat().st_size > 100_000, "AppIcon.icns missing or too small"
    if check_preview:
        assert PREVIEW_PATH.exists(), f"missing {PREVIEW_PATH}"
        with Image.open(PREVIEW_PATH) as pv:
            assert pv.size == (1600, 1250), f"preview size {pv.size}"


# ============================================================ main =========
def main(argv=None):
    parser = argparse.ArgumentParser(description="Generate the Lid Accordion monochrome icon, iconset, icns and preview sheet.")
    parser.add_argument("--skip-preview", action="store_true", help="skip Artwork/icon-preview.png")
    parser.add_argument("--skip-icns", action="store_true", help="skip iconset + Resources/AppIcon.icns")
    args = parser.parse_args(argv)

    ARTWORK_DIR.mkdir(parents=True, exist_ok=True)
    RESOURCES_DIR.mkdir(parents=True, exist_ok=True)

    print("[make_icon] rendering 1024 master (monochrome, 3× supersampled)…")
    master = render_master()
    master.save(MASTER_PATH, "PNG", optimize=True)
    print(f"[make_icon] wrote {MASTER_PATH.relative_to(ROOT)}  ({master.size[0]}×{master.size[1]}, {master.mode})")

    if not args.skip_icns:
        export_iconset_and_icns(master)
        print(f"[make_icon] wrote {ICONSET_DIR.relative_to(ROOT)}/ ({len(ICONSET_SPECS)} PNGs)")
        print(f"[make_icon] wrote {ICNS_PATH.relative_to(ROOT)}  ({ICNS_PATH.stat().st_size / 1024:.1f} KB)")

    if not args.skip_preview:
        make_preview(master, PREVIEW_PATH)
        print(f"[make_icon] wrote {PREVIEW_PATH.relative_to(ROOT)}")

    verify_outputs(check_icns=not args.skip_icns, check_preview=not args.skip_preview)
    print("[make_icon] verified outputs. done.")


if __name__ == "__main__":
    main()
