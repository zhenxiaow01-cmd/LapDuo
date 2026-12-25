#!/usr/bin/env python3
"""
Generates 2x-supersampled 1024x1024 opaque RGB App Icons for LapDuo (Default, Dark, Tinted):
Depicts a precision CNC anodized half-folded iPhone Duo mini-laptop:
- Upper display: pure edge-to-edge remote terminal/desktop glow + crisp pointer arrow
- Center crease: illuminated amber anodized hinge bar
- Lower display: top row of AI Macro pills + machined Taptic trackpad & left/right micro-switches
"""

from __future__ import annotations

from pathlib import Path
from PIL import Image, ImageDraw, ImageFilter

ROOT = Path(__file__).resolve().parent.parent
ICON_DIR = ROOT / "App" / "Assets.xcassets" / "AppIcon.appiconset"


def render_variant(mode: str) -> Image.Image:
    S = 2048  # 2x supersampling -> downsampled with Lanczos to 1024x1024
    if mode == "tinted":
        bg_top = (18, 18, 20)
        bg_bot = (8, 8, 10)
        accent = (238, 238, 242)
        cyan = (195, 195, 205)
        frame_fill = (32, 32, 36)
        screen_fill = (14, 14, 16)
        deck_fill = (26, 26, 30)
    elif mode == "dark":
        bg_top = (14, 16, 22)
        bg_bot = (6, 7, 10)
        accent = (255, 140, 0)
        cyan = (56, 189, 248)
        frame_fill = (28, 32, 42)
        screen_fill = (10, 14, 22)
        deck_fill = (20, 23, 30)
    else:
        bg_top = (22, 25, 34)
        bg_bot = (10, 12, 17)
        accent = (255, 138, 0)
        cyan = (56, 189, 248)
        frame_fill = (34, 39, 50)
        screen_fill = (12, 17, 28)
        deck_fill = (24, 28, 37)

    img = Image.new("RGB", (S, S), bg_bot)
    draw = ImageDraw.Draw(img)

    # Vertical anodized gradient background
    for y in range(S):
        t = y / (S - 1)
        r = int(bg_top[0] * (1 - t) + bg_bot[0] * t)
        g = int(bg_top[1] * (1 - t) + bg_bot[1] * t)
        b = int(bg_top[2] * (1 - t) + bg_bot[2] * t)
        draw.line([(0, y), (S, y)], fill=(r, g, b))

    # Subtle ambient glow behind the half-folded device
    glow = Image.new("RGBA", (S, S), (0, 0, 0, 0))
    gdraw = ImageDraw.Draw(glow)
    gdraw.ellipse((340, 320, 1708, 1680), fill=(accent[0], accent[1], accent[2], 38))
    glow = glow.filter(ImageFilter.GaussianBlur(radius=140))
    img = Image.alpha_composite(img.convert("RGBA"), glow).convert("RGB")
    draw = ImageDraw.Draw(img)

    # Upper Half-Folded Screen (perspective trapezoid tilted open like a laptop)
    up_top_l = (470, 290)
    up_top_r = (1578, 290)
    up_bot_r = (1648, 960)
    up_bot_l = (400, 960)
    draw.polygon([up_top_l, up_top_r, up_bot_r, up_bot_l], fill=frame_fill, outline=(95, 105, 125), width=8)

    # Upper 100% unobstructed inner display canvas
    in_top_l = (506, 326)
    in_top_r = (1542, 326)
    in_bot_r = (1606, 932)
    in_bot_l = (442, 932)
    draw.polygon([in_top_l, in_top_r, in_bot_r, in_bot_l], fill=screen_fill, outline=(accent[0], accent[1], accent[2]), width=4)

    # Simulated IDE / Terminal lines on upper display (zero toolbar chrome!)
    line_specs = [
        (560, 420, 1080, accent),
        (552, 486, 1360, cyan),
        (544, 552, 1220, (180, 192, 210)),
        (536, 618, 980, (130, 145, 168)),
        (528, 684, 1410, cyan),
        (520, 750, 890, accent),
    ]
    for x0, y0, x1, col in line_specs:
        draw.rounded_rectangle((x0, y0, x1, y0 + 22), radius=11, fill=col)

    # Crisp Remote Cursor Pointer Arrow on upper display
    cx, cy = 1230, 610
    cursor_pts = [
        (cx, cy),
        (cx, cy + 175),
        (cx + 48, cy + 134),
        (cx + 88, cy + 206),
        (cx + 118, cy + 190),
        (cx + 78, cy + 118),
        (cx + 146, cy + 118),
    ]
    draw.polygon(cursor_pts, fill=(255, 255, 255), outline=(12, 14, 18), width=8)

    # Glowing Anodized Hinge Crease Cylinder
    draw.rounded_rectangle((376, 954, 1672, 1006), radius=24, fill=(48, 54, 68), outline=(110, 120, 142), width=5)
    draw.rounded_rectangle((790, 972, 1258, 988), radius=8, fill=accent)

    # Lower Foldable Deck (tilted forward toward user like a laptop base)
    lo_top_l = (400, 1004)
    lo_top_r = (1648, 1004)
    lo_bot_r = (1796, 1736)
    lo_bot_l = (252, 1736)
    draw.polygon([lo_top_l, lo_top_r, lo_bot_r, lo_bot_l], fill=frame_fill, outline=(105, 116, 138), width=8)

    deck_top_l = (438, 1038)
    deck_top_r = (1610, 1038)
    deck_bot_r = (1742, 1696)
    deck_bot_l = (306, 1696)
    draw.polygon([deck_top_l, deck_top_r, deck_bot_r, deck_bot_l], fill=deck_fill)

    # Top Row on Lower Deck: Illuminated AI Shortcut Macro Keycaps
    macro_cols = [accent, cyan, (46, 204, 113) if mode != "tinted" else accent, (185, 195, 212)]
    mx_start = 466
    mw = 260
    mgap = 26
    for i, mcol in enumerate(macro_cols):
        x0 = mx_start + i * (mw + mgap)
        draw.rounded_rectangle((x0, 1066, x0 + mw, 1148), radius=22, fill=(38, 44, 58), outline=mcol, width=5)
        draw.rounded_rectangle((x0 + 34, 1080, x0 + mw - 34, 1092), radius=6, fill=mcol)
        draw.rounded_rectangle((x0 + 46, 1110, x0 + mw - 64, 1126), radius=8, fill=(220, 226, 236))

    # Main Taptic Glass Trackpad + Right Knurled Scroll Strip + Micro-Switch Bar
    draw.rounded_rectangle((416, 1188, 1510, 1554), radius=32, fill=(17, 20, 27), outline=(76, 86, 106), width=5)
    # Right-edge scroll wheel strip
    draw.rounded_rectangle((1534, 1188, 1632, 1554), radius=24, fill=(34, 39, 52), outline=accent, width=4)
    for ry in range(1228, 1525, 36):
        draw.rounded_rectangle((1558, ry, 1608, ry + 10), radius=5, fill=accent)

    # Bottom Left / Drag-Lock / Right Micro-Switch Buttons
    draw.rounded_rectangle((386, 1578, 926, 1662), radius=20, fill=(38, 44, 58), outline=(82, 92, 112), width=4)
    draw.rounded_rectangle((948, 1578, 1100, 1662), radius=20, fill=accent)
    draw.rounded_rectangle((1122, 1578, 1662, 1662), radius=20, fill=(38, 44, 58), outline=(82, 92, 112), width=4)

    return img.resize((1024, 1024), Image.Resampling.LANCZOS)


def main() -> None:
    ICON_DIR.mkdir(parents=True, exist_ok=True)
    variants = {
        "AppIcon-Default.png": "default",
        "AppIcon-Dark.png": "dark",
        "AppIcon-Tinted.png": "tinted",
    }
    for filename, mode in variants.items():
        out_path = ICON_DIR / filename
        icon = render_variant(mode)
        assert icon.mode == "RGB" and icon.size == (1024, 1024)
        icon.save(out_path, format="PNG", optimize=True)
        print(f"Generated {out_path} ({out_path.stat().st_size} bytes)")


if __name__ == "__main__":
    main()
