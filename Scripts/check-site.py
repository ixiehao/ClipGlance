#!/usr/bin/env python3
"""Check the published website: markup, language pages, local assets, social cards,
structured data, FAQ parity, Markdown mirrors, llms.txt, robots and the sitemap.

Runs in CI (`.github/workflows/deploy-pages.yml`) and locally:
    python3 Scripts/check-site.py

Every failure is collected and printed; warnings are printed but do not fail the
run, and the process exits 1 if anything failed. Deliberately dependency-free so
the workflow needs no pip step.
"""

from __future__ import annotations

import datetime as dt
import json
import re
import struct
import sys
import unicodedata
from html import unescape
from html.parser import HTMLParser
from pathlib import Path
from urllib.parse import urlsplit

ROOT = Path(__file__).resolve().parent.parent
SITE = ROOT / "website"
ORIGIN = "https://ixiehao.github.io/NextFramePlayer"
REPO = "https://github.com/ixiehao/NextFramePlayer"
# Stable release 0.1.0 (16); the earlier beta (v0.1.0-beta.1) stays on its own page.
TAG = "v0.1.0"
KIT_REVISION = "07faf3ae5a20dd6d3c6cf2af4698e2e7e53428ed"
APP_VERSION = "0.1.0 (16)"

VOID = {
    "area", "base", "br", "col", "embed", "hr", "img", "input",
    "link", "meta", "source", "track", "wbr",
}

HEADINGS = {"h1", "h2", "h3", "h4", "h5", "h6"}

# lang tag -> (page path, canonical URL, expected og:image file, download button text)
PAGES = {
    "en": (SITE / "index.html", f"{ORIGIN}/", "og-en.png", "Download DMG"),
    "zh-Hans": (SITE / "zh" / "index.html", f"{ORIGIN}/zh/", "og-zh.png", "下载 DMG"),
    "ja": (SITE / "ja" / "index.html", f"{ORIGIN}/ja/", "og-ja.png", "DMG をダウンロード"),
}

# lang tag -> Markdown mirror of that language page, site-relative.
MARKDOWN = {
    "en": "/index.md",
    "zh-Hans": "/zh/index.md",
    "ja": "/ja/index.md",
}

# The primary keyword each language must carry in <title> and meta description.
KEYWORDS = {
    "en": ("frame by frame", "frame-by-frame"),
    "zh-Hans": ("逐帧",),
    "ja": ("コマ送り",),
}

OG_LOCALES = {"en": "en_US", "zh-Hans": "zh_CN", "ja": "ja_JP"}

# section ids that existed before the 2026-12-26 redesign: removing one is a failure.
SECTION_IDS = ["features", "formats", "compare", "kit", "download", "faq", "feedback"]
ANCHORS = {"main", "requirements", *SECTION_IDS}

# 15 FAQ entries, in page order (01b-keyword revision; faq-unplayable added 2026-12-26).
FAQ_IDS = [
    "faq-free", "faq-quicktime", "faq-iina", "faq-privacy", "faq-intel",
    "faq-gatekeeper", "faq-formats", "faq-unplayable", "faq-embed", "faq-hosts",
    "faq-save-frame", "faq-lightweight", "faq-native", "faq-frame-exact",
    "faq-requirements",
]

# Every FAQ entry is a <details> that starts collapsed; the answer lives in the <p> after the summary.
FAQ_ITEM = re.compile(
    r'<details class="faq-item" id="(faq-[a-z0-9-]+)">\s*'
    r'<summary><h3>(.*?)</h3></summary>\s*<p>(.*?)</p>\s*</details>',
    re.S,
)

# JSON-LD nodes that must exist, and the fields each of them must carry (non-empty).
LD_TYPES = [
    "Organization", "WebSite", "WebPage", "ImageObject",
    "SoftwareApplication", "SoftwareSourceCode", "FAQPage",
]
LD_FIELDS = {
    "Organization": ["name", "url"],
    "WebSite": ["url", "name"],
    "WebPage": ["url", "name", "inLanguage"],
    "SoftwareApplication": [
        "name", "applicationCategory", "operatingSystem", "softwareVersion", "fileSize",
        "offers.price", "offers.priceCurrency", "license", "downloadUrl", "screenshot",
        "inLanguage", "author", "publisher",
    ],
    "SoftwareSourceCode": ["codeRepository", "programmingLanguage", "license"],
    "FAQPage": ["mainEntity"],
}
# A rating or review that the page does not show would be invented; never allow it.
LD_BANNED = ("aggregateRating", '"review"', '"ratingValue"')

AI_CRAWLERS = [
    "GPTBot", "OAI-SearchBot", "ChatGPT-User", "ClaudeBot",
    "Claude-SearchBot", "Claude-User",
    "PerplexityBot", "Google-Extended", "Applebot-Extended", "CCBot",
]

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

# Links every page must carry besides the four direct downloads.
RELEASE_LINKS = [
    f"{REPO}/releases/tag/{TAG}",
    f"{REPO}/releases/download/{TAG}/SHA256SUMS.txt",
]

# The kit section is the point of the product page; these strings must survive edits.
BODY_STRINGS = [
    "ClipGlanceKit",
    "NextFramePlayerKit",  # Historical 0.x frozen dependency example.
    "ShotMap",
    "Video Locator",
    "MP4Flow",
    "revision:",
    KIT_REVISION,
    APP_VERSION,
]

# Interface languages the app ships with, as declared in SoftwareApplication.inLanguage.
APP_LANGUAGES = ["en", "zh-Hans", "zh-Hant", "ja"]

# Accuracy guards: claims that were corrected after independent review must not creep back.
# 2026-12-26 (second pass): the owner asked the site to stop repeating release-status
# wording ("not yet in the public releases"); the page now only shows the three hosts, so
# both the old over-claims and the retired status wording are refused.
# 2026-12-26 (release pass): 0.1.0 (16) is the stable release, adds 繁體中文/日本語 UI,
# an autoplay-on-open preference and an update check against GitHub. The beta wording,
# "no network / no update check" claims, two-language claims and beta download links retired.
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
    "尚未随公开版本发行",
    "还没有包含它",
    "公开版本里还用不上",
    "集成分支",
    "integration branch",
    "not yet in a public release",
    "public releases yet",
    "do not include it yet",
    "integrated builds",
    "統合ブランチ",
    "公開版には未収録",
    "まだ含まれておらず",
    "現在の公開版ではまだ使えません",
    # retired with the 0.1.0 stable release
    "0.1.0 (15)",
    "releases/download/v0.1.0-beta.1",
    "NextFramePlayer-0.1.0-beta.1-Mac",
    "Public beta",
    "public beta",
    "this beta",
    "This beta",
    "公开测试版",
    "这一测试版",
    "这个测试版",
    "パブリックベータ",
    "このベータ",
    "no network requests",
    "No network requests",
    "makes no network",
    "no update check",
    "No update check",
    "No account, no network",
    "不发起任何网络请求",
    "没有更新检查",
    "不联网",
    "全程不联网",
    "无账号、不联网",
    "ネットワーク通信なし",
    "通信なし",
    "更新確認なし",
    "アカウント不要・ネット通信なし",
    "English and Simplified Chinese",
    "英语和简体中文",
    "英语与简体中文",
    "英語と簡体字中国語",
    "アプリ内に日本語 UI はまだありません",
    "no account and no network connection",
]

REQUIRED_BY_LANG = {
    "en": [
        "Left and Right arrow keys",
        "Up and Down arrow keys",
        "up to sixteen",
        "location you choose",
        "Common shortcuts",
        "newer stable release",
        "Help → Check for Updates…",
        "English, Simplified Chinese, Traditional Chinese and Japanese",
        "starts paused",
    ],
    "zh-Hans": [
        "左右方向键",
        "上下方向键",
        "6 格到 16 格",
        "你选择的位置",
        "常用快捷键",
        "新的正式版",
        "检查更新…",
        "英语、简体中文、繁體中文和日语",
        "默认暂停",
    ],
    "ja": [
        "左右の矢印キー",
        "上下の矢印キー",
        "6 コマから",
        "選択した保存先",
        "よく使うショートカット",
        "新しい正式版",
        "アップデートを確認…",
        "英語、簡体字中国語、繁体字中国語、日本語",
        "既定で一時停止",
    ],
}

# Size guardrails (warnings only). 03 set the CSS budget at 16 KB when the sheet
# was 11.9 KB; the 2026-12-26 redesign added design tokens, dark-mode overrides,
# the stacked compare table and the two-column FAQ, landing at ~22.9 KB, so the
# budget is set just above that. Raise it only with a measured reason.
# 2026-12-29: the Tears of Steel demo-footage credit in the hero and footer
# (`.hero-shot`, `.demo-credit`, `.foot-credit`) took the sheet from 28,646 to
# 29,100 bytes, so the budget moves from 28 KB to 30 KB.
MAX_HTML_BYTES = 90 * 1024
MAX_CSS_BYTES = 30 * 1024
MAX_LOCAL_BYTES = 300 * 1024


class Page(HTMLParser):
    """Collects tag balance, metadata, anchors, local references, images and JSON-LD."""

    def __init__(self) -> None:
        super().__init__(convert_charrefs=True)
        self.stack: list[str] = []
        self.errors: list[str] = []
        self.meta: dict[str, str] = {}
        self.meta_list: list[tuple[str, str]] = []
        self.links: list[dict[str, str]] = []   # <link>
        self.anchors: list[str] = []            # <a href>
        self.refs: list[tuple[str, str]] = []   # every src/href, for file checks
        self.images: list[tuple[str, int | None, int | None]] = []
        self.img_meta: list[dict[str, str]] = []
        self.scripts: list[dict[str, str]] = []
        self.ids: list[str] = []
        self.headings: list[tuple[int, str]] = []
        self.ld_blocks: list[str] = []
        self.text: list[str] = []
        self.lang = ""
        self._raw = False
        self._ld_parts: list[str] = []
        self._in_ld = False
        self._heading = 0
        self._hbuf: list[str] = []

    def handle_starttag(self, tag, attrs):
        a = {k: (v or "") for k, v in attrs}
        if tag == "html":
            self.lang = a.get("lang", "")
        elif tag == "meta":
            key = a.get("property") or a.get("name")
            if key:
                self.meta[key] = a.get("content", "")
                self.meta_list.append((key, a.get("content", "")))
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
            self.img_meta.append(a)
        elif tag == "script":
            self.scripts.append(a)
        if "id" in a:
            self.ids.append(a["id"])
        if tag in HEADINGS:
            self._heading = int(tag[1])
            self._hbuf = []
        if tag in ("script", "style"):
            self._raw = True
            if tag == "script" and a.get("type") == "application/ld+json":
                self._ld_parts = []
                self._in_ld = True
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
        if tag in HEADINGS and self._heading:
            self.headings.append((self._heading, " ".join("".join(self._hbuf).split())))
            self._heading = 0
            self._hbuf = []
        if tag == "script":
            self._raw = False
            if self._in_ld:
                self.ld_blocks.append("".join(self._ld_parts))
                self._in_ld = False
        elif tag == "style":
            self._raw = False
        if tag in VOID:
            return
        if not self.stack or self.stack[-1] != tag:
            context = ", ".join(self.stack[-4:]) if self.stack else "empty"
            self.errors.append(f"unexpected </{tag}> (open: {context})")
            return
        self.stack.pop()

    def handle_data(self, data):
        if self._in_ld:
            self._ld_parts.append(data)
            return
        if self._heading:
            self._hbuf.append(data)
        if not self._raw:
            self.text.append(data)


def width(text: str) -> int:
    """Display width in half-width units: CJK, kana and full-width forms count as 2."""
    return sum(2 if unicodedata.east_asian_width(ch) in "WF" else 1 for ch in text)


PUNCT = re.compile(r"[\s\u3000.,;:!?\"'“”‘’()\[\]{}—–\-·、。，：；！？「」『』（）…]+")


def norm(text: str) -> str:
    """Normalise text for FAQ comparisons: no tags, lower case, no whitespace or punctuation."""
    text = unescape(re.sub(r"<[^>]+>", "", text)).lower()
    return PUNCT.sub("", text)


def filled(value) -> bool:
    """True when a JSON-LD field carries a value: a non-empty string, list, number or @id ref."""
    if isinstance(value, dict):
        return bool(value.get("@id") or any(filled(v) for v in value.values()))
    if isinstance(value, list):
        return bool(value) and all(filled(v) for v in value)
    if isinstance(value, (int, float)):
        return True
    return bool(str(value or "").strip())


def dig(node: dict, dotted: str):
    cur = node
    for part in dotted.split("."):
        if not isinstance(cur, dict):
            return None
        cur = cur.get(part)
    return cur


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
    warnings: list[str] = []
    notes: list[str] = []

    def fail(msg: str) -> None:
        failures.append(msg)

    def warn(msg: str) -> None:
        warnings.append(msg)

    for rel in REQUIRED_LOCAL_ASSETS:
        if not (SITE / rel).is_file():
            fail(f"missing asset: website/{rel}")

    parsed: dict[str, Page] = {}
    expected_alts = {lang: url for lang, (_, url, _, _) in PAGES.items()}
    expected_alts["x-default"] = f"{ORIGIN}/"
    titles: dict[str, str] = {}
    sections: dict[str, list[str]] = {}
    faq_order: dict[str, list[str]] = {}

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

        # agent-facing index and Markdown mirror are advertised from every language
        described = [l for l in page.links if l.get("rel") == "describedby"]
        if not any(l.get("type") == "text/plain" and l.get("href") == f"{ORIGIN}/llms.txt"
                   for l in described):
            fail(f"{label}: missing <link rel=\"describedby\" type=\"text/plain\" href=\"{ORIGIN}/llms.txt\">")
        markdown = [l.get("href") for l in page.links
                    if l.get("rel") == "alternate" and l.get("type") == "text/markdown"]
        expected_md = f"{ORIGIN}{MARKDOWN[lang]}"
        if markdown != [expected_md]:
            fail(f"{label}: Markdown alternate is {markdown}, expected [{expected_md}]")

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

        # og:locale names this language, and the two alternates are exactly the other two
        if page.meta.get("og:locale") != OG_LOCALES[lang]:
            fail(f"{label}: og:locale is {page.meta.get('og:locale')!r}, expected {OG_LOCALES[lang]!r}")
        alt_locales = sorted(v for k, v in page.meta_list if k == "og:locale:alternate")
        expected_locales = sorted(v for l, v in OG_LOCALES.items() if l != lang)
        if alt_locales != expected_locales:
            fail(f"{label}: og:locale:alternate is {alt_locales}, expected {expected_locales}")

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
        if f"{REPO}/blob/main/docs/NOTICE.md" not in page.anchors:
            fail(f"{label}: missing third-party notice link")
        for link in RELEASE_LINKS:
            if link not in page.anchors:
                fail(f"{label}: missing release link {link}")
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

        # ---- title and description (search snippets) ----
        m = re.search(r"<title>(.*?)</title>", source, re.S)
        title = unescape(m.group(1).strip()) if m else ""
        titles[lang] = title
        if not title:
            fail(f"{label}: missing <title>")
        else:
            if width(title) > 60:
                fail(f"{label}: <title> is {width(title)} half-width units wide (max 60): {title!r}")
            if "NextFramePlayer" not in title:
                fail(f"{label}: <title> does not name NextFramePlayer")
            if not any(k in title for k in KEYWORDS[lang]):
                fail(f"{label}: <title> lacks the {lang} keyword {KEYWORDS[lang]}")
        desc = page.meta.get("description", "")
        if not desc:
            fail(f"{label}: missing meta description")
        else:
            if not 120 <= width(desc) <= 158:
                fail(f"{label}: meta description is {width(desc)} half-width units wide (120-158): {desc!r}")
            if not any(k in desc for k in KEYWORDS[lang]):
                fail(f"{label}: meta description lacks the {lang} keyword {KEYWORDS[lang]}")
            for phrase in BANNED_PHRASES:
                if phrase in desc:
                    fail(f"{label}: meta description contains retired claim {phrase!r}")
            if desc == page.meta.get("og:description"):
                warn(f"{label}: meta description is identical to og:description (not rewritten for search)")

        # ---- heading outline ----
        h1s = [text for level, text in page.headings if level == 1]
        if len(h1s) != 1:
            fail(f"{label}: expected exactly one <h1>, found {len(h1s)}")
        if not page.headings or page.headings[0][0] != 1:
            fail(f"{label}: the first heading is not the <h1>")
        prev = 0
        for level, text in page.headings:
            if not text:
                fail(f"{label}: empty h{level} heading")
            if prev and level > prev + 1:
                fail(f"{label}: heading level jumps from h{prev} to h{level} at {text!r}")
            prev = level

        # ---- anchors and ids ----
        dups = sorted({i for i in page.ids if page.ids.count(i) > 1})
        if dups:
            fail(f"{label}: duplicate id attributes {dups}")
        missing_ids = sorted(ANCHORS - set(page.ids))
        if missing_ids:
            fail(f"{label}: anchor ids removed or missing {missing_ids}")
        for href in page.anchors:
            if href.startswith("#") and len(href) > 1 and href[1:] not in page.ids:
                fail(f"{label}: in-page link {href!r} has no matching id")

        # ---- images ----
        for im in page.img_meta:
            src = im.get("src", "?")
            if "alt" not in im:
                fail(f"{label}: <img src={src!r}> has no alt attribute")
            if not (im.get("width") and im.get("height")):
                fail(f"{label}: <img src={src!r}> has no width/height")
        meaningful = [im for im in page.img_meta if im.get("alt", "").strip()]
        if not meaningful:
            fail(f"{label}: no content image with a non-empty alt")
        else:
            hero = meaningful[0]
            if hero.get("fetchpriority") != "high":
                fail(f"{label}: the first content image ({hero.get('src')}) lacks fetchpriority=\"high\"")
            if hero.get("loading") == "lazy":
                fail(f"{label}: the first content image ({hero.get('src')}) is lazy-loaded")
            for im in meaningful[1:]:
                if im.get("loading") != "lazy":
                    fail(f"{label}: <img src={im.get('src')!r}> should be loading=\"lazy\"")

        # ---- zero JavaScript and zero third-party requests ----
        if len(page.scripts) != 1 or page.scripts[0].get("type") != "application/ld+json":
            fail(f"{label}: expected exactly one <script>, of type application/ld+json; "
                 f"found {[s.get('type', s.get('src', 'classic')) for s in page.scripts]}")
        for l in page.links:
            rel = l.get("rel", "")
            href = l.get("href", "")
            if rel in ("canonical", "alternate", "describedby"):
                continue
            if href.startswith(("http://", "https://", "//")):
                fail(f"{label}: third-party <link rel={rel!r}> {href}")
        for im in page.img_meta:
            if im.get("src", "").startswith(("http://", "https://", "//")):
                fail(f"{label}: third-party image {im['src']}")
        for s in page.scripts:
            if s.get("src"):
                fail(f"{label}: external script {s['src']}")

        # ---- JSON-LD (A-D) ----
        ld_text = ""
        ld = None
        if len(page.ld_blocks) != 1:
            fail(f"{label}: expected exactly one JSON-LD block, found {len(page.ld_blocks)}")
        else:
            ld_text = page.ld_blocks[0]
            try:
                ld = json.loads(ld_text)
            except json.JSONDecodeError as exc:
                fail(f"{label}: JSON-LD does not parse: {exc}")
        if isinstance(ld, dict):
            if "@context" not in ld or not isinstance(ld.get("@graph"), list):
                fail(f"{label}: JSON-LD needs a top-level @context and a @graph array")
                ld = None
        elif ld is not None:
            fail(f"{label}: JSON-LD top level is not an object")
            ld = None
        for banned in LD_BANNED:
            if banned in ld_text:
                fail(f"{label}: structured data contains {banned} - the page shows no verified rating")

        graph_nodes = ld["@graph"] if isinstance(ld, dict) else []
        by_type: dict[str, dict] = {}
        for node in graph_nodes:
            if not isinstance(node, dict):
                continue
            kinds = node.get("@type", [])
            for kind in ([kinds] if isinstance(kinds, str) else kinds):
                by_type.setdefault(kind, node)
        for kind in LD_TYPES:
            node = by_type.get(kind)
            if node is None:
                fail(f"{label}: JSON-LD @graph has no {kind} node")
                continue
            for field in LD_FIELDS.get(kind, []):
                if not filled(dig(node, field)):
                    fail(f"{label}: JSON-LD {kind} lacks a value for {field}")
        app_node = by_type.get("SoftwareApplication", {})
        app_langs = app_node.get("inLanguage", []) if isinstance(app_node, dict) else []
        if isinstance(app_langs, str):
            app_langs = [app_langs]
        for code in APP_LANGUAGES:
            if code not in app_langs:
                fail(f"{label}: JSON-LD SoftwareApplication.inLanguage lacks {code!r}")

        # ---- FAQ: visible articles, anchors and FAQPage must agree (E, F) ----
        items = FAQ_ITEM.findall(source)
        ids = [item[0] for item in items]
        faq_order[lang] = ids
        if ids != FAQ_IDS:
            fail(f"{label}: FAQ articles are {ids}, expected {FAQ_IDS}")
        faq_node = by_type.get("FAQPage", {})
        questions = faq_node.get("mainEntity", []) if isinstance(faq_node, dict) else []
        if not isinstance(questions, list):
            fail(f"{label}: FAQPage.mainEntity is not an array")
            questions = []
        if len(questions) != len(items):
            fail(f"{label}: FAQPage has {len(questions)} questions, page has {len(items)} faq-items")
        for i, ((fid, q_html, a_html), q) in enumerate(zip(items, questions), 1):
            name = q.get("name", "") if isinstance(q, dict) else ""
            text = (q.get("acceptedAnswer") or {}).get("text", "") if isinstance(q, dict) else ""
            if norm(name) != norm(q_html):
                fail(f"{label}: FAQ {i} ({fid}) question differs between page and JSON-LD")
            if not norm(text).startswith(norm(a_html)[:40]):
                fail(f"{label}: FAQ {i} ({fid}) answer in JSON-LD does not match the visible answer")

        # ---- section id sequence ----
        sections[lang] = re.findall(r'<section[^>]*\bid="([^"]+)"', source)
        if sections[lang] != SECTION_IDS:
            fail(f"{label}: <section> ids are {sections[lang]}, expected {SECTION_IDS}")

        # ---- MP4Flow recommendation: one inside the hero, one card in #formats ----
        hero = re.search(r'<section[^>]*\bclass="[^"]*\bhero\b[^"]*"[^>]*>(.*?)</section>', source, re.S)
        if not hero or "https://github.com/ixiehao/MP4Flow" not in hero.group(1):
            fail(f"{label}: the hero has no MP4Flow recommendation")
        fmt = re.search(r'<section[^>]*\bid="formats"[^>]*>(.*?)</section>', source, re.S)
        if not fmt or 'class="convert-card"' not in fmt.group(1):
            fail(f"{label}: #formats has no MP4Flow convert card")

        # ---- compact layout (2026-12-26 second pass): two format tables, folded lists ----
        fmt_html = fmt.group(1) if fmt else ""
        n_ftable = fmt_html.count('<table class="ftable">')
        n_faq_open = source.count('<details class="faq-item"')
        if n_ftable != 2:
            fail(f"{label}: #formats should hold two side-by-side .ftable tables, found {n_ftable}")
        if 'class="compare formats"' in source or "compare-foot" in fmt_html:
            fail(f"{label}: old single format table or its footnote is still in #formats")
        if '<details class="shortcuts">' not in source:
            fail(f"{label}: shortcuts are not a collapsed <details class=\"shortcuts\"> block")
        if re.search(r'<details class="shortcuts"[^>]*\bopen\b', source):
            fail(f"{label}: shortcuts must start collapsed")
        if not re.search(r'<details class="shortcuts">\s*<summary><h3>[^<]+</h3></summary>', source):
            fail(f"{label}: shortcuts summary must carry its heading")
        if re.search(r'<details class="faq-item"[^>]*\bopen\b', source):
            fail(f"{label}: FAQ entries must start collapsed")
        if n_faq_open != len(FAQ_IDS):
            fail(f"{label}: expected {len(FAQ_IDS)} <details class=\"faq-item\"> entries, found {n_faq_open}")
        if 'class="specs split"' in source or 'class="notes"' not in source:
            fail(f"{label}: #requirements should be the stacked specs block with side-by-side notes")
        if 'class="kit-lede"' in source or 'class="ticks"' in source:
            fail(f"{label}: the kit section should show the three host cards without the old lede/ticks")

        # ---- size guardrails (warn only) ----
        if path.stat().st_size > MAX_HTML_BYTES:
            warn(f"{label}: {path.stat().st_size} bytes (> {MAX_HTML_BYTES // 1024} KB)")

    # titles must differ between languages
    if len(titles) == len(PAGES) and len(set(titles.values())) != len(PAGES):
        fail(f"<title> values are not unique across languages: {titles}")
    if len(sections) == len(PAGES) and len({tuple(v) for v in sections.values()}) != 1:
        fail(f"<section> id sequence differs between languages: {sections}")
    if len(faq_order) == len(PAGES) and len({tuple(v) for v in faq_order.values()}) != 1:
        fail(f"FAQ id sequence differs between languages: {faq_order}")
    if sections:
        notes.append("section ids (all languages): " + " > ".join(sections[next(iter(sections))]))
        notes.append(f"FAQ items (all languages): {len(FAQ_IDS)}")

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

    # ---- Markdown mirrors (M) ----
    for lang, md in MARKDOWN.items():
        mirror = SITE / md.lstrip("/")
        if not mirror.is_file():
            fail(f"missing website{md}")
            continue
        text = mirror.read_text(encoding="utf-8")
        if not text.startswith("# "):
            fail(f"website{md}: must start with a '# ' heading")
        if not any(line.startswith("> ") for line in text.splitlines()):
            fail(f"website{md}: no '> ' summary line")
        if f"<{PAGES[lang][1]}>" not in text:
            fail(f"website{md}: does not carry <{PAGES[lang][1]}>")

    # ---- llms.txt (M) ----
    llms_path = SITE / "llms.txt"
    if not llms_path.is_file():
        fail("missing website/llms.txt")
    else:
        llms = llms_path.read_text(encoding="utf-8")
        lines = llms.splitlines()
        if not lines or not lines[0].startswith("# "):
            fail("website/llms.txt: first line must be a '# ' heading")
        if not any(l.startswith("> ") for l in lines):
            fail("website/llms.txt: no '> ' summary line")
        for _, canonical, _, _ in PAGES.values():
            if canonical not in llms:
                fail(f"website/llms.txt: does not mention {canonical}")
        if REPO not in llms:
            fail(f"website/llms.txt: does not mention {REPO}")
        for phrase in BANNED_PHRASES:
            if phrase in llms:
                fail(f"website/llms.txt: contains retired claim {phrase!r}")
        if len(llms.encode("utf-8")) > 12 * 1024:
            fail(f"website/llms.txt: {len(llms.encode('utf-8'))} bytes (> 12 KB)")
        for md in MARKDOWN.values():
            if f"{ORIGIN}{md}" not in llms:
                fail(f"website/llms.txt: does not link the Markdown mirror {ORIGIN}{md}")
        for m in re.finditer(r"\]\((https?://[^)\s]+)\)", llms):
            url = m.group(1)
            if url.startswith(ORIGIN):
                p = urlsplit(url).path
                if p.startswith("/NextFramePlayer"):
                    p = p[len("/NextFramePlayer"):] or "/"
                known = p in ("/", "/zh/", "/ja/", "/sitemap.xml", "/llms.txt", "/404.html",
                              *MARKDOWN.values()) or p.startswith("/assets/")
                if not known:
                    fail(f"website/llms.txt: link {url} is outside the known site paths")
            elif url.startswith(f"{REPO}/blob/main/"):
                rel = url[len(f"{REPO}/blob/main/"):].split("#")[0]
                if not (ROOT / rel).is_file():
                    fail(f"website/llms.txt: link {url} points at a file missing from the repository")
            elif not url.startswith((REPO, "https://github.com/ixiehao")):
                fail(f"website/llms.txt: link {url} is neither this site nor the GitHub repository")

    # ---- sitemap (P, Q) ----
    sitemap = (SITE / "sitemap.xml").read_text(encoding="utf-8")
    for _, canonical, _, _ in PAGES.values():
        if f"<loc>{canonical}</loc>" not in sitemap:
            fail(f"website/sitemap.xml: missing <loc>{canonical}</loc>")
    if sitemap.count('hreflang="ja"') != len(PAGES):
        fail("website/sitemap.xml: ja alternates are missing from some entries")
    if sitemap.count('hreflang="x-default"') != len(PAGES):
        fail("website/sitemap.xml: x-default alternates are missing from some entries")
    url_blocks = re.findall(r"<url>(.*?)</url>", sitemap, re.S)
    locs = [m.group(1).strip() for b in url_blocks if (m := re.search(r"<loc>(.*?)</loc>", b))]
    if len(url_blocks) != len(PAGES) or sorted(locs) != sorted(c for _, c, _, _ in PAGES.values()):
        fail(f"website/sitemap.xml: <loc> entries are {locs}, expected the {len(PAGES)} canonicals")
    today = dt.date.today()
    for block in url_blocks:
        m = re.search(r"<lastmod>(.*?)</lastmod>", block)
        if not m:
            fail("website/sitemap.xml: a <url> entry has no <lastmod>")
            continue
        try:
            lastmod = dt.date.fromisoformat(m.group(1).strip())
        except ValueError:
            fail(f"website/sitemap.xml: <lastmod>{m.group(1)}</lastmod> is not an ISO date")
            continue
        if lastmod > today + dt.timedelta(days=1):
            fail(f"website/sitemap.xml: <lastmod>{lastmod}</lastmod> is in the future")
        if lastmod < dt.date(2026, 12, 1):
            fail(f"website/sitemap.xml: <lastmod>{lastmod}</lastmod> predates the 0.1.0 release month")

    # ---- robots.txt (O) ----
    robots = (SITE / "robots.txt").read_text(encoding="utf-8")
    if f"Sitemap: {ORIGIN}/sitemap.xml" not in robots:
        fail("website/robots.txt: sitemap line is missing")
    if "Disallow" in robots:
        fail("website/robots.txt: contains a Disallow rule")
    for bot in AI_CRAWLERS:
        if f"User-agent: {bot}\nAllow: /" not in robots:
            fail(f"website/robots.txt: {bot} is not listed with 'Allow: /'")

    # ---- 404 page (S) ----
    nf_path = SITE / "404.html"
    if not nf_path.is_file():
        fail("missing website/404.html")
    else:
        nf = nf_path.read_text(encoding="utf-8")
        if 'name="robots" content="noindex"' not in nf:
            fail("website/404.html: missing robots noindex")
        for href in ("/NextFramePlayer/", "/NextFramePlayer/zh/", "/NextFramePlayer/ja/"):
            if f'href="{href}"' not in nf:
                fail(f"website/404.html: missing absolute link {href}")
        if "application/ld+json" in nf:
            fail("website/404.html: must not carry JSON-LD")
        if 'href="./' in nf or 'src="./' in nf:
            fail("website/404.html: uses a relative ./ reference, which breaks below the site root")

    # ---- size guardrails (T, warn only) ----
    css = SITE / "styles.css"
    if css.is_file() and css.stat().st_size > MAX_CSS_BYTES:
        warn(f"website/styles.css: {css.stat().st_size} bytes (> {MAX_CSS_BYTES // 1024} KB)")
    total = 0
    counted: set[Path] = set()   # the same file is referenced by several language pages
    for lang, page in parsed.items():
        for tag, url in page.refs:
            if tag == "img" and is_local(url):
                target = resolve(PAGES[lang][0], url)
                if target.is_file() and target not in counted:
                    counted.add(target)
                    total += target.stat().st_size
    if total > MAX_LOCAL_BYTES:
        warn(f"local images referenced by the pages total {total} bytes (> {MAX_LOCAL_BYTES // 1024} KB)")

    for line in notes:
        print(f"  {line}")
    for line in warnings:
        print(f"  ! warn: {line}")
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
