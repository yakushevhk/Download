#!/usr/bin/env python3
"""Render checked-in branding PNGs from their vector sources.

Requires Pillow and CairoSVG:
    python3 -m pip install --user pillow cairosvg
"""

from pathlib import Path
import sys

try:
    import cairosvg
    from PIL import Image, ImageDraw, ImageFont
except ImportError as exc:  # pragma: no cover - helper script guard
    raise SystemExit(
        "missing dependency: python3 -m pip install --user pillow cairosvg"
    ) from exc

ROOT = Path(__file__).resolve().parents[1]
BRANDING = ROOT / "Resources" / "Branding"
SCREENSHOTS = ROOT / "docs" / "screenshots"
FONT_REGULAR = "/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf"
FONT_BOLD = "/usr/share/fonts/truetype/dejavu/DejaVuSans-Bold.ttf"


def render_svg(name: str, width: int, height: int) -> None:
    cairosvg.svg2png(
        url=str(BRANDING / f"{name}.svg"),
        write_to=str(BRANDING / f"{name}.png"),
        output_width=width,
        output_height=height,
    )


def font(path: str, size: int) -> ImageFont.FreeTypeFont:
    return ImageFont.truetype(path, size)


def cover(image: Image.Image, size: tuple[int, int]) -> Image.Image:
    scale = max(size[0] / image.width, size[1] / image.height)
    resized = image.resize(
        (round(image.width * scale), round(image.height * scale)),
        Image.Resampling.LANCZOS,
    )
    left = (resized.width - size[0]) // 2
    top = (resized.height - size[1]) // 2
    return resized.crop((left, top, left + size[0], top + size[1]))


def rounded_paste(
    canvas: Image.Image,
    image: Image.Image,
    position: tuple[int, int],
    radius: int,
) -> None:
    mask = Image.new("L", image.size, 0)
    draw = ImageDraw.Draw(mask)
    draw.rounded_rectangle((0, 0, image.width, image.height), radius=radius, fill=255)
    canvas.paste(image, position, mask)


def render_social() -> None:
    width, height = 1280, 640
    canvas = Image.new("RGBA", (width, height), "#101828")
    draw = ImageDraw.Draw(canvas)

    for left, right in [(-120, -10), (115, 175), (1035, 1095)]:
        overlay = Image.new("RGBA", (width, height), (0, 0, 0, 0))
        overlay_draw = ImageDraw.Draw(overlay)
        overlay_draw.polygon(
            [
                (left, height),
                (left + 370, -80),
                (left + 480, -80),
                (right + 110, height),
            ],
            fill=(36, 211, 238, 23),
        )
        canvas.alpha_composite(overlay)

    icon = Image.open(BRANDING / "SwiftLoadIcon.png").convert("RGBA")
    icon = icon.resize((96, 96), Image.Resampling.LANCZOS)
    canvas.alpha_composite(icon, (58, 62))

    regular = FONT_REGULAR if Path(FONT_REGULAR).exists() else None
    bold = FONT_BOLD if Path(FONT_BOLD).exists() else regular
    if regular is None or bold is None:
        raise SystemExit("DejaVu Sans fonts are required to render social artwork")

    draw.text((176, 74), "SwiftLoad", font=font(bold, 46), fill="white")
    draw.text(
        (178, 132),
        "Native macOS download manager",
        font=font(regular, 18),
        fill="#B7C3D3",
    )
    draw.rounded_rectangle((58, 232, 460, 235), radius=1.5, fill="#24D3EE")

    bullets = [
        "Segmented HTTP downloads",
        "Torrents + cinema streaming",
        "Browser extension + local API",
        "Open source · MIT",
    ]
    y = 286
    for bullet in bullets:
        draw.ellipse((63, y - 5, 73, y + 5), fill="#24D3EE")
        draw.text((90, y - 14), bullet, font=font(regular, 23), fill="#E4EAF2")
        y += 44

    draw.rounded_rectangle((58, 492, 378, 552), radius=30, fill="#24D3EE")
    draw.text((99, 508), "Download for Mac", font=font(bold, 23), fill="#101828")

    draw.rounded_rectangle((512, 70, 1240, 566), radius=24, fill="white")
    screenshot = Image.open(SCREENSHOTS / "main-window.png").convert("RGB")
    screenshot = cover(screenshot, (700, 468)).convert("RGBA")
    rounded_paste(canvas, screenshot, (526, 84), 16)

    canvas.convert("RGB").save(SCREENSHOTS / "social-preview.png", quality=95)


def trimmed_icon() -> Image.Image:
    icon = Image.open(BRANDING / "SwiftLoadIcon.png").convert("RGBA")
    alpha = icon.getchannel("A")
    box = alpha.getbbox()
    return icon.crop(box) if box else icon


def render_dmg_installer_preview() -> None:
    background = Image.open(BRANDING / "dmg-background.png").convert("RGBA")
    canvas = Image.new("RGBA", background.size, (0, 0, 0, 0))
    canvas.alpha_composite(background)
    draw = ImageDraw.Draw(canvas)

    # macOS-style window chrome used in the documentation preview.
    draw.rectangle((0, 0, 800, 32), fill="#F7F7F7")
    for x, color in [(12, "#FF5F57"), (32, "#FEBC2E"), (52, "#28C840")]:
        draw.ellipse((x, 10, x + 12, 22), fill=color)
    regular = FONT_REGULAR if Path(FONT_REGULAR).exists() else None
    bold = FONT_BOLD if Path(FONT_BOLD).exists() else regular
    if regular and bold:
        draw.text((76, 8), "SwiftLoad", font=font(bold, 13), fill="#555555")

    icon = trimmed_icon()
    icon.thumbnail((104, 104), Image.Resampling.LANCZOS)
    canvas.alpha_composite(icon, (98, 232))

    # Flat Applications folder and alias badge.
    draw.rounded_rectangle((592, 242, 704, 319), radius=9, fill="#4AA5D9")
    draw.polygon([(592, 250), (592, 239), (631, 239), (641, 250)], fill="#4AA5D9")
    draw.rounded_rectangle((589, 256, 710, 326), radius=8, fill="#83CCEF")
    if bold:
        draw.text((621, 267), "A", font=font(bold, 38), fill=(255, 255, 255, 135))
    draw.line((647, 301, 677, 270), fill=(255, 255, 255, 135), width=6)
    draw.ellipse((585, 303, 619, 337), fill="#F7F7F7", outline="#B8B8B8", width=1)
    if bold:
        draw.text((592, 307), "↗", font=font(bold, 20), fill="#333333")

    if regular:
        for text, center_x, y in [
            ("SwiftLoad", 150, 342),
            ("Applications", 648, 342),
        ]:
            bbox = draw.textbbox((0, 0), text, font=font(regular, 12))
            draw.text(
                (center_x - (bbox[2] - bbox[0]) / 2, y),
                text,
                font=font(regular, 12),
                fill="#333333",
            )

    canvas.convert("RGB").save(SCREENSHOTS / "dmg-installer.png", quality=95)


def main() -> None:
    render_svg("SwiftLoadIcon", 1024, 1024)
    render_svg("dmg-background", 800, 500)
    render_social()
    render_dmg_installer_preview()
    print("branding assets rendered")


if __name__ == "__main__":
    sys.exit(main())
