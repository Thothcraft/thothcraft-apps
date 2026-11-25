#!/usr/bin/env python3
"""Generate the Thothcraft brand kit (logos, favicon, device art, tutorials).

Output: thothcraft-omi/brand/ (committed) + copies of in-app assets into
app/assets/images/. Palette and the Thoth Cell geometry match the website
(website/public/brand/thoth-cell*.svg).
"""
from pathlib import Path
from PIL import Image, ImageDraw, ImageFont

ROOT = Path(__file__).resolve().parents[1] / "thothcraft-omi"
OUT = ROOT / "brand"
APP_IMG = ROOT / "app" / "assets" / "images"
FONT = "C:/Windows/Fonts/segoeui.ttf"
FONT_B = "C:/Windows/Fonts/segoeuib.ttf"

NAVY = (0x1F, 0x29, 0x37, 255)
INK = (0x11, 0x11, 0x0F, 255)
CREAM = (0xF4, 0xF1, 0xE9, 255)
RUST = (0xA3, 0x50, 0x2E, 255)
STONE = (0x8A, 0x84, 0x74, 255)
DIM = (0x3A, 0x37, 0x2E, 255)


def font(size, bold=False):
    return ImageFont.truetype(FONT_B if bold else FONT, size)


def cell(size, dark_bg=True):
    """Thoth Cell mark on transparent background (64-unit geometry)."""
    img = Image.new("RGBA", (size, size), (0, 0, 0, 0))
    d = ImageDraw.Draw(img)
    s = size / 64.0
    P = lambda x, y: (x * s, y * s)
    top, left = (DIM, CREAM) if dark_bg else (CREAM, INK)
    edge = CREAM if dark_bg else INK
    d.polygon([P(32, 6), P(54.5, 19), P(32, 32), P(9.5, 19)], fill=top)
    d.polygon([P(9.5, 19), P(32, 32), P(32, 58), P(9.5, 45)], fill=left)
    d.polygon([P(32, 32), P(54.5, 19), P(54.5, 45), P(32, 58)], fill=RUST)
    w = max(1, int(0.5 * s))
    for a in [(24.5, 10.33, 47, 23.33), (17, 14.67, 39.5, 27.67), (39.5, 10.33, 17, 23.33),
              (47, 14.67, 24.5, 27.67), (32, 40.67, 54.5, 27.67), (32, 49.33, 54.5, 36.33),
              (39.5, 27.67, 39.5, 53.67), (47, 23.33, 47, 49.33)]:
        d.line([P(a[0], a[1]), P(a[2], a[3])], fill=(244, 241, 233, 82), width=w)
    for a in [(9.5, 27.67, 32, 40.67), (9.5, 36.33, 32, 49.33), (17, 23.33, 17, 49.33), (24.5, 27.67, 24.5, 53.67)]:
        d.line([P(a[0], a[1]), P(a[2], a[3])], fill=(17, 17, 15, 71), width=w)
    d.line([P(32, 6), P(54.5, 19), P(54.5, 45), P(32, 58), P(9.5, 45), P(9.5, 19), P(32, 6)],
           fill=edge, width=max(1, int(0.9 * s)), joint="curve")
    r = 7.5 * s
    d.ellipse([32 * s - r, 32 * s - r, 32 * s + r, 32 * s + r], outline=CREAM, width=max(1, int(0.9 * s)))
    r = 4 * s
    d.ellipse([32 * s - r, 32 * s - r, 32 * s + r, 32 * s + r], fill=CREAM)
    return img


def lockup(dark_bg=True, h=256):
    fg = CREAM if dark_bg else INK
    f = font(int(h * 0.42), bold=True)
    text = "Thothcraft"
    tw = int(ImageDraw.Draw(Image.new("RGB", (1, 1))).textlength(text, font=f))
    img = Image.new("RGBA", (h + int(h * 0.15) + tw + int(h * 0.1), h), (0, 0, 0, 0))
    img.paste(cell(h, dark_bg), (0, 0), cell(h, dark_bg))
    ImageDraw.Draw(img).text((h + int(h * 0.15), h // 2), text, font=f, fill=fg, anchor="lm")
    return img


def on_bg(img, bg, pad=48):
    out = Image.new("RGBA", (img.width + 2 * pad, img.height + 2 * pad), bg)
    out.paste(img, (pad, pad), img)
    return out


def app_icon(size=1024):
    img = Image.new("RGBA", (size, size), (0, 0, 0, 0))
    ImageDraw.Draw(img).rounded_rectangle([48, 48, size - 48, size - 48], radius=180, fill=NAVY)
    c = cell(int(size * 0.58))
    o = (size - c.width) // 2
    img.paste(c, (o, o), c)
    return img


def tutorial(title, device_icon, steps, path):
    """Portrait 1080x1350 setup card: icon, title, numbered steps."""
    W, H = 1080, 1350
    img = Image.new("RGBA", (W, H), NAVY)
    d = ImageDraw.Draw(img)
    m = cell(90)
    img.paste(m, (72, 64), m)
    d.text((180, 109), "Thothcraft", font=font(44, True), fill=CREAM, anchor="lm")
    icon = Image.open(device_icon).convert("RGBA").resize((300, 300))
    img.paste(icon, ((W - 300) // 2, 210), icon)
    d.text((W // 2, 580), title, font=font(64, True), fill=CREAM, anchor="mm")
    y = 680
    for i, step in enumerate(steps, 1):
        d.ellipse([90, y, 150, y + 60], fill=RUST)
        d.text((120, y + 30), str(i), font=font(34, True), fill=CREAM, anchor="mm")
        words, line, lines = step.split(), "", []
        for w in words:
            trial = f"{line} {w}".strip()
            if d.textlength(trial, font=font(38)) > W - 260:
                lines.append(line)
                line = w
            else:
                line = trial
        lines.append(line)
        for j, ln in enumerate(lines):
            d.text((180, y + 8 + j * 48), ln, font=font(38), fill=CREAM)
        y += max(100, 48 * len(lines) + 40)
    d.text((W // 2, H - 70), "thothcraft.com", font=font(32), fill=STONE, anchor="mm")
    img.convert("RGB").save(path, quality=92)


def main():
    OUT.mkdir(exist_ok=True)
    (OUT / "logo").mkdir(exist_ok=True)
    (OUT / "devices").mkdir(exist_ok=True)
    (OUT / "tutorials").mkdir(exist_ok=True)
    for size in (64, 256, 1024):
        cell(size, True).save(OUT / "logo" / f"thoth-cell-{size}.png")
        cell(size, False).save(OUT / "logo" / f"thoth-cell-light-{size}.png")
    lockup(True).save(OUT / "logo" / "thothcraft-lockup-dark.png")
    lockup(False).save(OUT / "logo" / "thothcraft-lockup-light.png")
    on_bg(lockup(True), NAVY).save(OUT / "logo" / "thothcraft-lockup-on-navy.png")
    icon = app_icon()
    icon.save(OUT / "logo" / "app-icon-1024.png")
    icon.resize((48, 48), Image.LANCZOS).save(OUT / "logo" / "favicon-48.png")
    icon.resize((180, 180), Image.LANCZOS).save(OUT / "logo" / "apple-touch-icon.png")
    lockup(True, 128).save(APP_IMG / "Logo Text White.png")

    roles = {
        "room1": ("Set up Room1", [
            "Plug Room1 into power near the room's front wall, radar facing in.",
            "Open the Thothcraft app and sign in — Room1 appears under Devices.",
            "Connect it to Wi-Fi from the app, then open Room layout.",
            "Name each zone and run Calibrate zones (empty room, then each zone).",
        ]),
        "necklace": ("Wear the Necklace", [
            "Charge it until the light turns solid.",
            "Open the Thothcraft app → Devices → Necklace → Connect.",
            "Wear it at chest height, microphone facing out.",
            "Talk normally — conversations appear in your history.",
        ]),
        "watch": ("Pair the Watch", [
            "Wake the watch with the side button.",
            "Keep it near Room1 or your phone; open the Thothcraft app.",
            "The face shows 'linked' once the app connects.",
            "Run Calibrate: stand, sit and sleep for about a minute each.",
        ]),
        "earbuds": ("Pair the Earbuds", [
            "Open the case near Room1 with both buds seated.",
            "In the app, open Devices → Earbuds and follow Connect.",
            "Wear both buds — head motion and voice cues turn on.",
            "Use Test voice cue in Wearable sensors to confirm.",
        ]),
    }
    for role, (title, steps) in roles.items():
        src = APP_IMG / f"device-{role}.png"
        Image.open(src).save(OUT / "devices" / f"{role}.png")
        tutorial(title, src, steps, OUT / "tutorials" / f"setup-{role}.jpg")
        tutorial(title, src, steps, APP_IMG / f"tutorial-{role}.jpg")
    print("brand kit ->", OUT)


if __name__ == "__main__":
    main()
