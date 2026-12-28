#!/usr/bin/env python3
"""Build iPhone Duo App Store frames for ProTune.

Sizes from Apple's screenshot specifications:
  outer 1398×2034, inner 2007×2853 (portrait).

If docs/asc/screenshots/en-US/duo-raw/{outer,inner}-0N.png exist, those
simulator captures are framed. Otherwise this writes labeled mock frames
that show the Duo layout: stacked finder on the outer display, preview
beside recipes / looks / edit tools on the inner display.

Usage: python3 docs/asc/screenshots/en-US/make_duo_screenshots.py
"""
from __future__ import annotations

from pathlib import Path

from PIL import Image, ImageDraw, ImageFont

HERE = Path(__file__).resolve().parent
RAW = HERE / "duo-raw"
FONTS = HERE / "fonts"
SCENE = HERE / "source" / "viewfinder-scene.jpg"

OUTER = (1398, 2034)
INNER = (2007, 2853)

AMBER = (224, 168, 18)
INK = (245, 245, 247)
MUTED = (168, 168, 172)
BG = (17, 17, 17)
CARD = (28, 28, 30)

SHOTS = [
    ("01-hero", "Real camera dials,\nset in one tap.", "On-device Auto Optimize tunes shutter, ISO, white balance and color."),
    ("02-auto-optimize-hsl", "Dial in light and\ncolor automatically.", "See every setting that moved, including Hue, Saturation and Luminosity."),
    ("03-creative-looks", "Pick the look\nbefore you shoot.", "Capture grades with intensity you control."),
    ("04-video-mode", "Roll video with\nyour camera settings.", "Switch beside the shutter. Your settings and Creative Look bake in."),
    ("05-edit-tab", "Tap a quick edit,\nor describe it.", "Brighten, warm up, crop, or add text — saved as a fresh copy."),
]


def font(size: int, weight: str = "ExtraBold") -> ImageFont.FreeTypeFont:
    name = {"ExtraBold": "Inter-ExtraBold.ttf", "SemiBold": "Inter-SemiBold.ttf", "Bold": "Inter-Bold.ttf"}[weight]
    return ImageFont.truetype(str(FONTS / name), size)


def cover(im: Image.Image, size: tuple[int, int]) -> Image.Image:
    tw, th = size
    scale = max(tw / im.width, th / im.height)
    nw, nh = round(im.width * scale), round(im.height * scale)
    im = im.resize((nw, nh), Image.LANCZOS)
    left, top = (nw - tw) // 2, (nh - th) // 2
    return im.crop((left, top, left + tw, top + th))


def caption(draw: ImageDraw.ImageDraw, w: int, hero: str, sub: str, scale: float) -> int:
    y = round(72 * scale)
    f = font(round(78 * scale))
    for line in hero.split("\n"):
        tw = draw.textlength(line, font=f)
        draw.text(((w - tw) / 2, y), line, font=f, fill=INK)
        y += round(90 * scale)
    fs = font(round(32 * scale), "SemiBold")
    tw = draw.textlength(sub, font=fs)
    if tw > w - 80:
        fs = font(round(26 * scale), "SemiBold")
        tw = draw.textlength(sub, font=fs)
    draw.text(((w - tw) / 2, y + 8), sub, font=fs, fill=AMBER)
    return y + round(70 * scale)


def shutter_row(draw: ImageDraw.ImageDraw, box: tuple[int, int, int, int], video: bool) -> None:
    x0, y0, x1, y1 = box
    cy = y1 - 78
    # Photo/Video left of the shutter, with a gap so the labels never collide.
    draw.rounded_rectangle((x0 + 24, cy - 22, x0 + 196, cy + 22), 18, fill=(20, 20, 22))
    draw.text((x0 + 38, cy - 12), "PHOTO", font=font(16, "Bold"), fill=INK if not video else MUTED)
    draw.text((x0 + 118, cy - 12), "VIDEO", font=font(16, "Bold"), fill=AMBER if video else MUTED)
    cx = (x0 + x1) // 2
    draw.ellipse((cx - 38, cy - 38, cx + 38, cy + 38), outline=INK, width=4)
    draw.ellipse((cx - 28, cy - 28, cx + 28, cy + 28), fill=(220, 48, 48) if video else AMBER)
    draw.rounded_rectangle((x1 - 168, cy - 24, x1 - 28, cy + 24), 20, fill=AMBER)
    draw.text((x1 - 148, cy - 12), "Optimize", font=font(18, "Bold"), fill=(18, 18, 18))


def draw_outer_ui(kind: str) -> Image.Image:
    w, h = 932, 1356  # half of 3x outer, later scaled
    im = Image.new("RGB", (w, h), BG)
    scene = cover(Image.open(SCENE).convert("RGB"), (w, h))
    im.paste(scene, (0, 0))
    d = ImageDraw.Draw(im, "RGBA")
    d.rectangle((0, 0, w, 120), fill=(0, 0, 0, 90))
    d.ellipse((28, 36, 84, 92), fill=(20, 20, 22, 200))
    d.ellipse((w - 84, 36, w - 28, 92), fill=(20, 20, 22, 200))
    d.rounded_rectangle((w - 250, 40, w - 150, 88), 20, fill=AMBER)
    d.text((w - 228, 52), "Pro", font=font(20, "Bold"), fill=(18, 18, 18))
    if kind.startswith("02"):
        d.rounded_rectangle((36, h - 280, 420, h - 200), 16, fill=(16, 16, 18, 220))
        d.text((52, h - 262), "1/1000s  ISO 50  −0.3 EV  5600K", font=font(18, "SemiBold"), fill=INK)
        d.text((52, h - 234), "H +2°   S +8   L +4", font=font(18, "SemiBold"), fill=AMBER)
    if kind.startswith("03"):
        d.rounded_rectangle((w - 92, 220, w - 28, 520), 28, fill=(16, 16, 18, 210))
        for i, name in enumerate(["Orig", "Gold", "Ink", "Film"]):
            d.ellipse((w - 80, 240 + i * 68, w - 40, 280 + i * 68), fill=AMBER if i == 1 else (60, 60, 64))
    shutter_row(d, (0, 0, w, h), video=kind.startswith("04"))
    if kind.startswith("05"):
        im = Image.new("RGB", (w, h), (18, 18, 22))
        d = ImageDraw.Draw(im)
        d.text((36, 48), "Edit", font=font(36), fill=INK)
        photo = cover(Image.open(SCENE).convert("RGB"), (w - 80, 420))
        im.paste(photo, (40, 120))
        d.rounded_rectangle((40, 580, 220, 628), 18, fill=CARD)
        d.text((58, 592), "Brighten", font=font(18, "SemiBold"), fill=INK)
        d.rounded_rectangle((236, 580, 460, 628), 18, fill=CARD)
        d.text((254, 592), "Warmer look", font=font(18, "SemiBold"), fill=INK)
        d.rounded_rectangle((40, h - 120, w - 40, h - 56), 22, fill=CARD)
        d.text((60, h - 102), "Describe an edit…", font=font(20, "SemiBold"), fill=MUTED)
    return im


def draw_inner_ui(kind: str) -> Image.Image:
    w, h = 1338, 1902
    im = Image.new("RGB", (w, h), BG)
    d = ImageDraw.Draw(im)
    split = int(w * 0.62)
    if kind.startswith("05"):
        photo = cover(Image.open(SCENE).convert("RGB"), (split, h))
        im.paste(photo, (0, 0))
        d.rectangle((split, 0, w, h), fill=(18, 18, 22))
        d.text((split + 28, 36), "Edit", font=font(32), fill=INK)
        d.text((split + 28, 100), "Describe an edit — e.g. “Make it warmer”.", font=font(20, "SemiBold"), fill=MUTED)
        for i, label in enumerate(["Brighten", "Black and white", "More vivid", "Warmer look"]):
            y = 180 + i * 64
            d.rounded_rectangle((split + 28, y, w - 28, y + 48), 16, fill=CARD)
            d.text((split + 48, y + 12), label, font=font(20, "SemiBold"), fill=INK)
        d.rounded_rectangle((split + 28, h - 100, w - 28, h - 40), 20, fill=CARD)
        d.text((split + 48, h - 84), "Describe an edit…", font=font(20, "SemiBold"), fill=MUTED)
        return im

    scene = cover(Image.open(SCENE).convert("RGB"), (split, h))
    im.paste(scene, (0, 0))
    d.rectangle((split, 0, w, h), fill=(22, 22, 24))
    d.text((split + 28, 36), "On this shot", font=font(16, "Bold"), fill=MUTED)
    title = "Live camera" if not kind.startswith("03") else "Golden Hour"
    d.text((split + 28, 64), title, font=font(28), fill=INK)
    d.rounded_rectangle((split + 28, 120, w - 28, 176), 22, fill=AMBER)
    d.text((split + 120, 134), "Auto Optimize", font=font(20, "Bold"), fill=(18, 18, 18))
    tabs = [("Recipes", True), ("Controls", False), ("Looks", kind.startswith("03"))]
    if kind.startswith("03"):
        tabs = [("Recipes", False), ("Controls", False), ("Looks", True)]
    x = split + 28
    for label, on in tabs:
        tw = 110
        d.rounded_rectangle((x, 200, x + tw, 240), 16, fill=AMBER if on else CARD)
        d.text((x + 16, 210), label, font=font(16, "Bold"), fill=(18, 18, 18) if on else MUTED)
        x += tw + 10
    rows = ["Leading Lines", "Golden Hour", "Low Angle", "HDR", "Panning"]
    if kind.startswith("03"):
        rows = ["Original", "Golden Hour", "Mono Ink", "Teal & Orange", "Film Grain"]
    if kind.startswith("02"):
        rows = ["1/1000s → 1/250s", "ISO 50 → 100", "H +2°", "S +8", "L +4"]
    for i, row in enumerate(rows):
        y = 270 + i * 72
        d.rounded_rectangle((split + 28, y, w - 28, y + 60), 14, fill=CARD)
        d.text((split + 48, y + 16), row, font=font(20, "SemiBold"), fill=INK)
    shutter_row(d, (0, 0, split, h), video=kind.startswith("04"))
    return im


def frame_capture(raw: Path, size: tuple[int, int], hero: str, sub: str) -> Image.Image:
    canvas = Image.new("RGB", size, BG)
    d = ImageDraw.Draw(canvas)
    scale = size[0] / 1398
    top = caption(d, size[0], hero, sub, scale)
    shot = Image.open(raw).convert("RGB")
    max_w = int(size[0] * 0.86)
    max_h = size[1] - top - 48
    shot.thumbnail((max_w, max_h), Image.LANCZOS)
    canvas.paste(shot, ((size[0] - shot.width) // 2, top))
    return canvas


def mock_frame(ui: Image.Image, size: tuple[int, int], hero: str, sub: str) -> Image.Image:
    canvas = Image.new("RGB", size, BG)
    d = ImageDraw.Draw(canvas)
    scale = size[0] / 1398
    top = caption(d, size[0], hero, sub, scale)
    max_w = int(size[0] * 0.94)
    max_h = size[1] - top - 36
    ui = ui.copy()
    ui.thumbnail((max_w, max_h), Image.LANCZOS)
    canvas.paste(ui, ((size[0] - ui.width) // 2, top))
    return canvas


def save_rgb(im: Image.Image, path: Path) -> None:
    im.convert("RGB").save(path, "PNG")
    print(f"wrote {path.name} {im.size[0]}x{im.size[1]}")


def main() -> None:
    used_raw = False
    for slug, hero, sub in SHOTS:
        outer_raw = RAW / f"outer-{slug[:2]}.png"
        inner_raw = RAW / f"inner-{slug[:2]}.png"
        if outer_raw.exists():
            used_raw = True
            save_rgb(frame_capture(outer_raw, OUTER, hero, sub), HERE / f"iphone-duo-outer-{slug}.png")
        else:
            save_rgb(mock_frame(draw_outer_ui(slug), OUTER, hero, sub), HERE / f"iphone-duo-outer-{slug}.png")
        if inner_raw.exists():
            used_raw = True
            save_rgb(frame_capture(inner_raw, INNER, hero, sub), HERE / f"iphone-duo-inner-{slug}.png")
        else:
            save_rgb(mock_frame(draw_inner_ui(slug), INNER, hero, sub), HERE / f"iphone-duo-inner-{slug}.png")
    print("source:", "simulator captures" if used_raw else "layout mockups")


if __name__ == "__main__":
    main()
