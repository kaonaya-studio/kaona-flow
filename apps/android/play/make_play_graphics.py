"""Google Play graphics for Kaona Flow: 512 x 512 icon and 1024 x 500 feature graphic.

Same layout as kaona-pdf/scripts/make-play-feature-graphic.py (Kaona Files), in the Flow icon's
palette: grey background that deepens away from a white orb, "Kaona" in Inter 800, "Flow" in
Inter 300, one line of features.

Usage: python apps/android/play/make_play_graphics.py [output_dir]
Default output: dist-release/android/play/
"""
import os
import sys

import numpy as np
from PIL import Image, ImageDraw, ImageFont

ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__)))))
OUT_DIR = sys.argv[1] if len(sys.argv) > 1 else os.path.join(ROOT, "dist-release", "android", "play")
# Same icon as Kaona Speech on Windows (apps/desktop/electron/icon.png) and iOS: the iOS master is a
# full-bleed 1024 x 1024 square, what Play wants (it applies its own rounded mask).
ICON_SRC = os.path.join(ROOT, "apps", "ios", "Assets.xcassets", "AppIcon.appiconset", "AppIcon-1024.png")
# Inter variable font shipped with Kaona Files (sibling repository)
INTER = os.path.join(os.path.dirname(ROOT), "kaona-pdf", "public", "inter-latin.woff2")

# Colours sampled from the Flow launcher icon
GREY = np.array((125, 125, 125), np.float32)       # icon background
GREY_DEEP = np.array((58, 58, 60), np.float32)     # same tone, darker, for the edges
WHITE = np.array((255, 255, 255), np.float32)


def make_icon() -> str:
    """The Windows / iOS icon, downscaled from the iOS 1024 master."""
    src = Image.open(ICON_SRC).convert("RGB")
    out = os.path.join(OUT_DIR, "kaona-flow-icon-512.png")
    src.resize((512, 512), Image.LANCZOS).save(out, "PNG", optimize=True)
    return out


def inter(size, weight):
    f = ImageFont.truetype(INTER, size)
    f.set_variation_by_axes([weight])
    return f


def make_feature_graphic() -> str:
    S = 2  # draw at 2x, downscale at the end for smooth edges
    W, H = 1024 * S, 500 * S
    kaona_font = inter(54 * S, 800)
    name_font = inter(54 * S, 300)
    line_font = inter(15 * S, 400)
    features = "DICTATE INTO ANY APP  ·  YOUR PC OR YOUR AI KEY  ·  NO ADS"
    tracking = 1.2 * S

    probe = ImageDraw.Draw(Image.new("RGB", (1, 1)))
    kaona_w = probe.textlength("Kaona", font=kaona_font)
    space_w = probe.textlength(" ", font=name_font) * 0.9

    OX, OY = 230, 250
    TEXT_X = 430 * S

    yy, xx = np.mgrid[0:H, 0:W].astype(np.float32)
    r = np.sqrt((xx / S - OX) ** 2 + (yy / S - OY) ** 2)
    t = np.clip(r / 760, 0, 1) ** 1.25
    px = GREY + (GREY_DEEP - GREY) * t[..., None]
    orb = np.clip(1 - (r - 30) / 165, 0, 1) ** 1.9
    px = px + (WHITE - px) * orb[..., None]

    img = Image.fromarray(np.clip(px, 0, 255).astype(np.uint8), "RGB")
    d = ImageDraw.Draw(img)
    tb = d.textbbox((0, 0), "Kaona", font=kaona_font)
    title_h = tb[3] - tb[1]
    line_gap = 26 * S
    block_h = title_h + line_gap + 15 * S
    top = H // 2 - block_h // 2
    ink = (250, 250, 250)
    d.text((TEXT_X, top - tb[1]), "Kaona", font=kaona_font, fill=ink)
    d.text((TEXT_X + kaona_w + space_w, top - tb[1]), "Flow", font=name_font, fill=ink)

    cx = TEXT_X + 3 * S
    for ch in features:
        d.text((cx, top + title_h + line_gap), ch, font=line_font, fill=(228, 228, 228))
        cx += d.textlength(ch, font=line_font) + tracking
    assert cx / S < 1024 - 24, f"feature line overflows: ends at {cx / S:.0f}px"

    img = img.resize((1024, 500), Image.LANCZOS)
    out = os.path.join(OUT_DIR, "kaona-flow-feature-graphic.png")
    img.save(out, "PNG", optimize=True)
    return out


if __name__ == "__main__":
    os.makedirs(OUT_DIR, exist_ok=True)
    for path in (make_icon(), make_feature_graphic()):
        print(path, Image.open(path).size, os.path.getsize(path) // 1024, "Ko")
