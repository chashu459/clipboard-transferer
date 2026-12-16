#!/usr/bin/env python3
"""Generate the app icon PNGs for the iOS and macOS asset catalogs.

Design: white clipboard with teal/orange transfer arrows on a
blue-to-teal gradient. Drawn programmatically (supersampled) so the
icon is reproducible from source; the PNGs themselves are committed
to the asset catalogs.

Requires Pillow:  pip install Pillow
Usage:            python3 tools/make_app_icon.py
"""

from pathlib import Path

from PIL import Image, ImageDraw

ROOT = Path(__file__).resolve().parent.parent
S = 4  # supersample factor
W = 1024 * S


def lerp(a, b, t):
    return tuple(int(a[i] + (b[i] - a[i]) * t) for i in range(3))


def rr(d, box, r, **kw):
    d.rounded_rectangle([c * S for c in box], radius=r * S, **kw)


def arrow(d, x0, x1, y, color, width=44):
    direction = 1 if x1 > x0 else -1
    head_base = x1 - direction * 92
    d.line([(x0 * S, y * S), (head_base * S, y * S)],
           fill=color, width=int(width * S))
    d.ellipse([(x0 - width / 2) * S, (y - width / 2) * S,
               (x0 + width / 2) * S, (y + width / 2) * S], fill=color)
    d.polygon([(x1 * S, y * S),
               (head_base * S, (y - 68) * S),
               (head_base * S, (y + 68) * S)], fill=color)


def draw_icon() -> Image.Image:
    top, bottom = (58, 91, 233), (20, 184, 166)
    img = Image.new("RGB", (W, W))
    d = ImageDraw.Draw(img)
    for y in range(W):
        d.line([(0, y), (W, y)], fill=lerp(top, bottom, y / W))

    # Clipboard body + clip tab.
    cx, cy, w, h = 512, 545, 520, 640
    x0, y0, x1, y1 = cx - w / 2, cy - h / 2, cx + w / 2, cy + h / 2
    rr(d, (x0, y0, x1, y1), 56, fill=(255, 255, 255))
    cw, ch = w * 0.44, 92
    rr(d, (cx - cw / 2, y0 - ch / 2 + 10, cx + cw / 2, y0 + ch / 2 + 10),
       40, fill=(30, 41, 82))
    rr(d, (cx - 34, y0 - 26, cx + 34, y0 + 42), 32, fill=(255, 255, 255))

    # Transfer arrows: teal right, orange left.
    arrow(d, 392, 632, 505, (20, 160, 150))
    arrow(d, 632, 392, 655, (249, 115, 22))
    return img.resize((1024, 1024), Image.LANCZOS)


def main() -> None:
    icon = draw_icon()
    ios_dir = (ROOT / "ios/ClipboardTransferer/Assets.xcassets"
               / "AppIcon.appiconset")
    mac_dir = (ROOT / "macos/ClipboardTransferer/Assets.xcassets"
               / "AppIcon.appiconset")
    ios_dir.mkdir(parents=True, exist_ok=True)
    mac_dir.mkdir(parents=True, exist_ok=True)
    icon.save(ios_dir / "icon-1024.png")
    print("wrote", ios_dir / "icon-1024.png")
    for size in (16, 32, 64, 128, 256, 512, 1024):
        path = mac_dir / f"icon-{size}.png"
        icon.resize((size, size), Image.LANCZOS).save(path)
        print("wrote", path)


if __name__ == "__main__":
    main()
