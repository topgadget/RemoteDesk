#!/usr/bin/env python3
"""Generate the RemoteDesk icon set.

The mark is defined once, in vector form, and rasterised from that single
description so the PNG / ICO / ICNS / SVG outputs always agree.

    design (1024x1024 user space)
      - rounded-square tile, vertical indigo gradient
      - white "R" letter mark
      - white monitor badge in the upper right corner

The "R" outline is the DejaVu Sans Bold glyph, converted once to a plain
path and embedded below.  DejaVu fonts are distributed under a permissive
Bitstream Vera derived licence; see res/DejaVu-LICENSE.txt.

Usage (from the repository root):

    python3 res/gen_remotedesk_icons.py

Only Pillow is required.  Everything else is the standard library.
"""
import json
import os
import struct

from PIL import Image, ImageChops, ImageDraw

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
RES = os.path.join(ROOT, "res")

# --------------------------------------------------------------------------
# design constants (1024 x 1024 user space, y down)
# --------------------------------------------------------------------------

CANVAS = 1024

TILE_RADIUS = 224
GRAD_TOP = "#4F46E5"
GRAD_BOTTOM = "#312E81"
WHITE = "#FFFFFF"

# macOS draws app icons inside a padded canvas (artwork ~80% of the canvas).
MAC_MARGIN = 0.098

# "R" letter mark: DejaVu Sans Bold, scaled into place.
R_PATH = (
    "M357.125 551.475Q390.4 551.475 404.8375 539.1Q419.275 526.725 419.275 498.4"
    "Q419.275 470.35 404.8375 458.25Q390.4 446.15 357.125 446.15H312.575V551.475Z"
    "M312.575 624.625V780H206.7V369.425H368.4Q449.525 369.425 487.3375 396.65"
    "Q525.15 423.875 525.15 482.725Q525.15 523.425 505.4875 549.55"
    "Q485.825 575.675 446.225 588.05Q467.95 593 485.1375 610.4625"
    "Q502.325 627.925 519.925 663.4L577.4 780H464.65L414.6 677.975"
    "Q399.475 647.175 383.9375 635.9Q368.4 624.625 342.55 624.625Z"
)

# monitor badge (upper right): screen outline, stem and foot.
MON_X0, MON_Y0, MON_X1, MON_Y1 = 604, 168, 908, 322
MON_RADIUS = 30
MON_STROKE = 26
MON_STEM = (829, 322, 26, 54)
MON_FOOT = (716, 356, 216, 26)
MON_FOOT_RADIUS = 13


# --------------------------------------------------------------------------
# tiny SVG path support (only the commands this project emits)
# --------------------------------------------------------------------------

def parse_path(d):
    """Return a list of subpaths, each a list of (x, y) points."""
    tokens = []
    num = ""
    for ch in d:
        if ch.isdigit() or ch in ".-+eE":
            num += ch
        else:
            if num:
                tokens.append(float(num))
                num = ""
            if not ch.isspace():
                tokens.append(ch)
    if num:
        tokens.append(float(num))

    subpaths = []
    pts = []
    cx = cy = 0.0
    start = (0.0, 0.0)
    i = 0
    cmd = None

    def flush():
        if len(pts) > 1:
            subpaths.append(list(pts))

    while i < len(tokens):
        if isinstance(tokens[i], str):
            cmd = tokens[i]
            i += 1
            if cmd in "Zz":
                flush()
                pts = []
                cx, cy = start
                continue
        nums = []
        need = {"M": 2, "m": 2, "L": 2, "l": 2, "H": 1, "h": 1, "V": 1, "v": 1,
                "Q": 4, "q": 4, "C": 6, "c": 6}[cmd]
        while len(nums) < need and i < len(tokens) and not isinstance(tokens[i], str):
            nums.append(tokens[i])
            i += 1
        if len(nums) < need:
            break

        rel = cmd.islower()
        c = cmd.upper()

        if c == "M":
            x, y = nums
            if rel:
                x, y = cx + x, cy + y
            flush()
            pts = [(x, y)]
            cx, cy = x, y
            start = (cx, cy)
            cmd = "l" if rel else "L"  # subsequent pairs are implicit linetos
        elif c == "L":
            x, y = nums
            if rel:
                x, y = cx + x, cy + y
            pts.append((x, y))
            cx, cy = x, y
        elif c == "H":
            x = nums[0]
            if rel:
                x = cx + x
            pts.append((x, cy))
            cx = x
        elif c == "V":
            y = nums[0]
            if rel:
                y = cy + y
            pts.append((cx, y))
            cy = y
        elif c == "Q":
            x1, y1, x, y = nums
            if rel:
                x1, y1, x, y = cx + x1, cy + y1, cx + x, cy + y
            pts.extend(flatten_quad(cx, cy, x1, y1, x, y))
            cx, cy = x, y
        elif c == "C":
            x1, y1, x2, y2, x, y = nums
            if rel:
                x1, y1 = cx + x1, cy + y1
                x2, y2 = cx + x2, cy + y2
                x, y = cx + x, cy + y
            pts.extend(flatten_cubic(cx, cy, x1, y1, x2, y2, x, y))
            cx, cy = x, y
        else:
            raise ValueError("unsupported path command: %r" % cmd)
    flush()
    return subpaths


def flatten_quad(x0, y0, cx, cy, x1, y1, steps=16):
    out = []
    for s in range(1, steps + 1):
        t = s / steps
        mt = 1 - t
        out.append((mt * mt * x0 + 2 * mt * t * cx + t * t * x1,
                    mt * mt * y0 + 2 * mt * t * cy + t * t * y1))
    return out


def flatten_cubic(x0, y0, x1, y1, x2, y2, x3, y3, steps=20):
    out = []
    for s in range(1, steps + 1):
        t = s / steps
        mt = 1 - t
        a = mt ** 3
        b = 3 * mt * mt * t
        c = 3 * mt * t * t
        d = t ** 3
        out.append((a * x0 + b * x1 + c * x2 + d * x3,
                    a * y0 + b * y1 + c * y2 + d * y3))
    return out


def rounded_rect_path(x0, y0, x1, y1, r):
    """SVG path data for a rounded rectangle."""
    r = max(0.0, min(r, (x1 - x0) / 2.0, (y1 - y0) / 2.0))
    if r <= 0:
        return "M%(x0)s %(y0)sL%(x1)s %(y0)sL%(x1)s %(y1)sL%(x0)s %(y1)sZ" % dict(
            x0=x0, y0=y0, x1=x1, y1=y1)
    return (
        "M%(a)s %(y0)s"
        "L%(b)s %(y0)s"
        "Q%(x1)s %(y0)s %(x1)s %(c)s"
        "L%(x1)s %(d)s"
        "Q%(x1)s %(y1)s %(b)s %(y1)s"
        "L%(a)s %(y1)s"
        "Q%(x0)s %(y1)s %(x0)s %(d)s"
        "L%(x0)s %(c)s"
        "Q%(x0)s %(y0)s %(a)s %(y0)s"
        "Z"
        % dict(x0=x0, y0=y0, x1=x1, y1=y1,
               a=x0 + r, b=x1 - r, c=y0 + r, d=y1 - r))


# --------------------------------------------------------------------------
# rendering
# --------------------------------------------------------------------------

def hex_rgb(value):
    value = value.lstrip("#")
    return tuple(int(value[i:i + 2], 16) for i in (0, 2, 4))


def vertical_gradient(size, top, bottom):
    g = Image.new("RGB", (1, size))
    px = g.load()
    for y in range(size):
        t = y / max(1, size - 1)
        px[0, y] = tuple(int(top[i] + (bottom[i] - top[i]) * t) for i in range(3))
    return g.resize((size, size), Image.BILINEAR)


def scale_factor(size):
    return size / float(CANVAS)



def render_mark(size, margin=0.0, ss=4, square=False):
    """Render the full-colour app icon at `size` px.

    `margin` is the fraction of the canvas kept as transparent padding on
    every side; macOS app icons expect the artwork to occupy roughly the
    middle 80% of the canvas.

    `square` drops the rounded tile and fills the whole canvas instead. iOS
    masks the icon with its own rounded rectangle, so a pre-rounded tile
    would show the background at the corners.
    """
    S = size * ss
    m = 0 if square else int(round(S * margin))
    D = S - 2 * m
    k = D / float(CANVAS)
    out = Image.new("RGBA", (S, S), (0, 0, 0, 0))

    # tile
    grad = vertical_gradient(S, hex_rgb(GRAD_TOP), hex_rgb(GRAD_BOTTOM))
    if square:
        out = Image.new("RGBA", (S, S), hex_rgb(GRAD_TOP) + (255,))
        out.paste(grad, (0, 0))
    else:
        tile = Image.new("L", (S, S), 0)
        ImageDraw.Draw(tile).rounded_rectangle(
            [m, m, m + D - 1, m + D - 1], radius=int(TILE_RADIUS * k), fill=255)
        out.paste(grad, (0, 0), tile)

    white = Image.new("L", (S, S), 0)

    # "R" letter mark (nonzero fill: the bowl counter must stay a hole)
    for sub in parse_path(R_PATH):
        poly = [(m + x * k, m + y * k) for x, y in sub]
        layer = Image.new("L", (S, S), 0)
        ImageDraw.Draw(layer).polygon(poly, fill=255)
        white = ImageChops.difference(white, layer)

    # monitor badge
    scr = Image.new("L", (S, S), 0)
    sd = ImageDraw.Draw(scr)
    sd.rounded_rectangle([m + MON_X0 * k, m + MON_Y0 * k,
                           m + MON_X1 * k, m + MON_Y1 * k],
                         radius=MON_RADIUS * k, fill=255)
    t = MON_STROKE * k / 2.0
    sd.rounded_rectangle(
        [m + (MON_X0 + t) * k, m + (MON_Y0 + t) * k,
         m + (MON_X1 - t) * k, m + (MON_Y1 - t) * k],
        radius=max(0.0, (MON_RADIUS - MON_STROKE / 2.0)) * k, fill=0)
    stem_x, stem_y, stem_w, stem_h = MON_STEM
    sd.rectangle([m + stem_x * k, m + stem_y * k,
                  m + (stem_x + stem_w) * k, m + (stem_y + stem_h) * k], fill=255)
    fx, fy, fw, fh = MON_FOOT
    sd.rounded_rectangle([m + fx * k, m + fy * k, m + (fx + fw) * k,
                          m + (fy + fh) * k],
                         radius=MON_FOOT_RADIUS * k, fill=255)
    white = ImageChops.lighter(white, scr)

    paint = Image.new("RGBA", (S, S), hex_rgb(WHITE) + (0,))
    paint.putalpha(white)
    out.alpha_composite(paint)

    return out.resize((size, size), Image.LANCZOS)


def render_tray(size, ss=4):
    """Render the monochrome tray mark (macOS template image / Windows tray)."""
    S = size * ss
    k = S / 64.0  # the mark is drawn on a 64 unit grid
    out = Image.new("RGBA", (S, S), (0, 0, 0, 0))
    m = Image.new("L", (S, S), 0)
    d = ImageDraw.Draw(m)

    # monitor outline, stroke 7 on the 64 unit grid
    x0, y0, x1, y1 = 8.0, 12.0, 56.0, 44.0
    sw = 7.0
    d.rounded_rectangle([x0 * k, y0 * k, x1 * k, y1 * k], radius=5 * k,
                        outline=255, width=int(sw * k))
    d.rectangle([(x1 / 2 - sw / 2) * k, y1 * k, (x1 / 2 + sw / 2) * k, 50 * k],
                fill=255)
    d.rounded_rectangle([(x1 / 2 - 17) * k, 50 * k, (x1 / 2 + 17) * k, 57 * k],
                        radius=3.5 * k, fill=255)

    paint = Image.new("RGBA", (S, S), (0, 0, 0, 0))
    paint.putalpha(m)
    out.alpha_composite(paint)
    return out.resize((size, size), Image.LANCZOS)


def render_tray_template(size, ss=4):
    """macOS template image: black shape, alpha only (colour is irrelevant)."""
    img = render_tray(size, ss)
    alpha = img.getchannel("A")
    out = Image.new("RGBA", img.size, (0, 0, 0, 0))
    out.putalpha(alpha)
    return out


# --------------------------------------------------------------------------
# writers
# --------------------------------------------------------------------------

def _write(path, data=None, image=None, fmt=None, **kw):
    full = os.path.join(ROOT, path)
    os.makedirs(os.path.dirname(full), exist_ok=True)
    if image is not None:
        image.save(full, fmt, **kw)
    else:
        with open(full, "wb") as fh:
            fh.write(data)
    print("  %-54s %8d B" % (path, os.path.getsize(full)))


def write_ios_appiconset():
    """Regenerate the iOS app icon set.

    The size list is read from the asset catalog's own Contents.json, so the
    written files always match the slots Xcode expects.

    Two iOS rules apply here and nowhere else: the artwork is a full-bleed
    square (iOS applies its own rounded mask), and it is written as RGB
    without an alpha channel (App Store validation rejects an icon that
    still carries transparency).
    """
    base = "flutter/ios/Runner/Assets.xcassets/AppIcon.appiconset"
    with open(os.path.join(ROOT, base, "Contents.json"), "r", encoding="utf-8") as fh:
        contents = json.load(fh)
    for entry in contents["images"]:
        name = entry["filename"]
        side = float(entry["size"].split("x")[0])
        scale = int(entry["scale"].rstrip("x"))
        size = int(round(side * scale))
        img = render_mark(size, square=True).convert("RGB")
        _write(os.path.join(base, name), image=img, fmt="PNG")


def svg_document():
    inner = rounded_rect_path(
        MON_X0 + MON_STROKE / 2.0, MON_Y0 + MON_STROKE / 2.0,
        MON_X1 - MON_STROKE / 2.0, MON_Y1 - MON_STROKE / 2.0,
        max(0.0, MON_RADIUS - MON_STROKE / 2.0))
    outer = rounded_rect_path(MON_X0, MON_Y0, MON_X1, MON_Y1, MON_RADIUS)
    sx, sy, sw, sh = MON_STEM
    fx, fy, fw, fh = MON_FOOT
    return """<?xml version="1.0" encoding="UTF-8"?>
<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 %d %d">
  <defs>
    <linearGradient id="rdGrad" x1="0" y1="0" x2="0" y2="1">
      <stop offset="0" stop-color="%s"/>
      <stop offset="1" stop-color="%s"/>
    </linearGradient>
  </defs>
  <rect x="0" y="0" width="%d" height="%d" rx="%d" ry="%d" fill="url(#rdGrad)"/>
  <path fill="%s" d="%s"/>
  <path fill="%s" fill-rule="evenodd" d="%s %s"/>
  <rect x="%d" y="%d" width="%d" height="%d" fill="%s"/>
  <rect x="%d" y="%d" width="%d" height="%d" rx="%d" ry="%d" fill="%s"/>
</svg>
""" % (CANVAS, CANVAS, GRAD_TOP, GRAD_BOTTOM, CANVAS, CANVAS, TILE_RADIUS,
       TILE_RADIUS, WHITE, R_PATH, WHITE, outer, inner,
       sx, sy, sw, sh, WHITE, fx, fy, fw, fh, MON_FOOT_RADIUS, MON_FOOT_RADIUS,
       WHITE)


def main():
    print("RemoteDesk icon generation")
    print("  design: %dx%d, gradient %s -> %s" % (CANVAS, CANVAS, GRAD_TOP, GRAD_BOTTOM))

    print("PNG:")
    master = render_mark(1024)
    _write("res/icon.png", image=master, fmt="PNG")
    # macOS expects the artwork to sit inside a padded canvas
    mac_master = render_mark(1024, margin=MAC_MARGIN)
    _write("res/mac-icon.png", image=mac_master, fmt="PNG")
    _write("res/128x128@2x.png", image=render_mark(256), fmt="PNG")
    for n in (32, 64, 128):
        _write("res/%dx%d.png" % (n, n), image=render_mark(n), fmt="PNG")

    print("ICO:")
    ico = render_mark(256)
    _write("res/icon.ico", image=ico, fmt="ICO",
           sizes=[(16, 16), (24, 24), (32, 32), (48, 48), (64, 64), (128, 128),
                  (256, 256)])
    _write("flutter/windows/runner/resources/app_icon.ico", image=ico, fmt="ICO",
           sizes=[(16, 16), (24, 24), (32, 32), (48, 48), (64, 64), (128, 128),
                  (256, 256)])
    tray = render_tray(32)
    _write("res/tray-icon.ico", image=tray, fmt="ICO",
           sizes=[(16, 16), (24, 24), (32, 32), (48, 48)])

    print("ICNS:")
    _write("flutter/macos/Runner/AppIcon.icns", image=mac_master, fmt="ICNS")

    print("tray:")
    _write("res/mac-tray-dark-x2.png", image=render_tray_template(60), fmt="PNG")
    _write("res/mac-tray-light-x2.png", image=render_tray_template(48), fmt="PNG")

    print("SVG:")
    svg = svg_document().encode("utf-8")
    _write("res/scalable.svg", data=svg)
    _write("flutter/assets/icon.svg", data=svg)

    print("iOS app icon set:")
    write_ios_appiconset()

    print("done")


if __name__ == "__main__":
    main()
