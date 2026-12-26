# 官网与分享图导出记录

全部位图由 `python3 Scripts/make-site-assets.py --shot <capture>` 生成，脚本即设计源。
分享卡采用十个产品共用的统一模板（`Scripts/unified_social_card.py`，与 Sing Your Way Up 同一份文件）：左侧品牌区、51px 两行标题（第二行琥珀）、25px 描述、底部说明，右侧 414px 截图框；仅配色与文案因产品而异。
参数：底色 `#12161C` → 右下 `#332B22` 的 125° 渐变、纸白 `#FFFFFF`、琥珀 `#E6A64E`、辅文 `#CBD0D6`；分享卡 1200×630 PNG，GitHub 预览 1280×640。
字体：SF Pro（拉丁）/ Hiragino Sans GB（中日文），仅系统字体，无外部下载；渲染为无头 Chrome（与 2026-12-25 七款同源模板）。

来源截图：`player-0.1.0-paused-full.png`（2160×1216，0.1.0 (15) 实包）

| 文件 | 尺寸 | 字节 | SHA-256 前 16 位 |
| --- | --- | --- | --- |
| `icon-512.png` | 512×512 | 18,580 | `42a4a1163c7af097` |
| `player-full.webp` | 1728×972 | 32,028 | `bf6c36e9a8dfa53e` |
| `filmstrip.webp` | 1728×126 | 5,786 | `5440eec16cc82666` |
| `hosts/shotmap-en.webp` | 800×502 | 42,340 | — |
| `hosts/shotmap-zh.webp` | 800×502 | 41,536 | — |
| `hosts/mp4flow.webp` | 800×554 | 20,686 | — |
| `hosts/videolocator.webp` | 800×488 | 26,984 | — |
| `social/og-en.png` | 1200×630 | 335,752 | `9de9afa0276cfed6` |
| `social/og-zh.png` | 1200×630 | 340,247 | `4b9370eafbe27a6d` |
| `social/og-ja.png` | 1200×630 | 337,520 | `0c09d8665ed64483` |
| `social/github-preview.png` | 1280×640 | 334,256 | `dc86717b5afd8701` |

可读性守卫（脚本内断言）：标题超宽时由 51px 逐级缩到不低于 34px；保存后按像素复查，文案墨迹不得越出版心右界（1200 卡 x≤530、1280 卡 x≤572），不得压到底部说明带（y≤575），文案列与截图框之间的留白带（x 530–547 / 572–594）不得有任何亮色墨迹。`Scripts/check-site.py` 另行校验卡片尺寸。
