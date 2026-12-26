# 官网与分享图导出记录

全部位图由 `python3 Scripts/make-site-assets.py --shot <capture>` 生成，脚本即设计源。
参数：VI 墨 `#12161C`、纸白 `#F3F4F6`、琥珀 `#E6A64E`；分享卡 1200×630 PNG，GitHub 预览 1280×640。
字体：SF Pro（拉丁）/ Hiragino Sans GB（中日文），仅系统字体，无外部下载。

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
| `social/og-en.png` | 1200×630 | 142,921 | `24406483b835f3fd` |
| `social/og-zh.png` | 1200×630 | 160,135 | `e8ad6782b7903685` |
| `social/og-ja.png` | 1200×630 | 155,436 | `8835ddd8c020c368` |
| `social/github-preview.png` | 1280×640 | 149,608 | `581d9d861be626bb` |

可读性守卫（脚本内断言）：标题与副标题各自不超出左右各 96 px 的版心；排版自下而上锚定，标题末行到副标题 ≥ 28 px、副标题到兼容性说明 ≥ 26 px、兼容性说明到琥珀分隔线 ≥ 24 px（标题按 1 px 描边计入墨迹高度）；保存后再按像素复查，三个间隙带内不得有任何墨迹行（max(r,g,b) > 110）。`Scripts/check-site.py` 另行校验卡片尺寸。
