"""Rebuild the embedded Inno artwork from the shipping icons with Pillow."""

from pathlib import Path

from PIL import Image, ImageOps

OUT = Path(__file__).resolve().parent
ROOT = OUT.parents[1]
CAT = ROOT / "ClashElectron/app.ico"
EDITIONS = {
    "Classic": (CAT, "#DDEBFA", "#142C48"),
    "MIUIX": (CAT, "#E7E5FF", "#292646"),
    "Native": (ROOT / "ClashNative/desktop/assets/cfw.ico", "#E1E8FF", "#202D50"),
    "Modern": (ROOT / "ClashModern/app/windows/runner/resources/app_icon.ico", "#DCEEFF", "#102E52"),
}


def render(name, icon, background, dark):
    mark = icon.convert("RGBA")
    mark = mark.crop(mark.getbbox())
    if name != "Modern" and dark:
        # Retain the eyes and fine outline against a dark panel.
        alpha = mark.getchannel("A")
        mark = ImageOps.colorize(mark.convert("L"), "#B4D6FA", "#102448", mid="#87B7EB", midpoint=108)
        mark.putalpha(alpha)
    for suffix, size, width in [("panel", (540, 880), 252), ("small", (160, 160), 112)]:
        image = Image.new("RGB", size, background)
        logo = ImageOps.contain(mark, (width, width), Image.Resampling.LANCZOS)
        image.paste(logo, ((image.width - logo.width) // 2, (image.height - logo.height) // 2), logo)
        image.save(OUT / f"{name}-{'dark' if dark else 'light'}-{suffix}.png", optimize=True)


if __name__ == "__main__":
    for edition, (source, light, night) in EDITIONS.items():
        with Image.open(source) as original:
            render(edition, original, light, False)
            render(edition, original, night, True)
