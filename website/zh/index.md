# NextFramePlayer — 轻量原生的 macOS 逐帧视频播放器

> 轻量、免费开源的 macOS 逐帧视频播放器：时间轴下胶片预览、⌘J 时间码跳转、方向键逐帧、当前帧存 PNG、可更新检查，附可嵌入的 Swift 播放器 Kit。

<https://ixiehao.github.io/NextFramePlayer/zh/>

NextFramePlayer 是免费、MIT 许可的 macOS 视频播放器，为必须停在某一帧的人而生：时间轴下的胶片预览、跟手的逐帧步进、⌘J 时间码直达、A–B 区间循环，以及把确认好的那一帧存成 PNG。同一个播放器就是 NextFramePlayerKit，一个可嵌入其他 Mac 应用的 Swift 包。

## 功能

- **胶片预览**：每格都是按视频原始比例完整呈现的一帧，最高 62 点；窄窗口六格、宽窗口最多十六格。可切换整段、10 秒与 30 秒范围；点一格停到那一帧，或在胶片上拖动浏览。
- **时间码与逐帧**：⌘J 打开的跳转框接受 `6.5`、`00:00:06.500` 或中文输入法下的全角数字。J / L 前后移动五秒；左右方向键逐帧（按住 Shift 为五帧，Option 跳到片头或片尾）；上下方向键以 5% 步进调节音量。
- **字幕与音轨**：可选择内嵌字幕与音轨，也可加载 SRT、WebVTT、ASS/SSA 并设置同步偏移；与视频同目录的同名字幕会自动载入。
- **画中画与全屏**：系统画中画窗口与主窗口共用同一个播放会话，开始播放后控件自动隐藏。
- **A–B 区间循环**：在时间轴上标出 A 与 B 反复看某一段；拖到区间外不清除标记。
- **保存一帧**：⇧⌘S 把确认好的那一帧按原分辨率存成 PNG 到指定位置，带旋转、不含字幕与控件；⌥⌘C 复制到剪贴板。源视频不会被改动。
- **默认私密**：历史记录默认关闭，关闭时清空最近视频与续播位置。打开文件默认暂停。不设账号、不做遥测；应用检查更新，仅在你主动选择时下载播放引擎或第三方源码。

## 格式

以下为 NextFramePlayer 0.2.0 配齐播放组件后的实测支持范围。同一扩展名的文件可能采用不同编码与音轨。

### 支持的格式

| 格式 / 编码 | 支持情况 |
| --- | --- |
| MP4 · H.264 (8/10-bit), HEVC (hvc1 / hev1), MPEG-4 Part 2, AV1 | 支持 |
| M4V · H.264, MPEG-4 Part 2 | 支持 |
| MOV · H.264, HEVC (hvc1), ProRes 422 HQ, MJPEG, DV | 支持 |
| MKV · H.264, HEVC, AV1 | 支持 |
| WebM · VP8, VP9 | 支持 |
| AVI · MJPEG + PCM | 支持 |
| FLV · H.264, H.263 | 支持 |
| TS · H.264, MPEG-2 | 支持 |
| M2TS · H.264 | 支持 |
| MPG · MPEG-1, MPEG-2 | 支持 |
| OGV · VP8 | 支持 |
| HEVC HDR10 (10-bit) | 支持 |

### 暂不支持的格式

| 格式 / 编码 | 支持情况 |
| --- | --- |
| AVI · H.264 + MP3 | 暂不支持 |
| AVI · MPEG-4 Part 2 + MP3 | 暂不支持 |
| AVI · MJPEG + MP3 / DV | 暂不支持 |
| WMV · WMV2 + WMA | 暂不支持 |
| MP4 · VP9 | 暂不支持 |
| TS / M2TS · HEVC | 暂不支持 |
| Dolby Vision | 暂不支持 |

AVI/H.264/MP3 样本片尾时间戳异常。WMV2 视频可解码，但 WMA 音轨不可用。HDR10 可解码，HDR/SDR 色彩准确性尚未验证。其余未确认完整播放的组合也归入暂不支持。

音轨与字幕：已测可用组合包括 AAC、AC-3、E-AC-3、ALAC、FLAC、PCM、DTS，以及内嵌 mov_text、外挂 SRT、WebVTT、ASS/SSA。实际支持取决于文件和轨道。

基于合成格式样本验证，其中 24 组解码与寻帧测试有 23 组完整视频通过。实体 Intel 和较旧 macOS 尚待验证。

如果文件打不开，在「设置 → 兼容播放引擎」或「帮助 → 检查依赖…」安装可选播放引擎，再选择「文件 → 使用兼容后端打开…」。仍无法播放时，可用 MP4Flow 转为兼容的 MP4。

[MP4Flow](https://github.com/ixiehao/MP4Flow) · [#formats](https://ixiehao.github.io/NextFramePlayer/zh/#formats)

## Kit

- [NextFramePlayerKit](https://github.com/ixiehao/NextFramePlayer/blob/main/docs/README.md) 就是应用里在用的同一个播放器，以 Swift 包提供，版本 0.3.1（标签 `Kit-v0.3.1`）。ShotMap、VideoLocator 与 MP4Flow 已经接入。

## 下载

**NextFramePlayer 0.2.0 (21) · Kit 0.3.1 · macOS 13+**

- [Apple 芯片 Mac DMG · 1.38 MB](https://github.com/ixiehao/NextFramePlayer/releases/download/v0.2.0/NextFramePlayer-0.2.0-Mac-AppleSilicon.dmg) · [可选播放引擎 ZIP · 13.12 MB](https://github.com/ixiehao/NextFramePlayer/releases/download/v0.2.0/NextFramePlayer-0.2.0-Mac-AppleSilicon-CompatibilityEngine.zip)
- [Intel 芯片 Mac DMG · 1.46 MB](https://github.com/ixiehao/NextFramePlayer/releases/download/v0.2.0/NextFramePlayer-0.2.0-Mac-Intel.dmg) · [可选播放引擎 ZIP · 14.18 MB](https://github.com/ixiehao/NextFramePlayer/releases/download/v0.2.0/NextFramePlayer-0.2.0-Mac-Intel-CompatibilityEngine.zip)
- [SHA-256 校验值](https://github.com/ixiehao/NextFramePlayer/releases/download/v0.2.0/SHA256SUMS.txt)

按 Mac 芯片选择 DMG，打开镜像并将 NextFramePlayer 拖入「应用程序」。两份 DMG 及应用均通过 Developer ID 签名和 Apple 公证。Intel 已在 Rosetta 环境实测，Intel 实机及较旧 macOS 仍待验收。

1. 打开 DMG，将 NextFramePlayer 拖入「应用程序」，然后从应用程序启动。
2. 需要更多格式时，打开「设置 → 兼容播放引擎」或「帮助 → 检查依赖…」，点击「下载安装兼容引擎」。
3. 也可下载对应 Mac 芯片的引擎 ZIP，在「从本地安装引擎…」中选择。第三方源码可单独下载。

可选播放引擎采用 LGPL 2.1 或更新版本许可的 FFmpeg 与 libmpv。独立源码附件包含双架构对应源码、许可证、补丁、构建工具及替换说明。播放不需要安装源码。 [第三方对应源码 ZIP · 68.23 MB](https://github.com/ixiehao/NextFramePlayer/releases/download/v0.2.0/NextFramePlayer-0.2.0-CompatibilitySource.zip).

## 源码

- [GitHub](https://github.com/ixiehao/NextFramePlayer) · [MIT 许可](https://github.com/ixiehao/NextFramePlayer/blob/main/LICENSE) · [第三方声明](https://github.com/ixiehao/NextFramePlayer/blob/main/NOTICE.md)
- [v0.2.0 发布页](https://github.com/ixiehao/NextFramePlayer/releases/tag/v0.2.0)

## 演示素材

- 官网页面的截图与分享图使用《Tears of Steel》（2012）© Blender Foundation / Blender Institute，采用 [CC BY 3.0](https://creativecommons.org/licenses/by/3.0/) 许可（[项目页](https://mango.blender.org/)）；该视频不随应用分发。

## 其他语言

- [English](https://ixiehao.github.io/NextFramePlayer/index.md)
- [日本語](https://ixiehao.github.io/NextFramePlayer/ja/index.md)

感谢 Paweł Kuna 与 Tabler Icons 贡献者提供 MIT 许可的界面图标。 [Tabler Icons](https://github.com/tabler/tabler-icons) · [MIT](../assets/tabler-icons-LICENSE.txt).
