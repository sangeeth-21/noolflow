"""Turn the source logo (white background) into clean, transparent brand assets.

Usage: python3 tool/make_logo.py <source.png>
Outputs into assets/logo/.
"""
import sys
from collections import Counter
from pathlib import Path

from PIL import Image

src = Image.open(sys.argv[1]).convert("RGB")
out = Path(__file__).resolve().parent.parent / "assets" / "logo"
out.mkdir(parents=True, exist_ok=True)

# --- 1. Find the two brand colours (most common saturated / dark pixels) ---
px = src.get_flattened_data() if hasattr(src, "get_flattened_data") else src.getdata()
orange = Counter(p for p in px if p[0] > 200 and p[1] < 120 and p[2] < 60).most_common(1)[0][0]
navy = Counter(p for p in px if p[0] < 40 and p[1] < 50 and p[2] > 50).most_common(1)[0][0]
print("orange #%02X%02X%02X" % orange)
print("navy   #%02X%02X%02X" % navy)

# --- 2. White -> transparent, with soft anti-aliased edges ---
w, h = src.size
rgba = Image.new("RGBA", (w, h))
sp, dp = src.load(), rgba.load()
for y in range(h):
    for x in range(w):
        r, g, b = sp[x, y]
        # distance from white decides opacity (0 = white, 255 = full colour)
        a = min(255, int((255 - min(r, g, b)) * 1.6))
        if a < 12:
            dp[x, y] = (0, 0, 0, 0)
        else:
            # snap colour to the nearest brand colour for crisp, flat shapes
            col = orange if r > b else navy
            dp[x, y] = (*col, a)

# --- 3. Trim and square it with even padding ---
bbox = rgba.getbbox()
logo = rgba.crop(bbox)
side = max(logo.size)


def square(img, pad_ratio, bg=(0, 0, 0, 0)):
    s = int(side * (1 + 2 * pad_ratio))
    canvas = Image.new("RGBA", (s, s), bg)
    canvas.paste(img, ((s - img.width) // 2, (s - img.height) // 2), img)
    return canvas


square(logo, 0.02).resize((1024, 1024), Image.LANCZOS).save(out / "logo.png")
# App icon: logo on white with comfortable margin
square(logo, 0.14, (255, 255, 255, 255)).resize((1024, 1024), Image.LANCZOS).save(out / "icon.png")
# Android adaptive foreground: logo must sit inside the 66% safe zone
square(logo, 0.42).resize((1024, 1024), Image.LANCZOS).save(out / "icon_foreground.png")
# Splash: centred mark
square(logo, 0.02).resize((768, 768), Image.LANCZOS).save(out / "splash.png")
print("written to", out)
