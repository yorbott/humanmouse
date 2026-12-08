#!/usr/bin/env python3
"""Draws the HumanMouse app icon (macOS Big Sur style) and writes App/AppIcon.icns.

The motion trail is drawn with the same minimum-jerk speed profile the app uses:
dots far apart where the movement is fast, close together where it starts and lands.

Usage: python3 scripts/make_icon.py   (needs Pillow)
"""
import io
import math
import struct
from pathlib import Path

from PIL import Image, ImageDraw, ImageFilter

ROOT = Path(__file__).resolve().parent.parent
SS = 4  # supersampling factor for smooth edges
SIZE = 1024


def squircle(cx, cy, half, n=5.0, steps=720):
    """Superellipse |x|^n + |y|^n = 1: Apple's continuous-corner icon shape."""
    pts = []
    for i in range(steps):
        t = 2 * math.pi * i / steps
        c, s = math.cos(t), math.sin(t)
        x = half * math.copysign(abs(c) ** (2 / n), c)
        y = half * math.copysign(abs(s) ** (2 / n), s)
        pts.append((cx + x, cy + y))
    return pts


def lerp(a, b, t):
    return tuple(int(round(a[i] + (b[i] - a[i]) * t)) for i in range(len(a)))


def gradient(size, top_left, bottom_right):
    img = Image.new("RGBA", (size, size))
    px = img.load()
    for y in range(size):
        for x in range(size):
            t = (x + y) / (2 * (size - 1))
            px[x, y] = lerp(top_left, bottom_right, t) + (255,)
    return img


def min_jerk(x):
    return x * x * x * (10 + x * (-15 + 6 * x))


def draw_icon():
    S = SIZE * SS
    canvas = Image.new("RGBA", (S, S), (0, 0, 0, 0))

    # Body: squircle on the macOS icon grid (824 pt body in a 1024 canvas) with a soft shadow.
    body = squircle(S / 2, S / 2, 412 * SS)
    shadow = Image.new("RGBA", (S, S), (0, 0, 0, 0))
    ImageDraw.Draw(shadow).polygon([(x, y + 14 * SS) for x, y in body], fill=(0, 0, 0, 90))
    canvas.alpha_composite(shadow.filter(ImageFilter.GaussianBlur(18 * SS)))

    small = gradient(256, (99, 160, 255), (76, 52, 214)).resize((S, S), Image.BICUBIC)
    mask = Image.new("L", (S, S), 0)
    ImageDraw.Draw(mask).polygon(body, fill=255)
    canvas.paste(small, (0, 0), mask)

    # Soft light from above (heavily blurred, clipped to the body).
    light = Image.new("L", (S, S), 0)
    ImageDraw.Draw(light).ellipse((120 * SS, -260 * SS, 904 * SS, 420 * SS), fill=70)
    light = light.filter(ImageFilter.GaussianBlur(110 * SS))
    light = Image.composite(light, Image.new("L", (S, S), 0), mask)
    canvas.paste(Image.new("RGBA", (S, S), (255, 255, 255, 255)), (0, 0), light)

    # Motion trail: a gently curved path sampled at equal time steps with a minimum-jerk profile.
    p0 = (238 * SS, 286 * SS)
    ctrl = (300 * SS, 560 * SS)
    tip = (548 * SS, 452 * SS)
    trail = Image.new("RGBA", (S, S), (0, 0, 0, 0))
    td = ImageDraw.Draw(trail)
    n = 13
    for i in range(n):
        u = min_jerk(i / (n - 1)) * 0.86  # stop short of the cursor tip
        x = (1 - u) ** 2 * p0[0] + 2 * (1 - u) * u * ctrl[0] + u ** 2 * tip[0]
        y = (1 - u) ** 2 * p0[1] + 2 * (1 - u) * u * ctrl[1] + u ** 2 * tip[1]
        r = (8 + 7 * i / (n - 1)) * SS
        alpha = int(90 + 150 * i / (n - 1))
        td.ellipse((x - r, y - r, x + r, y + r), fill=(255, 255, 255, alpha))
    canvas.alpha_composite(trail)

    # Cursor: the classic arrow, white with a dark outline and a soft drop shadow.
    grid = [(0, 0), (0, 17), (4, 13.2), (7, 20), (9.6, 18.9), (6.7, 12.2), (12, 12.2)]
    scale = 16 * SS
    arrow = [(tip[0] + gx * scale, tip[1] + gy * scale) for gx, gy in grid]
    drop = Image.new("RGBA", (S, S), (0, 0, 0, 0))
    ImageDraw.Draw(drop).polygon([(x + 10 * SS, y + 16 * SS) for x, y in arrow], fill=(20, 10, 60, 120))
    canvas.alpha_composite(drop.filter(ImageFilter.GaussianBlur(12 * SS)))
    ImageDraw.Draw(canvas).polygon(arrow, fill=(255, 255, 255, 255), outline=(24, 24, 36, 255), width=12 * SS)

    return canvas.resize((SIZE, SIZE), Image.LANCZOS)


def write_icns(master, path):
    # The PNG entries that iconutil itself writes. The small icp4/icp5/icp6 PNG entries are
    # left out: some macOS versions ignore an icon file that contains them.
    entries = [
        (b"ic07", 128), (b"ic08", 256), (b"ic09", 512), (b"ic10", 1024),
        (b"ic11", 32), (b"ic12", 64), (b"ic13", 256), (b"ic14", 512),
    ]
    chunks = b""
    for kind, px in entries:
        buf = io.BytesIO()
        master.resize((px, px), Image.LANCZOS).save(buf, format="PNG", optimize=True)
        data = buf.getvalue()
        chunks += kind + struct.pack(">I", len(data) + 8) + data
    path.write_bytes(b"icns" + struct.pack(">I", len(chunks) + 8) + chunks)


if __name__ == "__main__":
    icon = draw_icon()
    (ROOT / "docs").mkdir(exist_ok=True)
    icon.save(ROOT / "docs" / "icon.png")
    write_icns(icon, ROOT / "App" / "AppIcon.icns")
    print("wrote docs/icon.png and App/AppIcon.icns")
