#!/usr/bin/env python3
"""Build the public website and social-share images from the release capture.

Reproducible export record: same inputs, same parameters, same bytes. Every
raster in website/assets is generated here from a real 0.1.0 (16) capture, the
packaged app icon and the three host projects' published screenshots. Nothing
is hand-edited afterwards, so the site can never drift from the shipped build
without this script being re-run.

    python3 Scripts/make-site-assets.py --shot <capture.png>
    python3 Scripts/make-site-assets.py --cards-only  # regenerate from published images

The capture is the real app showing the demo excerpt of *Tears of Steel* (2012)
(Blender Foundation / Blender Institute, CC BY 3.0) at 00:00:21.000. That
footage is credited on every page, in every README and on the share cards; the
credit is also written into the manifest and the export record (EXPORTS.md).
The footage is not part of the app and ships with no download.

The share cards use the unified template (Scripts/unified_social_card.py) shared
with the other products: brand row, two-line headline, description, footer and
the framed screenshot on the right. Only the palette and copy in this script are
project specific; the layout is not.
"""
from __future__ import annotations

import argparse
import hashlib
import json
import re
import subprocess
import sys
from pathlib import Path

from PIL import Image

REPO = Path(__file__).resolve().parent.parent
ASSETS = REPO / "website" / "assets"
SOCIAL = ASSETS / "social"
HOSTS = ASSETS / "hosts"
WORKSPACE = REPO.parent

sys.path.insert(0, str(Path(__file__).resolve().parent))
from unified_social_card import render as render_card  # noqa: E402

INK = (18, 22, 28)  # host-screenshot letterbox fill

# Geometry of the release capture: the 1080x451 pt Build 16 window at 2x, with
# the video, the playlist sidebar on the right and the filmstrip band measured
# at x 28..2132, y 642..752 (eight complete frames, white playhead at 21.0 s).
CAPTURE_PX = (2160, 902)
FILMSTRIP_BOX = (28, 642, 2132, 752)

# Source footage behind the screenshots, README image and share cards.
DEMO_FOOTAGE = {
    "title": "Tears of Steel (2012)",
    "author": "Blender Foundation / Blender Institute",
    "license": "CC BY 3.0",
    "licenseURL": "https://creativecommons.org/licenses/by/3.0/",
    "projectURL": "https://mango.blender.org/",
    "excerpt": "ShotMap-demo-60s.mov (60.5 s, 1280x534 H.264, frame shown at 00:00:21.000)",
    "excerptSHA256": "1d6c457a6b62f768055a4288b883bb15cf3f59726b5af61da4c72b886eba7c4e",
    "sourceMovie": "https://download.blender.org/demo/movies/ToS/tears_of_steel_720p.mov",
    "sourceMovieSHA256": "efa9062d9cdb7a338e40ad530dfdf234806743f29ae6a1a136b97ece4e588e8f",
}

# Unified social card copy. The layout itself lives in Scripts/unified_social_card.py,
# shared with the other products; only the palette and copy below are project specific.
# Palette: the project VI ink #12161C, warmed towards the icon's amber in the corner,
# with #E6A64E as the headline accent and #CBD0D6 for supporting text.
PRODUCT = {
    "name": "ClipGlance",
    "icon": ASSETS / "icon-512.png",
    "screen": ASSETS / "player-full.webp",
    "palette": {
        "bg": "#12161c", "end": "#332b22", "ink": "#ffffff",
        "accent": "#e6a64e", "muted": "#cbd0d6",
    },
    "en": {
        "lines": ["Find the", "exact frame."],
        "desc": "Filmstrip previews, frame-exact seeking and an embeddable Swift player kit.",
        "label": "Frame-accurate playback",
        # Credit line on the card: the screenshot is a frame of this footage.
        "detail": "Demo: Tears of Steel · CC BY 3.0",
    },
    "copy": {
        "zh": {
            "lines": ["快速浏览，", "精确到帧。"],
            "desc": "原生 macOS 播放，胶片预览与精准寻帧，另附可嵌入的播放器模块。",
            "label": "精准到帧的播放",
            "detail": "演示视频：《Tears of Steel》· CC BY 3.0",
        },
        "ja": {
            "lines": ["速く見て、", "フレーム単位で正確に。"],
            "desc": "macOS ネイティブ再生。フィルムストリップと組み込み可能なプレーヤー Kit。",
            "label": "フレーム単位の再生",
            "detail": "デモ映像：Tears of Steel · CC BY 3.0",
        },
    },
    "footer": {
        "en": "Free & open source for macOS",
        "zh": "免费开源 · 适用于 macOS",
        "ja": "macOS 向け · 無料・オープンソース",
    },
}


def guard_card(path: Path, github: bool) -> dict:
    """Pixel guard on a rendered card: the copy column must stay inside its box
    (461 px on the 1200x630 card, 495 px on the 1280x640 one) and the gutter
    between the copy column and the screenshot frame must carry no ink."""
    copy_right = (74 if github else 66) + (495 if github else 461)
    frame_left = 595 if github else 548
    flat = Image.open(path).convert("RGB")
    height = flat.height
    pixels = flat.load()

    def ink(x: int, y: int) -> bool:
        r, g, b = pixels[x, y]
        return max(r, g, b) > 200 and r + g + b > 430

    xs = [x for x in range(50, copy_right) for y in range(140, 600, 2) if ink(x, y)]
    ys = [y for y in range(140, 600) for x in range(50, copy_right, 2) if ink(x, y)]
    gutter = sum(1 for x in range(copy_right + 3, frame_left) for y in range(150, 600) if ink(x, y))
    assert xs and max(xs) <= copy_right + 3, f"{path.name}: copy overflows to x={max(xs)} > {copy_right}"
    assert ys and max(ys) <= height - 55, f"{path.name}: copy runs into the footer band (y={max(ys)})"
    assert gutter == 0, f"{path.name}: {gutter} ink pixels inside the copy/frame gutter"
    return {
        "copy_ink_x": [min(xs), max(xs)],
        "copy_ink_y": [min(ys), max(ys)],
        "copy_box_right": copy_right,
        "gutter_ink_px": gutter,
    }


def render_checked(lang: str, out: Path, github: bool) -> dict:
    """Render one share card and run the pixel guard on it.

    Headless Chrome occasionally leaves an unpainted white rectangle in the
    bottom-right corner of a screenshot. The layout is deterministic, so two
    renders of the same HTML are byte-identical; a mismatching pair means a
    paint glitch and is rendered again rather than shipped.
    """
    scratch = out.with_name(f"{out.stem}.retry{out.suffix}")
    last = None
    try:
        for attempt in range(1, 6):
            render_card(PRODUCT, lang, out, github=github)
            render_card(PRODUCT, lang, scratch, github=github)
            same = out.read_bytes() == scratch.read_bytes()
            try:
                result = guard_card(out, github=github)
            except AssertionError as exc:
                last = exc
                print(f"{out.name}: guard failed on attempt {attempt}: {exc}", file=sys.stderr)
                continue
            if same:
                return result
            last = AssertionError(f"{out.name}: two renders of the same card differed (paint glitch)")
            print(f"{out.name}: paint glitch on attempt {attempt}, re-rendering", file=sys.stderr)
    finally:
        scratch.unlink(missing_ok=True)
    raise SystemExit(str(last))


def save_webp(image: Image.Image, out: Path, quality: int = 88) -> int:
    out.parent.mkdir(parents=True, exist_ok=True)
    image.convert("RGB").save(out, "WEBP", quality=quality, method=6)
    return out.stat().st_size


def sha(path: Path) -> str:
    return hashlib.sha256(path.read_bytes()).hexdigest()


def render_social_cards() -> dict:
    cards = {}
    for lang in ("en", "zh", "ja"):
        out = SOCIAL / f"og-{lang}.png"
        cards[lang] = render_checked(lang, out, github=False)
        cards[lang]["bytes"] = out.stat().st_size

    out = SOCIAL / "github-preview.png"
    cards["github"] = render_checked("en", out, github=True)
    cards["github"]["bytes"] = out.stat().st_size
    return cards


def refresh_card_record() -> None:
    """Update the four card rows while retaining the historical source record."""
    record = ASSETS / "EXPORTS.md"
    text = record.read_text(encoding="utf-8")
    for name, size in (("og-en.png", "1200×630"), ("og-zh.png", "1200×630"),
                       ("og-ja.png", "1200×630"), ("github-preview.png", "1280×640")):
        path = SOCIAL / name
        row = f"| `social/{name}` | {size} | {path.stat().st_size:,} | `{sha(path)[:16]}` |"
        text, count = re.subn(r"^\| `social/" + re.escape(name) + r"` [^\n]+$", row, text, flags=re.M)
        if count != 1:
            raise ValueError(f"{record}: missing or duplicate row for {name}")
    original = "全部位图由 `python3 Scripts/make-site-assets.py --shot <capture>` 生成，脚本即设计源。"
    expanded = original + " 当前分享图由 `python3 Scripts/make-site-assets.py --cards-only` 复用已发布的图标与原始演示截图重新生成。"
    if expanded not in text:
        text = text.replace(original, expanded, 1)
    record.write_text(text, encoding="utf-8")


def main() -> int:
    parser = argparse.ArgumentParser()
    mode = parser.add_mutually_exclusive_group(required=True)
    mode.add_argument("--shot", help="full-window 2160x902 capture of 0.1.0 (16) showing the Tears of Steel excerpt")
    mode.add_argument("--cards-only", action="store_true", help="regenerate social cards from the published icon and player screenshot without changing screenshots")
    parser.add_argument("--icon", default=str(REPO / "Packaging" / "AppIcon.icns"))
    parser.add_argument("--shotmap", default=str(WORKSPACE / "ClipArray/website/assets/workspace-en-1280.webp"))
    parser.add_argument("--shotmap-zh", default=str(WORKSPACE / "ClipArray/website/assets/workspace-zh-1280.webp"))
    parser.add_argument("--mp4flow", default=str(WORKSPACE / "MP4Flow/website/assets/mp4flow-working-screen-en.png"))
    parser.add_argument("--videolocator", default=str(WORKSPACE / "ClipLocate/website/assets/library-en.webp"))
    args = parser.parse_args()
    if args.cards_only:
        cards = render_social_cards()
        refresh_card_record()
        print(json.dumps(cards, indent=2, ensure_ascii=False))
        return 0

    shot_path = Path(args.shot).expanduser()
    shot = Image.open(shot_path).convert("RGB")
    if shot.size != CAPTURE_PX:
        raise SystemExit(
            f"{shot_path.name}: expected a {CAPTURE_PX[0]}x{CAPTURE_PX[1]} capture, got {shot.width}x{shot.height}"
        )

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

    band = shot.crop(FILMSTRIP_BOX)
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

    cards = render_social_cards()
    gh_out = SOCIAL / "github-preview.png"

    manifest = {
        "source_capture": shot_path.name,
        "source_capture_px": shot.size,
        "demo_footage": DEMO_FOOTAGE,
        "outputs": {
            "icon-512.png": {"bytes": (ASSETS / "icon-512.png").stat().st_size, "sha256": sha(ASSETS / "icon-512.png")[:16]},
            "player-full.webp": {"bytes": hero_bytes, "px": hero.size, "sha256": sha(ASSETS / "player-full.webp")[:16]},
            "filmstrip.webp": {"bytes": band_bytes, "px": band.size, "sha256": sha(ASSETS / "filmstrip.webp")[:16]},
        },
        "hosts": host_records,
        "cards": {k: {"bytes": v["bytes"]} for k, v in cards.items()},
        "layout_guard": {k: {g: v[g] for g in ("copy_ink_x", "copy_ink_y", "copy_box_right", "gutter_ink_px")} for k, v in cards.items()},
    }
    print(json.dumps(manifest, indent=2, ensure_ascii=False))

    lines = [
        "# 官网与分享图导出记录",
        "",
        "全部位图由 `python3 Scripts/make-site-assets.py --shot <capture>` 生成，脚本即设计源。",
        "分享卡采用十个产品共用的统一模板（`Scripts/unified_social_card.py`，与 Sing Your Way Up 等同一份文件）：左侧品牌区、51px 两行标题（第二行琥珀）、25px 描述、底部说明，右侧 414px 截图框；仅配色与文案因产品而异。",
        "参数：底色 `#12161C` → 右下 `#332B22` 的 125° 渐变、纸白 `#FFFFFF`、琥珀 `#E6A64E`、辅文 `#CBD0D6`；分享卡 1200×630 PNG，GitHub 预览 1280×640。",
        "字体：SF Pro（拉丁）/ Hiragino Sans GB（中日文），仅系统字体，无外部下载；渲染为无头 Chrome（与 2026-12-25 七款同源模板）。",
        "",
        f"来源截图：`{shot_path.name}`（{shot.size[0]}×{shot.size[1]}，0.1.0 (16) 实包，窗口 1080×451 pt @2x）",
        "",
        f"演示素材：{DEMO_FOOTAGE['title']} © {DEMO_FOOTAGE['author']}，[{DEMO_FOOTAGE['license']}]({DEMO_FOOTAGE['licenseURL']})，项目页 {DEMO_FOOTAGE['projectURL']}。"
        f"官网、README 与分享卡里的视频画面及胶片缩略图均取自 `{DEMO_FOOTAGE['excerpt']}`（片段 SHA-256 `{DEMO_FOOTAGE['excerptSHA256'][:16]}…`；源片 {DEMO_FOOTAGE['sourceMovie']}，SHA-256 `{DEMO_FOOTAGE['sourceMovieSHA256'][:16]}…`）。该视频不随应用分发。",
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
        "可读性守卫（脚本内断言）：标题超宽时由 51px 逐级缩到不低于 34px；保存后按像素复查，文案墨迹不得越出版心右界（1200 卡 x≤530、1280 卡 x≤572），不得压到底部说明带（y≤575），文案列与截图框之间的留白带（x 530–547 / 572–594）不得有任何亮色墨迹。`Scripts/check-site.py` 另行校验卡片尺寸。",
    ]
    (ASSETS / "EXPORTS.md").write_text("\n".join(lines) + "\n", encoding="utf-8")
    return 0


if __name__ == "__main__":
    sys.exit(main())
