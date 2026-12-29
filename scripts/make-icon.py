# /// script
# dependencies = ["numpy", "pillow", "scipy"]
# ///
"""Draws assets/AppIcon.png: a bloodstain in the corners of a viewfinder. Run with `uv run scripts/make-icon.py`.

Shapes are signed distances, negative inside, in the units of a 1024 pixel icon and drawn twice as large.
"""
import os

import numpy as np
from PIL import Image
from scipy.ndimage import gaussian_filter

N, S = 1024, 2
y, x = (np.mgrid[0:N * S, 0:N * S].astype(np.float32) + 0.5) / S
OUT = os.path.join(os.path.dirname(__file__), "..", "assets", "AppIcon.png")


def box(x0, y0, x1, y1, r):
    qx, qy = np.abs(x - (x0 + x1) / 2) - (x1 - x0) / 2 + r, np.abs(y - (y0 + y1) / 2) - (y1 - y0) / 2 + r
    return np.hypot(np.maximum(qx, 0), np.maximum(qy, 0)) + np.minimum(np.maximum(qx, qy), 0) - r


def dot(cx, cy, r):
    return np.hypot(x - cx, y - cy) - r


def arm(ax, ay, bx, by, ra, rb):
    """A stretch from one circle to another."""
    dx, dy = bx - ax, by - ay
    t = np.clip(((x - ax) * dx + (y - ay) * dy) / (dx * dx + dy * dy), 0, 1)
    return np.hypot(x - ax - dx * t, y - ay - dy * t) - (ra + (rb - ra) * t)


def join(a, b, k):
    """Joins two shapes as liquid does, with a neck of about `k`."""
    t = np.clip(0.5 + 0.5 * (b - a) / k, 0, 1)
    return b * (1 - t) + a * t - k * t * (1 - t)


def cover(d):
    return np.clip(0.5 - d * S, 0, 1)[..., None]


def tone(top, low, y0, y1):
    t = np.clip((y - y0) / (y1 - y0), 0, 1)[..., None]
    return np.array(top, np.float32) * (1 - t) + np.array(low, np.float32) * t


plate = box(100, 100, 924, 924, 186)
rgb = tone((34, 16, 19), (9, 7, 8), 100, 924)
rgb = rgb + cover(np.abs(plate + 1.5) - 1.5) * 26

# The stain: a pool, what splashed out of it, and one drop running down.
cx, cy = 512, 492
stain = dot(cx, cy, 142)
for deg, far, thick, tip in [(-100, 226, 26, 25), (-52, 214, 34, 17), (-14, 232, 24, 27), (28, 206, 36, 15), (152, 212, 34, 18), (190, 236, 24, 26), (226, 214, 32, 20)]:
    a = np.radians(deg)
    ex, ey = cx + np.cos(a) * far, cy + np.sin(a) * far
    stain = join(stain, arm(cx + np.cos(a) * 100, cy + np.sin(a) * 100, ex, ey, thick, 9), 46)
    stain = join(stain, dot(ex, ey, tip), 12)
stain = join(stain, arm(530, 590, 530, 716, 32, 18), 44)
stain = join(stain, dot(530, 724, 29), 16)
for px, py, r in [(700, 344, 16), (330, 330, 13), (318, 604, 19), (694, 640, 15), (430, 712, 12)]:
    stain = np.minimum(stain, dot(px, py, r))

inside = cover(stain)
glow = gaussian_filter(inside[..., 0], 34 * S)[..., None]
rgb = rgb + glow * np.array((92, 4, 16), np.float32)
# Rounded at its rim, and lit from the top left.
height = np.sqrt(np.clip(-stain, 0, 46) / 46)
height = gaussian_filter(height, 5 * S)
gy, gx = np.gradient(height)
lit = np.clip((gx + gy) * 40 * S / 2, -1, 1)[..., None]
blood = tone((226, 34, 62), (146, 0, 28), 270, 750) * (1 + 0.42 * np.minimum(lit, 0)) + np.array((62, 40, 46), np.float32) * np.maximum(lit, 0)
rgb = rgb * (1 - inside) + blood * inside
shine = gaussian_filter(np.maximum(np.abs(dot(cx, cy, 98)) - 11, 0) + 1e3 * ((x > cx - 22) | (y > cy - 14)), 1)
rgb = rgb + (255 - rgb) * (gaussian_filter(np.clip(1 - shine, 0, 1), 3 * S)[..., None] * 0.62)

# The corners of the viewfinder.
corners = np.maximum(np.abs(box(232, 232, 792, 792, 76)) - 15, -np.minimum(np.abs(x - 512), np.abs(y - 512)) + 158)
for sx in (232, 792):
    for sy in (232, 792):
        for ex, ey in [(sx, 512 + np.sign(sy - 512) * 158), (512 + np.sign(sx - 512) * 158, sy)]:
            corners = np.minimum(corners, dot(ex, ey, 15))
edge = cover(corners)
rgb = rgb * (1 - edge) + np.array((250, 238, 236), np.float32) * edge

img = np.concatenate([np.clip(rgb, 0, 255), cover(plate) * 255], axis=2).astype(np.uint8)
Image.fromarray(img, "RGBA").resize((N, N), Image.LANCZOS).save(OUT)
