#!/usr/bin/env python3
"""Microsoft Store (MSIX / appx) tile and logo assets for Kaona Flow.

Writes build/appx/*.png from the Kaona Flow orb (electron/icon.png, 512 x 512).
electron-builder copies every file of build/appx into the package's assets folder; the
.scale-200 variants are picked by Windows on high-DPI screens (MRT naming).

  StoreLogo          50 x 50     (Store listing, package logo)
  Square44x44Logo    44 x 44     (taskbar, Start list, app list)
  SmallTile          71 x 71
  Square150x150Logo 150 x 150    (medium Start tile)
  Wide310x150Logo   310 x 150    (wide tile)
  LargeTile         310 x 310
"""
from pathlib import Path
from PIL import Image

ROOT = Path(__file__).resolve().parent.parent
MASTER = ROOT / "electron" / "icon.png"  # the 512 x 512 Kaona Flow orb
OUT = ROOT / "build" / "appx"

ASSETS = {
    "StoreLogo": (50, 50),
    "Square44x44Logo": (44, 44),
    "SmallTile": (71, 71),
    "Square150x150Logo": (150, 150),
    "Wide310x150Logo": (310, 150),
    "LargeTile": (310, 310),
}


def render(master: Image.Image, w: int, h: int) -> Image.Image:
    """Full-bleed orb for square sizes; the orb centred on its own background colour for wide."""
    if w == h:
        return master.resize((w, h), Image.LANCZOS)
    bg = master.getpixel((2, 2))
    canvas = Image.new("RGBA", (w, h), bg)
    orb = master.resize((h, h), Image.LANCZOS)
    canvas.paste(orb, ((w - h) // 2, 0))
    return canvas


def main() -> None:
    master = Image.open(MASTER).convert("RGBA")
    OUT.mkdir(parents=True, exist_ok=True)
    for name, (w, h) in ASSETS.items():
        render(master, w, h).save(OUT / f"{name}.png", optimize=True)
        render(master, w * 2, h * 2).save(OUT / f"{name}.scale-200.png", optimize=True)
    print(f"{len(ASSETS) * 2} Store assets written to {OUT}")


if __name__ == "__main__":
    main()
