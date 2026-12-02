#!/usr/bin/env python3
"""Renders the Manush Shield brand images from the same Material `shield_rounded`
glyph the app uses (ShieldMark in lib/src/ui/theme.dart).

    python3 tool/generate_branding.py

Outputs (assets/branding/):
  icon_full.png        legacy launcher icon (navy tile + glowing cyan shield)
  icon_foreground.png  adaptive-icon foreground (transparent, inside the safe zone)
  splash_logo.png      splash-screen logo
Then: dart run flutter_launcher_icons && dart run flutter_native_splash:create
"""
import os, subprocess
from PIL import Image, ImageDraw, ImageFilter, ImageFont

NAVY = (11, 18, 32, 255)        # ShieldColors.background
CYAN = (34, 211, 238, 255)      # ShieldColors.cyan
GLYPH = chr(0xF016B)            # Icons.shield_rounded

flutter = os.path.realpath(subprocess.check_output(["which", "flutter"]).decode().strip())
FONT = os.path.join(os.path.dirname(flutter), "cache/artifacts/material_fonts/MaterialIcons-Regular.otf")
OUT = os.path.join(os.path.dirname(__file__), "..", "assets", "branding")


def shield_mark(size, circle_ratio=0.62, glyph_ratio=0.62, glow=True):
    """Cyan shield on a translucent cyan disc with a soft glow — same as ShieldMark."""
    img = Image.new("RGBA", (size, size), (0, 0, 0, 0))
    c = size / 2
    r = size * circle_ratio / 2
    if glow:
        halo = Image.new("RGBA", (size, size), (0, 0, 0, 0))
        ImageDraw.Draw(halo).ellipse((c - r * 1.05, c - r * 1.05, c + r * 1.05, c + r * 1.05), fill=(34, 211, 238, 90))
        img = Image.alpha_composite(img, halo.filter(ImageFilter.GaussianBlur(size * 0.06)))
    disc = Image.new("RGBA", (size, size), (0, 0, 0, 0))
    ImageDraw.Draw(disc).ellipse((c - r, c - r, c + r, c + r), fill=(34, 211, 238, 34))
    img = Image.alpha_composite(img, disc)

    font = ImageFont.truetype(FONT, int(r * 2 * glyph_ratio))
    layer = Image.new("RGBA", (size, size), (0, 0, 0, 0))
    d = ImageDraw.Draw(layer)
    box = d.textbbox((0, 0), GLYPH, font=font)
    w, h = box[2] - box[0], box[3] - box[1]
    d.text((c - w / 2 - box[0], c - h / 2 - box[1]), GLYPH, font=font, fill=CYAN)
    return Image.alpha_composite(img, layer)


def main():
    os.makedirs(OUT, exist_ok=True)
    # Legacy icon: rounded navy tile
    full = Image.new("RGBA", (1024, 1024), (0, 0, 0, 0))
    ImageDraw.Draw(full).rounded_rectangle((0, 0, 1023, 1023), radius=220, fill=NAVY)
    full = Image.alpha_composite(full, shield_mark(1024, circle_ratio=0.74))
    full.save(os.path.join(OUT, "icon_full.png"))
    # Adaptive foreground: keep inside the 66% safe zone
    shield_mark(1024, circle_ratio=0.56).save(os.path.join(OUT, "icon_foreground.png"))
    # Splash logo
    shield_mark(768, circle_ratio=0.8).save(os.path.join(OUT, "splash_logo.png"))
    print("written to", os.path.abspath(OUT))


if __name__ == "__main__":
    main()
