# NextFramePlayer

**快速浏览视频，精确找到画面。** 基于 AVFoundation 的 macOS 原生播放器：时间轴下方是一条真实解码的胶片预览，触控板拖动跟得上手，点击缩略图就落在你点的那一帧。同一个播放器也作为 Swift 包 **NextFramePlayerKit** 发布，可直接嵌入你自己的 Mac 应用。

[官网](https://ixiehao.github.io/NextFramePlayer/zh/) · [English](README.en.md) · [日本語](README.ja.md) · [源代码](https://github.com/ixiehao/NextFramePlayer) · [报告问题](https://github.com/ixiehao/NextFramePlayer/issues/new/choose)

<img src="website/assets/player-full.webp" width="880" alt="NextFramePlayer 主窗口：暂停的视频画面，下方是十格胶片预览，左侧为播放列表侧栏与音量控件">

## 下载

公开测试版 **0.1.0 (15)**，需要 macOS 13.0 或更新。按芯片选一个磁盘映像，打开后把应用拖进「应用程序」。

| 芯片 | 安装包 | 大小 | 签名 | 验证状态 |
| --- | --- | --- | --- | --- |
| Apple 芯片（arm64） | [NextFramePlayer-0.1.0-Mac-AppleSilicon.dmg](https://github.com/ixiehao/NextFramePlayer/releases/download/v0.1.0-beta.1/NextFramePlayer-0.1.0-Mac-AppleSilicon.dmg) · [SHA-256](https://github.com/ixiehao/NextFramePlayer/releases/download/v0.1.0-beta.1/NextFramePlayer-0.1.0-Mac-AppleSilicon.dmg.sha256) | 1.1 MB | ad-hoc，未公证 | 已在本机实机安装、启动、播放验证 |
| Intel（x86_64） | [NextFramePlayer-0.1.0-Mac-Intel.dmg](https://github.com/ixiehao/NextFramePlayer/releases/download/v0.1.0-beta.1/NextFramePlayer-0.1.0-Mac-Intel.dmg) · [SHA-256](https://github.com/ixiehao/NextFramePlayer/releases/download/v0.1.0-beta.1/NextFramePlayer-0.1.0-Mac-Intel.dmg.sha256) | 1.2 MB | ad-hoc，未公证 | **仅交叉编译、签名与包结构校验，从未在 Intel 实机运行** |

同名 ZIP 与 `SHA256SUMS.txt` 保留在 [v0.1.0-beta.1 发布页](https://github.com/ixiehao/NextFramePlayer/releases/tag/v0.1.0-beta.1)。

### 安装

1. 打开下载的 DMG，把 **NextFramePlayer** 拖到「应用程序」文件夹快捷方式上。
2. 从「应用程序」启动。这一版是 ad-hoc 签名、未经 Apple 公证，macOS 可能拦下首次启动。
3. 若被拦下：打开「系统设置 → 隐私与安全性」，点「仍要打开」，再确认一次。
4. 按 ⌘O 打开视频，或把文件拖到窗口上。胶片预览出现在时间轴下方。

校验下载（可选）：

```sh
shasum -a 256 NextFramePlayer-0.1.0-Mac-AppleSilicon.dmg   # 与 .dmg.sha256 内容一致
```

## 功能

**胶片预览与寻帧**
- 时间轴下方是一条真实解码的胶片预览，格数随窗口宽度动态变化，从 6 格到 16 格不等（大约每 82 点宽度一格）；支持全片、10 秒、30 秒三档范围，先出播放头附近，再成批补齐其余。
- 悬停独立预览，单击跳到该图的实际采样时刻，拖动连续浏览；Option 微调并抑制惯性尾部。
- 暂停且空闲 20 秒后只回收当前不可见的缩略图，屏幕上那条胶片原样保留——不会出现空格或重新解码的闪动。应用隐藏或窗口关闭时清空缓存并归还空闲内存页，回来后自动重建同一条胶片。

**定位与播放**
- ⌘J 打开跳转框，接受 `6.5`、`00:00:06.500`，也接受中文输入法的全角数字；J / L 前后五秒；左右方向键逐帧（⇧ 一次五帧，⌥ 跳到起点 / 终点）；上下方向键以 5% 为步长调节音量。
- 触控板与滚轮手感集中在 `TimelineWheelTuning`：画面跟随输入的节拍 16 ms，抬手 80 ms 内提交定位并保留惯性尾部；主轴锁定需累计 3 点以上位移，避免斜向滑动被首个到达的轴抢占。
- 播放方式四种：播完停止、顺序播放、单片循环、列表循环；片尾行为只由真实播放完成触发，拖到末尾或逐帧到末尾都不跳片。

**字幕、音轨与画面**
- 内嵌字幕轨，或导入 SRT、WebVTT、ASS/SSA 文本字幕并 ±0.1 秒调同步；同目录同名文件自动关联。
- 「音频」菜单切换原生音轨；系统画中画与主窗口共用同一个播放会话。
- 左/右旋转 90°，播放画面、窗口适配、缩略图与悬停预览同步旋转；源文件不改。
- 保存或复制当前确认帧的全分辨率 PNG，已套用显示旋转，不含字幕与窗口控件。
- 可选连接 VideoLocator 主数据库（只读 SQLite），在当前视频时间轴和标记面板显示、筛选并点击标签；连接不可用时不影响正常播放。

**A–B 区间循环**
- 在时间轴标出 A 与 B 反复复看；定位到区间外暂停循环但保留标记，清除后恢复正常片尾。系统真实媒体探针结果见 [测试文档](docs/TESTING.md)。

**窗口、信息与隐私**
- 普通窗口按视频显示比例自适应，横竖屏与带旋转信息的视频换片后自动贴合；窗口置顶、实际大小 / 50% / 适合屏幕。
- ⌘I 视频信息面板：容器、时长、文件大小、编码与显示分辨率、宽高比、帧率、音轨细节，可复制纯文本。
- 历史记录默认关闭，一关即清空最近视频与续播位置。无账号、无埋点、无网络请求。

## NextFramePlayerKit：把播放器嵌进你的应用

这个应用里的播放器就是 `NextFramePlayerKit` 这个 Swift 包本身，不是另做的一份 SDK。加一条依赖，你的 Mac 应用就有视频画面、胶片预览、手势、字幕、音轨和画中画，而菜单、队列和数据模型仍然是你自己的。

- **一个产品，无外部依赖。** 不用 FFmpeg，不起辅助进程，不运行时下载。唯一内嵌依赖是随仓库分发的 MediaPlayback 源码快照；图标为 Tabler Icons 子集。均为 MIT。
- **占用很小。** 最多两个缩略图生成器、24 MiB 缓存预算、三级空闲回收；播放器隐藏或窗口关闭时取消在途解码、清空缓存并把空闲内存页交还系统。
- **控制权留在宿主。** 窗口、菜单、快捷键、语言、存储由宿主决定；Kit 通过稳定 API 暴露会话、标记、截图与 A–B 区间。
- **版本固定。** 接入方锁定一个确切提交，更新 Kit 不会悄悄改变已经接入的应用。

```swift
// Package.swift
.package(url: "https://github.com/ixiehao/NextFramePlayer.git",
         revision: "9ab121ebb17436205b4ce6faa9e184a7dc0e9654")

// 宿主 target 依赖
.product(name: "NextFramePlayerKit", package: "NextFramePlayer")
```

```swift
// SwiftUI 宿主
PlayerView(session: session, markers: markers, language: .simplifiedChinese)
    .task(id: video) { session.open(video, at: startTime) }
    .onDisappear { session.close() }
```

固定的 `9ab121e` 是标签 **Kit-v0.2.1** 的提交。完整接入步骤、宿主生命周期与升级流程见 [播放器组件与集成](docs/README.md) 与 [Kit 接入与更新规范](docs/Kit接入与更新规范.md)；`bash Scripts/kit-status.sh` 可核对源码与各宿主版本锁。

### 已接入的应用（集成分支，已验证；尚未随公开版本发行）

ShotMap、VideoLocator、MP4Flow 都在集成分支 `codex/nextframeplayer-integration` 接入了同一个播放器，并在各自的实际业务流程中通过验收。**它们当前公开发行的版本（ShotMap v0.2.27、MP4Flow v1.6.1、VideoLocator v0.4.0）还不包含 NextFramePlayerKit**，将在之后的版本里随宿主发布。下表的截图来自接入后的集成分支：

| | ShotMap | Video Locator | MP4Flow |
| --- | --- | --- | --- |
| 截图 | <img src="website/assets/hosts/shotmap-zh.webp" width="230" alt="ShotMap 工作区：视频分镜网格与审片界面"> | <img src="website/assets/hosts/videolocator.webp" width="230" alt="Video Locator 素材库窗口，列出本地视频文件"> | <img src="website/assets/hosts/mp4flow.webp" width="230" alt="MP4Flow 转换队列与裁剪预览"> |
| 用途 | 视频分镜与帧表，播放器直接嵌在审片工作区 | 用描述搜索本地素材，结果在同一个胶片预览里打开并回写标签 | MP4 转换与轻量剪辑，用播放器做裁剪预览和逐帧核对 |
| 链接 | [github.com/ixiehao/ShotMap](https://github.com/ixiehao/ShotMap) | [github.com/ixiehao/VideoLocator](https://github.com/ixiehao/VideoLocator) | [github.com/ixiehao/MP4Flow](https://github.com/ixiehao/MP4Flow) |

## 常用快捷键

| 操作 | 快捷键 |
| --- | --- |
| 打开视频 | ⌘O |
| 播放 / 暂停 | Space |
| 后退 / 前进一帧 | ← / → |
| 前后五帧 | ⇧← / ⇧→ |
| 后退 / 前进 5 秒 | J / L |
| 跳到起点 / 终点 | ⌥← / ⌥→ |
| 跳转到时间 | ⌘J |
| 上一个 / 下一个视频 | ⌘[ / ⌘] |
| 保存当前帧 / 复制当前帧 | ⇧⌘S / ⌥⌘C |
| 顺时针 / 逆时针旋转 | ⌥⌘R / ⇧⌥⌘R |
| 侧栏 / 胶片 / 播放列表 | ⌥⌘S / ⌥⌘F / ⌥⌘L |
| 视频信息 | ⌘I |
| 音量 ±5% / 静音 | ↑ / ↓ · M |
| 全屏 | ⌃⌘F |
| 实际大小 / 50% / 适合屏幕 | ⌘1 / ⌘2 / ⌘3 |
| 设置 | ⌘, |

## 系统要求与已知限制

- **系统**：macOS 13.0 或更新，Apple 芯片或 Intel。
- **格式**：AVFoundation 能解的格式。已用 H.264、HEVC、VFR、长 GOP、4K H.264 的合成素材验证，见 [兼容矩阵](docs/TESTING.md)。
- **界面语言**：英语与简体中文，运行时即时切换；官网另提供日语说明页。
- **签名**：ad-hoc（`codesign --sign -`），未经 Apple 公证，首次启动需一次 Gatekeeper 确认。
- **Intel**：`x86_64` 包已交叉编译、签名并校验包结构，但从未在 Intel 实机运行。解码、窗口适配与触控板手感未验证。
- **未测**：HDR、10-bit、Dolby Vision 素材；复杂 ASS/SSA 排版按样式文本播放，不做逐字定位。
- **写入范围**：除应用包内内容外，只写本应用偏好，以及在你开启历史记录后的最近视频与续播位置。当你主动保存当前帧（⇧⌘S）时，应用会把 PNG 写入你在保存面板里选择的位置，并且不会覆盖源视频。

## 反馈

遇到某一帧表现异常，请附上 macOS 版本、Mac 机型和文件类型，到 [Issues](https://github.com/ixiehao/NextFramePlayer/issues/new/choose) 反馈。测试记录与兼容性清单见 [TESTING](docs/TESTING.md)。

## 从源码构建

已验证工具链为 Xcode 27.2、Swift 6.4.2，包清单为 Swift tools 5.9。无外部 SwiftPM 依赖。

```sh
bash Scripts/build-app.sh arm64     # 生成本地原型 .app 到 dist/arm64/
bash Scripts/package-dmg.sh         # 生成可拖入「应用程序」的 DMG 到 dist/
swift test --disable-sandbox        # 需要先跑 Scripts/make-fixtures.sh 生成合成素材
```

打包细节、夹具脚本与完整验证命令见 [开发文档](docs/README.md)；DMG 的打包流程与可复现范围（应用包逐字节一致，镜像哈希随构建时刻变化）见 [安装包构建](docs/INSTALLER-BUILD.md)。

## 许可

本项目采用 [MIT 许可](LICENSE)。第三方组件与图标许可见 [NOTICE](NOTICE.md)：MediaPlayback（MIT）、Tabler Icons Outline v3.57.0（MIT）。三个许可证全文随应用包分发，可在「关于 NextFramePlayer → 许可与致谢」离线阅读。
