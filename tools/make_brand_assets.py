"""Draws the app icon and the installer bitmaps in the Yellow Spring colours.

The icon is a neutral tile motif (old suite -> new suite). It is deliberately not the Yellow Spring logo.
Run from the repository root: python3 tools/make_brand_assets.py
"""
from pathlib import Path
from PIL import Image, ImageDraw, ImageFont

PURPLE, MID, LIGHT, YELLOW, WHITE = "#6F2C91", "#8A4FAB", "#E6D8EF", "#F3E04F", "#FFFFFF"
ROOT = Path(__file__).resolve().parent.parent
FONTS = "/usr/share/fonts/truetype/open-sans/"


def icon(size: int) -> Image.Image:
    s = size * 8
    im = Image.new("RGBA", (s, s), (0, 0, 0, 0))
    d = ImageDraw.Draw(im)
    d.rounded_rectangle((0, 0, s - 1, s - 1), radius=s * 0.22, fill=PURPLE)
    g, a, w = s * 0.07, s * 0.20, s * 0.265
    for col in range(2):
        for row in range(2):
            x, y = a + col * (w + g), a + row * (w + g)
            new = col == 1 and row == 0
            d.rounded_rectangle((x, y, x + w, y + w), radius=s * 0.05, fill=YELLOW if new else MID)
    # The arrow lifts one tile out of the old grid into the new one.
    x, y = a + (w + g), a + (w + g)
    d.rounded_rectangle((x, y, x + w, y + w), radius=s * 0.05, fill=LIGHT)
    cx = x + w / 2
    d.polygon([(cx, y + w * .18), (x + w * .80, y + w * .52), (x + w * .20, y + w * .52)], fill=PURPLE)
    d.rectangle((cx - w * .11, y + w * .46, cx + w * .11, y + w * .82), fill=PURPLE)
    return im.resize((size, size), Image.LANCZOS)


def font(name: str, size: int):
    return ImageFont.truetype(f"{FONTS}OpenSans-{name}.ttf", size)


def dialog_bitmap() -> Image.Image:
    k = 4
    im = Image.new("RGB", (493 * k, 312 * k), WHITE)
    d = ImageDraw.Draw(im)
    d.rectangle((0, 0, 164 * k, 312 * k), fill=PURPLE)
    d.rectangle((164 * k, 0, 167 * k, 312 * k), fill=YELLOW)
    big = icon(64 * k)
    im.paste(big, (22 * k, 26 * k), big)
    d.rounded_rectangle((22 * k, 26 * k, 86 * k, 90 * k), radius=14 * k, outline=MID, width=k)
    d.text((22 * k, 108 * k), "Yellow Spring", font=font("Bold", 17 * k), fill=YELLOW)
    d.text((22 * k, 134 * k), "Office Migrator", font=font("Semibold", 13 * k), fill=WHITE)
    d.text((22 * k, 270 * k), "ICT kan slimmer.\nHet kan.", font=font("Regular", 10 * k), fill=LIGHT, spacing=2 * k)
    return im.resize((493, 312), Image.LANCZOS)


def banner_bitmap() -> Image.Image:
    k = 4
    im = Image.new("RGB", (493 * k, 58 * k), WHITE)
    d = ImageDraw.Draw(im)
    d.rectangle((0, 55 * k, 493 * k, 58 * k), fill=PURPLE)
    d.rectangle((423 * k, 55 * k, 493 * k, 58 * k), fill=YELLOW)
    small = icon(36 * k)
    im.paste(small, (442 * k, 9 * k), small)
    return im.resize((493, 58), Image.LANCZOS)


if __name__ == "__main__":
    assets = ROOT / "src/YS.OfficeMigrator.App/Assets"
    assets.mkdir(parents=True, exist_ok=True)
    sizes = [16, 20, 24, 32, 40, 48, 64, 128, 256]
    frames = [icon(n) for n in sizes]
    frames[-1].save(assets / "app.ico", sizes=[(n, n) for n in sizes], append_images=frames[:-1])
    dialog_bitmap().save(ROOT / "installer/dialog.bmp")
    banner_bitmap().save(ROOT / "installer/banner.bmp")
