#!/usr/bin/env python3
"""Build the public website and social-share images from the release capture.

Reproducible export record: same inputs, same parameters, same bytes. Every
raster in website/assets is generated here from a real 0.1.0 (15) capture, the
packaged app icon and the three host projects' published screenshots. Nothing
is hand-edited afterwards, so the site can never drift from the shipped build
without this script being re-run.

    python3 Scripts/make-site-assets.py --shot <capture.png>

Design source for the share cards is this script; the layout constants below
(ink #12161C, paper #F3F4F6, amber #E6A64E) are the project VI.
"""
from __future__ import annotations

import argparse
import hashlib
import json
import subprocess
import sys
from pathlib import Path

from PIL import Image, ImageDraw, ImageFilter, ImageFont

REPO = Path(__file__).resolve().parent.parent
ASSETS = REPO / "website" / "assets"
SOCIAL = ASSETS / "social"
HOSTS = ASSETS / "hosts"
WORKSPACE = REPO.parent

INK = (18, 22, 28)
PAPER = (243, 244, 246)
AMBER = (230, 166, 78)

FONT_LATIN = "/System/Library/Fonts/SFNS.ttf"
FONT_CJK = "/System/Library/Fonts/Hiragino Sans GB.ttc"

CARDS = {
    "en": {
        "name": "NextFramePlayer",
        "headline": ["Find the exact frame."],
        "sub": "Native macOS playback with filmstrip previews",
        "sub2": "and an embeddable player kit.",
        "meta": "macOS 13+  ·  Apple silicon & Intel  ·  MIT",
        "font": FONT_LATIN,
    },
    "zh": {
        "name": "NextFramePlayer",
        "headline": ["快速浏览，", "精确到帧。"],
        "sub": "原生 macOS 播放器，胶片预览与精准寻帧，",
        "sub2": "另附可嵌入其他 App 的播放器模块。",
        "meta": "macOS 13+  ·  Apple 芯片与 Intel  ·  MIT",
        "font": FONT_CJK,
    },
    "ja": {
        "name": "NextFramePlayer",
        "headline": ["速く見て、", "フレーム単位で正確に。"],
        "sub": "macOS ネイティブ再生。フィルムストリップと",
        "sub2": "組み込み可能なプレーヤー Kit。",
        "meta": "macOS 13+  ·  Apple Silicon / Intel  ·  MIT",
        "font": FONT_CJK,
    },
}


def font(path: str, size: int, index: int = 0) -> ImageFont.FreeTypeFont:
    return ImageFont.truetype(path, size, index=index)


def measure(draw: ImageDraw.ImageDraw, text: str, f: ImageFont.FreeTypeFont) -> tuple[int, int]:
    box = draw.textbbox((0, 0), text, font=f)
    return box[2] - box[0], box[3] - box[1]


def grad_fade(canvas: Image.Image, top: int, bottom: int) -> None:
    """Fade a bottom image band into the ink background from the top edge."""
    overlay = Image.new("RGBA", (canvas.width, bottom - top), INK + (255,))
    mask = Image.new("L", (1, bottom - top))
    for y in range(bottom - top):
        mask.putpixel((0, y), int(255 * max(0.0, 1 - y / 90)))
    overlay.putalpha(mask.resize(overlay.size))
    canvas.alpha_composite(overlay, (0, top))


def bloom(canvas: Image.Image, center: tuple[int, int], radius: int, color: tuple[int, int, int], alpha: int) -> None:
    layer = Image.new("RGBA", canvas.size, (0, 0, 0, 0))
    draw = ImageDraw.Draw(layer)
    draw.ellipse(
        (center[0] - radius, center[1] - radius, center[0] + radius, center[1] + radius),
        fill=color + (alpha,),
    )
    layer = layer.filter(ImageFilter.GaussianBlur(radius // 2))
    canvas.alpha_composite(layer)


def build_card(lang: str, strip: Image.Image, icon: Image.Image, size: tuple[int, int], out: Path) -> dict:
    spec = CARDS[lang]
    width, height = size
    canvas = Image.new("RGBA", size, INK + (255,))
    bloom(canvas, (width - 120, 80), 420, AMBER, 26)
    bloom(canvas, (140, height + 40), 380, (72, 96, 148), 34)

    band_top = height - 150
    strip_h = 150
    crop = strip.resize((width, int(strip.height * width / strip.width)), Image.LANCZOS)
    if crop.height < strip_h:
        crop = strip.resize((int(strip.width * strip_h / strip.height), strip_h), Image.LANCZOS)
        left = max(0, (crop.width - width) // 2)
        crop = crop.crop((left, 0, left + width, strip_h))
    else:
        crop = crop.crop((0, 0, width, strip_h))
    canvas.alpha_composite(crop.convert("RGBA"), (0, band_top))
    grad_fade(canvas, band_top, height)

    draw = ImageDraw.Draw(canvas)
    draw.rectangle((0, band_top - 2, width, band_top), fill=AMBER + (255,))

    margin = 96
    icon_size = 84
    canvas.alpha_composite(icon.resize((icon_size, icon_size), Image.LANCZOS).convert("RGBA"), (margin, 68))
    name_font = font(FONT_LATIN, 32)
    name_y = 68 + (icon_size - 32) // 2 - 4
    draw.text((margin + icon_size + 22, name_y), spec["name"], font=name_font, fill=PAPER + (255,))

    head_size = 58 if lang != "ja" else 52
    head_font = font(spec["font"], head_size)
    y = 210
    for line in spec["headline"]:
        draw.text((margin, y), line, font=head_font, fill=PAPER + (255,), stroke_width=1, stroke_fill=PAPER + (255,))
        y += int(head_size * 1.22)

    sub_font = font(spec["font"], 25)
    y += 18
    for line in (spec["sub"], spec["sub2"]):
        draw.text((margin, y), line, font=sub_font, fill=(243, 244, 246, 168))
        y += 40

    meta_font = font(FONT_LATIN, 20)
    draw.text((margin, band_top - 66), spec["meta"], font=meta_font, fill=AMBER + (255,))

    out.parent.mkdir(parents=True, exist_ok=True)
    canvas.convert("RGB").save(out, "PNG", optimize=True)

    # Readability guard: nothing may touch the right edge or overlap the band.
    checks = {
        "headline_max_px": max(measure(draw, line, head_font)[0] for line in spec["headline"]),
        "sub_max_px": max(measure(draw, line, sub_font)[0] for line in (spec["sub"], spec["sub2"])),
        "available_px": width - margin * 2,
        "last_text_y": y,
        "band_top": band_top,
    }
    assert checks["headline_max_px"] <= checks["available_px"], checks
    assert checks["sub_max_px"] <= checks["available_px"], checks
    assert checks["last_text_y"] <= checks["band_top"] - 20, checks
    return checks


def save_webp(image: Image.Image, out: Path, quality: int = 88) -> int:
    out.parent.mkdir(parents=True, exist_ok=True)
    image.convert("RGB").save(out, "WEBP", quality=quality, method=6)
    return out.stat().st_size


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--shot", required=True, help="full-window capture of 0.1.0 (15)")
    parser.add_argument("--icon", default=str(REPO / "Packaging" / "AppIcon.icns"))
    parser.add_argument("--shotmap", default=str(WORKSPACE / "ShotMap/website/assets/workspace-en-1280.webp"))
    parser.add_argument("--shotmap-zh", default=str(WORKSPACE / "ShotMap/website/assets/workspace-zh-1280.webp"))
    parser.add_argument("--mp4flow", default=str(WORKSPACE / "MP4Flow/website/assets/mp4flow-working-screen-en.png"))
    parser.add_argument("--videolocator", default=str(WORKSPACE / "VideoLocator/website/assets/library-en.webp"))
    args = parser.parse_args()

    shot_path = Path(args.shot).expanduser()
    shot = Image.open(shot_path).convert("RGB")

    icon_png = Path("/tmp/nfp-site-icon.png")
    subprocess.run(
        ["sips", "-s", "format", "png", "-z", "512", "512", args.icon, "--out", str(icon_png)],
        check=True, stdout=subprocess.DEVNULL,
    )
    icon = Image.open(icon_png).convert("RGBA")

    ASSETS.mkdir(parents=True, exist_ok=True)
    icon.save(ASSETS / "icon-512.png", "PNG", optimize=True)

    hero = shot.resize((1728, int(shot.height * 1728 / shot.width)), Image.LANCZOS)
    hero_bytes = save_webp(hero, ASSETS / "player-full.webp", 88)

    band = shot.crop((20, 946, 1800, 1076))
    band = band.resize((1728, int(band.height * 1728 / band.width)), Image.LANCZOS)
    band_bytes = save_webp(band, ASSETS / "filmstrip.webp", 90)

    hosts = {
        "shotmap": (Path(args.shotmap), "shotmap-en.webp"),
        "shotmap-zh": (Path(args.shotmap_zh), "shotmap-zh.webp"),
        "mp4flow": (Path(args.mp4flow), "mp4flow.webp"),
        "videolocator": (Path(args.videolocator), "videolocator.webp"),
    }
    host_records = {}
    for key, (path, name) in hosts.items():
        image = Image.open(path)
        if image.mode not in ("RGB", "RGBA"):
            image = image.convert("RGB")
        target_w = 800
        resized = image.resize((target_w, int(image.height * target_w / image.width)), Image.LANCZOS)
        if resized.mode == "RGBA":
            flat = Image.new("RGB", resized.size, INK)
            flat.paste(resized, mask=resized.split()[3])
            resized = flat
        HOSTS.mkdir(parents=True, exist_ok=True)
        out = HOSTS / name
        resized.save(out, "WEBP", quality=86, method=6)
        host_records[key] = {"file": f"hosts/{name}", "source": str(path), "size": resized.size, "bytes": out.stat().st_size}

    cards = {}
    for lang in ("en", "zh", "ja"):
        out = SOCIAL / f"og-{lang}.png"
        cards[lang] = build_card(lang, band, icon, (1200, 630), out)
        cards[lang]["bytes"] = out.stat().st_size

    gh_out = SOCIAL / "github-preview.png"
    build_card("en", band, icon, (1280, 640), gh_out)
    cards["github"] = {"bytes": gh_out.stat().st_size}

    def sha(path: Path) -> str:
        return hashlib.sha256(path.read_bytes()).hexdigest()

    manifest = {
        "source_capture": shot_path.name,
        "source_capture_px": shot.size,
        "outputs": {
            "icon-512.png": {"bytes": (ASSETS / "icon-512.png").stat().st_size, "sha256": sha(ASSETS / "icon-512.png")[:16]},
            "player-full.webp": {"bytes": hero_bytes, "px": hero.size, "sha256": sha(ASSETS / "player-full.webp")[:16]},
            "filmstrip.webp": {"bytes": band_bytes, "px": band.size, "sha256": sha(ASSETS / "filmstrip.webp")[:16]},
        },
        "hosts": host_records,
        "cards": {k: {"bytes": v["bytes"]} for k, v in cards.items()},
        "readability": {k: v for k, v in cards.items() if k != "github"},
    }
    print(json.dumps(manifest, indent=2, ensure_ascii=False))

    lines = [
        "# 官网与分享图导出记录",
        "",
        "全部位图由 `python3 Scripts/make-site-assets.py --shot <capture>` 生成，脚本即设计源。",
        "参数：VI 墨 `#12161C`、纸白 `#F3F4F6`、琥珀 `#E6A64E`；分享卡 1200×630 PNG，GitHub 预览 1280×640。",
        "字体：SF Pro（拉丁）/ Hiragino Sans GB（中日文），仅系统字体，无外部下载。",
        "",
        f"来源截图：`{shot_path.name}`（{shot.size[0]}×{shot.size[1]}，0.1.0 (15) 实包）",
        "",
        "| 文件 | 尺寸 | 字节 | SHA-256 前 16 位 |",
        "| --- | --- | --- | --- |",
    ]
    for name, info in manifest["outputs"].items():
        px = info.get("px", (512, 512))
        lines.append(f"| `{name}` | {px[0]}×{px[1]} | {info['bytes']:,} | `{info['sha256']}` |")
    for key, info in host_records.items():
        lines.append(f"| `{info['file']}` | {info['size'][0]}×{info['size'][1]} | {info['bytes']:,} | — |")
    for lang in ("en", "zh", "ja"):
        lines.append(f"| `social/og-{lang}.png` | 1200×630 | {cards[lang]['bytes']:,} | `{sha(SOCIAL / f'og-{lang}.png')[:16]}` |")
    lines.append(f"| `social/github-preview.png` | 1280×640 | {cards['github']['bytes']:,} | `{sha(gh_out)[:16]}` |")
    lines += [
        "",
        "可读性守卫（脚本内断言）：标题行宽度、副标题行宽度均不超出左右各 96 px 的版心；正文末行与底部胶片带保持 20 px 以上间距。",
    ]
    (ASSETS / "EXPORTS.md").write_text("\n".join(lines) + "\n", encoding="utf-8")
    return 0


if __name__ == "__main__":
    sys.exit(main())
