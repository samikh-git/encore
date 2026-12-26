#!/usr/bin/env python3
"""Draws Encore's icon: the repeat sign from sheet music, white on red. Writes AppIcon.icns, BrandMark.png and the iPhone icon.

Same proportions as Swiss.mark in SwissStyle.swift.
"""
import shutil
import subprocess
from pathlib import Path

from PIL import Image, ImageDraw

RED, WHITE = (0xE2, 0x00, 0x1A, 255), (255, 255, 255, 255)


def draw(size: int, margin: float = 100 / 1024) -> Image.Image:
    over = 8 if size <= 256 else 2  # drawn larger, then reduced, for clean edges
    s = size * over
    image = Image.new("RGBA", (s, s), (0, 0, 0, 0))
    pen = ImageDraw.Draw(image)
    edge = s * margin
    body = s - 2 * edge
    pen.rounded_rectangle([edge, edge, s - edge - 1, s - edge - 1], radius=body * 0.225, fill=RED)

    def snap(v: float) -> float:  # whole pixels keep the bars crisp at small sizes
        return max(1, round(v / over)) * over if size <= 64 else v

    h = snap(body * 0.54)
    thick, thin, gap, dot = snap(h * 0.27), snap(h * 0.10), snap(h * 0.13), snap(h * 0.21)
    x = (s - (thick + thin + dot + gap * 2)) / 2
    top = (s - h) / 2
    if size <= 64:
        x, top = round(x / over) * over, round(top / over) * over
    pen.rectangle([x, top, x + thick - 1, top + h - 1], fill=WHITE)
    x += thick + gap
    pen.rectangle([x, top, x + thin - 1, top + h - 1], fill=WHITE)
    x += thin + gap
    for y in (top + h * 0.33, top + h * 0.67):
        pen.ellipse([x, y - dot / 2, x + dot - 1, y + dot / 2 - 1], fill=WHITE)
    return image.resize((size, size), Image.Resampling.LANCZOS)


def main() -> None:
    out = Path(__file__).resolve().parent.parent / "Resources"
    draw(256, margin=0).save(out / "BrandMark.png", optimize=True)
    # iOS rounds the corners itself and wants no transparency.
    phone = Image.new("RGB", (1024, 1024), RED[:3])
    mark = draw(1024, margin=0)
    phone.paste(mark, (0, 0), mark)
    phone.save(out.parent.parent / "ios/App/Assets.xcassets/AppIcon.appiconset/icon.png", optimize=True)
    iconset = out / "AppIcon.iconset"
    shutil.rmtree(iconset, ignore_errors=True)
    iconset.mkdir()
    for size in (16, 32, 128, 256, 512):
        draw(size).save(iconset / f"icon_{size}x{size}.png")
        draw(size * 2).save(iconset / f"icon_{size}x{size}@2x.png")
    subprocess.run(["iconutil", "-c", "icns", str(iconset), "-o", str(out / "AppIcon.icns")], check=True)
    shutil.rmtree(iconset)


if __name__ == "__main__":
    main()
