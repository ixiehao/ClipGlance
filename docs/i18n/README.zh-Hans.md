# NextFramePlayer

**快速浏览视频，精确找到画面。** 轻量、原生的 macOS 播放器，基于 AVFoundation：时间轴下方是一条真实解码的胶片预览，触控板拖动跟得上手，点哪一帧就停在哪一帧。同一个播放器也是 Swift 包 **NextFramePlayerKit**，可以嵌进你自己的 Mac 应用。

[官网](https://ixiehao.github.io/NextFramePlayer/zh/) · [English](../../README.md) · [日本語](README.ja.md) · [源代码](https://github.com/ixiehao/NextFramePlayer) · [报告问题](https://github.com/ixiehao/NextFramePlayer/issues/new/choose)

<img src="../../website/assets/player-full.webp" width="880" alt="NextFramePlayer 主窗口：暂停的《Tears of Steel》画面，下方是八格胶片预览，右侧为播放列表侧栏与音量控件">

> **演示视频署名：**《Tears of Steel》（2012）© Blender Foundation / Blender Institute，采用 [CC BY 3.0](https://creativecommons.org/licenses/by/3.0/) 许可。上方截图、官网图片与分享卡均使用该视频的画面。

## 下载

正式版 **0.1.0 (16)**，需要 macOS 13.0 或更新。按芯片选一个磁盘映像，打开后把应用拖进「应用程序」。

| 芯片 | 安装包 | 大小 | 签名 | 验证状态 |
| --- | --- | --- | --- | --- |
| Apple 芯片（arm64） | [NextFramePlayer-0.1.0-Mac-AppleSilicon.dmg](https://github.com/ixiehao/NextFramePlayer/releases/download/v0.1.0/NextFramePlayer-0.1.0-Mac-AppleSilicon.dmg) · [SHA-256](https://github.com/ixiehao/NextFramePlayer/releases/download/v0.1.0/NextFramePlayer-0.1.0-Mac-AppleSilicon.dmg.sha256) | 1.1 MB | ad-hoc，未公证 | 已在本机实机安装、启动、播放验证 |
| Intel（x86_64） | [NextFramePlayer-0.1.0-Mac-Intel.dmg](https://github.com/ixiehao/NextFramePlayer/releases/download/v0.1.0/NextFramePlayer-0.1.0-Mac-Intel.dmg) · [SHA-256](https://github.com/ixiehao/NextFramePlayer/releases/download/v0.1.0/NextFramePlayer-0.1.0-Mac-Intel.dmg.sha256) | 1.2 MB | ad-hoc，未公证 | **仅交叉编译、签名与包结构校验，从未在 Intel 实机运行** |

`SHA256SUMS.txt` 随本次发布附上；此前的测试版 v0.1.0-beta.1（含两个 ZIP）保留在[旧发布页](https://github.com/ixiehao/NextFramePlayer/releases/tag/v0.1.0-beta.1)。

### 安装

1. 打开 DMG，把 **NextFramePlayer** 拖到「应用程序」快捷方式上。
2. 从「应用程序」启动。这一版是 ad-hoc 签名、未经公证，macOS 可能拦下首次启动：打开「系统设置 → 隐私与安全性」，点「仍要打开」并确认。
3. 按 ⌘O 打开视频，或把文件拖到窗口上。

校验下载：

```sh
shasum -a 256 -c SHA256SUMS.txt   # 或与旁边的 .dmg.sha256 对照
```

## 功能

- **胶片预览。** 时间轴下方是真实解码的缩略图，高度最高 62pt，按视频实际显示比例自动调整格数和尺寸，整张横竖屏画面都完整铺满胶片条。支持全片、10 秒、30 秒三档范围；悬停预览，单击白线位置跳转，拖动连续浏览。空闲回收保留可见的缩略图。
- **逐帧定位。** ← / → 走一帧（⇧ 走五帧，⌥ 跳到起点或终点）；⌘J 跳到时间码（`6.5`、`00:00:06.500` 或全角数字）；J / L 前后 5 秒。
- **播放。** ↑ / ↓ 以 5% 为步长调音量，M 静音；四种片尾行为：播完停止、顺序播放、单片循环、列表循环。
- **字幕与音轨。** 内嵌字幕轨，或 SRT / WebVTT / ASS / SSA 外挂字幕并 ±0.1 秒调同步；切换音轨；系统画中画。
- **画面。** 左右旋转 90°；⇧⌘S 把确认好的那一帧存成全分辨率 PNG，⌥⌘C 复制到剪贴板。源视频不会被改写。
- **A–B 循环。** 在时间轴上标出区间，反复复看。
- **信息与窗口。** ⌘I 查看封装、编码、编码与显示分辨率、帧率与音轨；普通窗口按视频比例自适应，小窗口自动只保留进度条；置顶、实际大小、50%、适合屏幕。
- **默认私密。** 历史记录默认关闭；没有账号，没有遥测。应用只在启动时和「帮助 → 检查更新…」时访问 GitHub 查询是否有更新的正式版，由你决定是否打开发布页，不会自行下载安装包。
- **界面语言。** 英语、简体中文、繁體中文、日本語；跟随系统或运行时切换。
- **打开即播。** 可在设置里选择打开文件时自动播放还是保持暂停，默认暂停。

## NextFramePlayerKit：把播放器嵌进你的应用

应用里的播放器就是 `NextFramePlayerKit` 这个 Swift 包。加一条依赖，你的 Mac 应用就有视频画面、胶片预览、手势、字幕、音轨和画中画，而菜单、队列和数据模型仍然是你自己的。

- **无外部依赖。** 不用 FFmpeg，不起辅助进程，不运行时下载；只内嵌 MediaPlayback 源码快照与 Tabler Icons 子集（均为 MIT）。
- **占用很小。** 最多两个缩略图生成器、24 MiB 缓存预算、三级空闲回收。
- **控制权留在宿主。** 窗口、菜单、快捷键、语言、存储由宿主决定；Kit 通过稳定 API 暴露会话、标记、截图与 A–B 区间。
- **版本固定。** 接入方锁定一个确切提交，更新 Kit 不会悄悄改变已经接入的应用。

```swift
// Package.swift
.package(url: "https://github.com/ixiehao/NextFramePlayer.git",
         revision: "07faf3ae5a20dd6d3c6cf2af4698e2e7e53428ed")

// 宿主 target 依赖
.product(name: "NextFramePlayerKit", package: "NextFramePlayer")
```

```swift
// SwiftUI 宿主
PlayerView(session: session, markers: markers, language: .simplifiedChinese)
    .task(id: video) { session.open(video, at: startTime) }
    .onDisappear { session.close() }
```

固定的 `07faf3a` 是标签 **Kit-v0.2.2** 的提交。完整接入步骤、宿主生命周期与升级流程见 [播放器组件与集成](../README.md) 与 [Kit 接入与更新规范](../Kit接入与更新规范.md)；`bash Scripts/kit-status.sh` 可核对源码与各宿主版本锁。

### 接入的软件

| | ShotMap | Video Locator | MP4Flow |
| --- | --- | --- | --- |
| 截图 | <img src="../../website/assets/hosts/shotmap-zh.webp" width="230" alt="ShotMap 工作区：视频分镜网格与审片界面"> | <img src="../../website/assets/hosts/videolocator.webp" width="230" alt="Video Locator 素材库窗口，列出本地视频文件"> | <img src="../../website/assets/hosts/mp4flow.webp" width="230" alt="MP4Flow 转换队列与裁剪预览"> |
| 用途 | 视频分镜与帧表，播放器直接嵌在审片工作区 | 用描述搜索本地素材，结果在同一个胶片预览里打开并回写标签 | MP4 转换与轻量剪辑，用播放器做裁剪预览与逐帧核对 |
| 链接 | [github.com/ixiehao/ShotMap](https://github.com/ixiehao/ShotMap) | [github.com/ixiehao/VideoLocator](https://github.com/ixiehao/VideoLocator) | [github.com/ixiehao/MP4Flow](https://github.com/ixiehao/MP4Flow) |

## 常用快捷键

| 操作 | 快捷键 |
| --- | --- |
| 打开视频 | ⌘O |
| 播放 / 暂停 | Space |
| 后退 / 前进一帧 | ← / → |
| 前后五帧 | ⇧← / ⇧→ |
| 前后五秒 | J / L |
| 跳转到时间 | ⌘J |
| 上一个 / 下一个视频 | ⌘[ / ⌘] |
| 保存 / 复制当前帧 | ⇧⌘S / ⌥⌘C |
| 音量 ±5% / 静音 | ↑ / ↓ · M |
| 设置 | ⌘, |

其余（旋转、面板、全屏、实际大小、视频信息）见「帮助 → NextFramePlayer 帮助」。

## 系统要求与已知限制

- **系统**：macOS 13.0 或更新，Apple 芯片或 Intel。
- **格式**：AVFoundation 能解的格式——H.264、标签为 `hvc1` 的 HEVC、ProRes、MPEG-2 能播；MKV、WebM、AVI、WMV、FLV 与标签为 `hev1` 的 HEVC 不能。实测表见[官网](https://ixiehao.github.io/NextFramePlayer/zh/#formats)与 [TESTING](../TESTING.md)。
- **签名**：ad-hoc（`codesign --sign -`），未经 Apple 公证，首次启动需一次 Gatekeeper 确认。
- **Intel**：`x86_64` 包已交叉编译、签名并校验包结构，但从未在 Intel 实机运行。
- **未测**：HDR10 / 10-bit 颜色是否正确、杜比视界；复杂 ASS/SSA 排版按样式文本播放。
- **写入范围**：只写本应用偏好，开启历史记录后另存最近视频与续播位置；⇧⌘S 只把 PNG 写到你选择的位置。

## 反馈与源码

遇到问题请附上 macOS 版本、Mac 机型和文件类型到 [Issues](https://github.com/ixiehao/NextFramePlayer/issues/new/choose) 反馈；测试记录与兼容矩阵见 [TESTING](../TESTING.md)。

已验证工具链为 Xcode 27.2、Swift 6.4.2（Swift tools 5.9），无外部 SwiftPM 依赖。

```sh
bash Scripts/build-app.sh arm64     # 生成本地 .app 到 dist/arm64/
bash Scripts/package-dmg.sh         # 生成 DMG 到 dist/
swift test --disable-sandbox        # 先跑 Scripts/make-fixtures.sh
```

打包细节见[开发文档](../README.md)；可复现范围（应用包逐字节一致，镜像哈希随构建时刻变化）见[安装包构建](../INSTALLER-BUILD.md)。

## 许可

[MIT](../../LICENSE)。第三方组件与图标见 [NOTICE](../NOTICE.md)：MediaPlayback（MIT）、Tabler Icons Outline v3.57.0（MIT）。三份许可证全文随应用包分发，可在「关于 NextFramePlayer → 许可与致谢」离线阅读。

- 官网与 README 演示图及分享卡中的视频素材为《Tears of Steel》（2012）© Blender Foundation / Blender Institute，采用 [CC BY 3.0](https://creativecommons.org/licenses/by/3.0/) 许可（[项目页](https://mango.blender.org/)）。该视频不随应用分发。
