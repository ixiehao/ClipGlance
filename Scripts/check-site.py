#!/usr/bin/env python3
"""Check the published website: markup, language pages, local assets, social cards.

Runs in CI (`.github/workflows/deploy-pages.yml`) and locally:
    python3 Scripts/check-site.py

Every failure is collected and printed; the process exits 1 if anything failed.
Deliberately dependency-free so the workflow needs no pip step.
"""

from __future__ import annotations

import struct
import sys
from html.parser import HTMLParser
from pathlib import Path
from urllib.parse import urlsplit

ROOT = Path(__file__).resolve().parent.parent
SITE = ROOT / "website"
ORIGIN = "https://ixiehao.github.io/NextFramePlayer"
REPO = "https://github.com/ixiehao/NextFramePlayer"
TAG = "v0.1.0-beta.1"
KIT_REVISION = "9ab121ebb17436205b4ce6faa9e184a7dc0e9654"

VOID = {
    "area", "base", "br", "col", "embed", "hr", "img", "input",
    "link", "meta", "source", "track", "wbr",
}

# lang tag -> (page path, canonical URL, expected og:image file, download button text)
PAGES = {
    "en": (SITE / "index.html", f"{ORIGIN}/", "og-en.png", "Download DMG"),
    "zh-Hans": (SITE / "zh" / "index.html", f"{ORIGIN}/zh/", "og-zh.png", "下载 DMG"),
    "ja": (SITE / "ja" / "index.html", f"{ORIGIN}/ja/", "og-ja.png", "DMG をダウンロード"),
}

REQUIRED_LOCAL_ASSETS = [
    "styles.css",
    "assets/icon-512.png",
    "assets/player-full.webp",
    "assets/filmstrip.webp",
    "assets/hosts/shotmap-en.webp",
    "assets/hosts/shotmap-zh.webp",
    "assets/hosts/videolocator.webp",
    "assets/hosts/mp4flow.webp",
    "assets/social/og-en.png",
    "assets/social/og-zh.png",
    "assets/social/og-ja.png",
    "assets/social/github-preview.png",
]

HOST_LINKS = [
    "https://github.com/ixiehao/ShotMap",
    "https://github.com/ixiehao/VideoLocator",
    "https://github.com/ixiehao/MP4Flow",
]

DMG_LINKS = [
    f"{REPO}/releases/download/{TAG}/NextFramePlayer-0.1.0-Mac-AppleSilicon.dmg",
    f"{REPO}/releases/download/{TAG}/NextFramePlayer-0.1.0-Mac-AppleSilicon.dmg.sha256",
    f"{REPO}/releases/download/{TAG}/NextFramePlayer-0.1.0-Mac-Intel.dmg",
    f"{REPO}/releases/download/{TAG}/NextFramePlayer-0.1.0-Mac-Intel.dmg.sha256",
]

# The kit section is the point of the product page; these strings must survive edits.
BODY_STRINGS = [
    "NextFramePlayerKit",
    "ShotMap",
    "Video Locator",
    "MP4Flow",
    "revision:",
    KIT_REVISION,
]

# Accuracy guards: claims that were corrected after independent review must not creep back,
# and the corrected wording must stay on every page (see 2026-12-26 review fixes).
BANNED_PHRASES = [
    "Already shipping with the kit",
    "already shipping",
    "used by ShotMap",
    "lock the same tagged commit",
    "arrow keys move one frame",
    "Ten decoded thumbnails",
    "已经在用这个 Kit",
    "已在用",
    "锁定同一个标签提交",
    "方向键一帧",
    "十格真实解码",
    "すでに Kit を使っている",
    "が採用",
    "同じタグのコミットを固定",
    "5 秒、矢印キーで 1 コマ",
    "10 コマは実際にデコード",
]

REQUIRED_BY_LANG = {
    "en": [
        "integration branch",
        "not yet",
        "screenshots below come from the integrated builds",
        "Left and Right arrow keys",
        "Up and Down arrow keys",
        "up to sixteen",
        "location you choose",
    ],
    "zh-Hans": [
        "集成分支",
        "尚未随公开版本发行",
        "截图来自接入后的集成分支",
        "左右方向键",
        "上下方向键",
        "6 格到 16 格",
        "你选择的位置",
    ],
    "ja": [
        "統合ブランチ",
        "公開版には未収録",
        "スクリーンショットは統合ブランチのビルドから",
        "左右の矢印キー",
        "上下の矢印キー",
        "6 コマから",
        "選択した保存先",
    ],
}


class Page(HTMLParser):
    """Collects tag balance, metadata, anchors, local references and image sizes."""

    def __init__(self) -> None:
        super().__init__(convert_charrefs=True)
        self.stack: list[str] = []
        self.errors: list[str] = []
        self.meta: dict[str, str] = {}
        self.links: list[dict[str, str]] = []   # <link>
        self.anchors: list[str] = []            # <a href>
        self.refs: list[tuple[str, str]] = []   # every src/href, for file checks
        self.images: list[tuple[str, int | None, int | None]] = []
        self.text: list[str] = []
        self.lang = ""
        self._raw = False

    def handle_starttag(self, tag, attrs):
        a = {k: (v or "") for k, v in attrs}
        if tag == "html":
            self.lang = a.get("lang", "")
        elif tag == "meta":
            key = a.get("property") or a.get("name")
            if key:
                self.meta[key] = a.get("content", "")
        elif tag == "link":
            self.links.append(a)
        elif tag == "a" and "href" in a:
            self.anchors.append(a["href"])
        elif tag == "img":
            try:
                w = int(a["width"]) if "width" in a else None
                h = int(a["height"]) if "height" in a else None
            except ValueError:
                w = h = None
            self.images.append((a.get("src", ""), w, h))
        if tag in ("script", "style"):
            self._raw = True
        for attr in ("src", "href", "content"):
            url = a.get(attr, "")
            if url and (attr != "content" or "://" in url):
                self.refs.append((tag, url))
        if tag not in VOID:
            self.stack.append(tag)

    def handle_startendtag(self, tag, attrs):
        self.handle_starttag(tag, attrs)
        if tag not in VOID and self.stack and self.stack[-1] == tag:
            self.stack.pop()

    def handle_endtag(self, tag):
        if tag in ("script", "style"):
            self._raw = False
        if tag in VOID:
            return
        if not self.stack or self.stack[-1] != tag:
            context = ", ".join(self.stack[-4:]) if self.stack else "empty"
            self.errors.append(f"unexpected </{tag}> (open: {context})")
            return
        self.stack.pop()

    def handle_data(self, data):
        if not self._raw:
            self.text.append(data)


def png_size(path: Path) -> tuple[int, int] | None:
    head = path.read_bytes()[:24]
    if len(head) < 24 or head[:8] != b"\x89PNG\r\n\x1a\n" or head[12:16] != b"IHDR":
        return None
    return struct.unpack(">II", head[16:24])


def webp_size(path: Path) -> tuple[int, int] | None:
    data = path.read_bytes()[:64]
    if data[:4] != b"RIFF" or data[8:12] != b"WEBP":
        return None
    chunk = data[12:16]
    if chunk == b"VP8X":
        return 1 + int.from_bytes(data[24:27], "little"), 1 + int.from_bytes(data[27:30], "little")
    if chunk == b"VP8 ":
        return (int.from_bytes(data[26:28], "little") & 0x3FFF,
                int.from_bytes(data[28:30], "little") & 0x3FFF)
    if chunk == b"VP8L":
        bits = int.from_bytes(data[21:25], "little")
        return (bits & 0x3FFF) + 1, ((bits >> 14) & 0x3FFF) + 1
    return None


def image_size(path: Path) -> tuple[int, int] | None:
    if path.suffix == ".png":
        return png_size(path)
    if path.suffix == ".webp":
        return webp_size(path)
    return None


def resolve(page: Path, url: str) -> Path:
    return (page.parent / urlsplit(url).path).resolve()


def is_local(url: str) -> bool:
    return not url.startswith(("http://", "https://", "mailto:", "#", "data:"))


def main() -> int:
    failures: list[str] = []
    notes: list[str] = []

    def fail(msg: str) -> None:
        failures.append(msg)

    for rel in REQUIRED_LOCAL_ASSETS:
        if not (SITE / rel).is_file():
            fail(f"missing asset: website/{rel}")

    parsed: dict[str, Page] = {}
    expected_alts = {lang: url for lang, (_, url, _, _) in PAGES.items()}
    expected_alts["x-default"] = f"{ORIGIN}/"

    for lang, (path, canonical, og_file, cta) in PAGES.items():
        if not path.is_file():
            fail(f"missing page: {path.relative_to(ROOT)}")
            continue
        source = path.read_text(encoding="utf-8")
        page = Page()
        page.feed(source)
        page.close()
        parsed[lang] = page
        label = str(path.relative_to(ROOT))

        # markup
        if page.stack:
            fail(f"{label}: unclosed tags {page.stack}")
        for err in page.errors:
            fail(f"{label}: {err}")
        if page.lang != lang:
            fail(f"{label}: <html lang> is {page.lang!r}, expected {lang!r}")

        # navigation and accessibility scaffolding
        if 'aria-current="page"' not in source:
            fail(f"{label}: no current-language indicator")
        if 'class="skip"' not in source:
            fail(f"{label}: no skip link")
        if 'aria-label="' not in source:
            fail(f"{label}: no aria-label on navigation or language group")

        # canonical and language alternates
        canonicals = [l.get("href") for l in page.links if l.get("rel") == "canonical"]
        if canonicals != [canonical]:
            fail(f"{label}: canonical is {canonicals}, expected [{canonical}]")
        alts = {l.get("hreflang"): l.get("href") for l in page.links if l.get("rel") == "alternate"}
        for hl, href in expected_alts.items():
            if alts.get(hl) != href:
                fail(f"{label}: hreflang {hl} is {alts.get(hl)!r}, expected {href!r}")

        # social metadata
        og_image = f"{ORIGIN}/assets/social/{og_file}"
        if page.meta.get("og:image") != og_image:
            fail(f"{label}: og:image is {page.meta.get('og:image')!r}, expected {og_image!r}")
        if page.meta.get("twitter:image") != og_image:
            fail(f"{label}: twitter:image is {page.meta.get('twitter:image')!r}, expected {og_image!r}")
        if (page.meta.get("og:image:width"), page.meta.get("og:image:height")) != ("1200", "630"):
            fail(f"{label}: og:image dimensions are not 1200x630")
        if page.meta.get("og:image:type") != "image/png":
            fail(f"{label}: og:image:type is {page.meta.get('og:image:type')!r}")
        if page.meta.get("twitter:card") != "summary_large_image":
            fail(f"{label}: twitter:card is {page.meta.get('twitter:card')!r}")
        if page.meta.get("og:url") != canonical:
            fail(f"{label}: og:url is {page.meta.get('og:url')!r}, expected {canonical!r}")
        for key in ("og:title", "og:description", "og:image:alt", "twitter:title", "twitter:description"):
            if not page.meta.get(key):
                fail(f"{label}: missing {key}")

        # every local reference resolves on disk (directories and fragments count as valid)
        for tag, url in page.refs:
            if not is_local(url):
                continue
            rel = urlsplit(url).path
            if rel in ("", ".", "./") or rel.endswith("/"):
                target = resolve(path, url)
                if not target.is_dir():
                    fail(f"{label}: {tag} points at missing directory {url}")
                continue
            if not resolve(path, url).is_file():
                fail(f"{label}: {tag} points at missing file {url}")

        # product content
        body = "".join(page.text)
        if cta not in body:
            fail(f"{label}: missing download call to action {cta!r}")
        for host in HOST_LINKS:
            if host not in page.anchors:
                fail(f"{label}: missing host link {host}")
        for dmg in DMG_LINKS:
            if dmg not in page.anchors:
                fail(f"{label}: missing download link {dmg}")
        for phrase in BODY_STRINGS:
            if phrase not in source:
                fail(f"{label}: missing {phrase!r}")
        for phrase in REQUIRED_BY_LANG[lang]:
            if phrase not in source:
                fail(f"{label}: missing corrected wording {phrase!r}")
        for phrase in BANNED_PHRASES:
            if phrase in source:
                fail(f"{label}: contains retired claim {phrase!r}")

    # declared image boxes must keep the file's aspect ratio (CSS may scale them)
    for lang, page in parsed.items():
        path = PAGES[lang][0]
        for src, w, h in page.images:
            if not src or not is_local(src) or not (w and h):
                continue
            target = resolve(path, src)
            actual = image_size(target) if target.is_file() else None
            if actual is None:
                fail(f"{target.relative_to(ROOT)}: cannot read image dimensions")
                continue
            if abs(w / h - actual[0] / actual[1]) > 0.01:
                fail(f"{target.relative_to(ROOT)}: markup box {w}x{h} distorts the "
                     f"{actual[0]}x{actual[1]} file")

    # social cards must match each platform's spec
    for name, expect in (
        ("assets/social/og-en.png", (1200, 630)),
        ("assets/social/og-zh.png", (1200, 630)),
        ("assets/social/og-ja.png", (1200, 630)),
        ("assets/social/github-preview.png", (1280, 640)),
    ):
        path = SITE / name
        if not path.is_file():
            continue
        size = png_size(path)
        if size != expect:
            fail(f"website/{name}: is {size}, expected {expect}")
        else:
            notes.append(f"website/{name}: {size[0]}x{size[1]}")

    # sitemap and robots
    sitemap = (SITE / "sitemap.xml").read_text(encoding="utf-8")
    for _, canonical, _, _ in PAGES.values():
        if f"<loc>{canonical}</loc>" not in sitemap:
            fail(f"website/sitemap.xml: missing <loc>{canonical}</loc>")
    if sitemap.count('hreflang="ja"') != len(PAGES):
        fail("website/sitemap.xml: ja alternates are missing from some entries")
    if sitemap.count('hreflang="x-default"') != len(PAGES):
        fail("website/sitemap.xml: x-default alternates are missing from some entries")

    robots = (SITE / "robots.txt").read_text(encoding="utf-8")
    if f"Sitemap: {ORIGIN}/sitemap.xml" not in robots:
        fail("website/robots.txt: sitemap line is missing")

    for line in notes:
        print(f"  {line}")
    if failures:
        print(f"\n{len(failures)} problem(s):")
        for line in failures:
            print(f"  ✗ {line}")
        return 1
    print(f"\nOK: {len(PAGES)} language pages, {len(REQUIRED_LOCAL_ASSETS)} assets, "
          f"social cards and sitemap all consistent.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
