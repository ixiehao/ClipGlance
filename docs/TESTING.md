# NextFramePlayer 测试与兼容矩阵

本文说明本项目**本地 QA 夹具**怎么生成、测试怎么跑、兼容矩阵怎么测和怎么看。它只覆盖本地验证，不涉及打包、签名与发布流程（那些见[开发文档](README.md)和项目 README）。

- 夹具全部由 FFmpeg 合成，除双音轨夹具的测试音外均为无声，无人像、无用户素材，可随时重建。
- 夹具与实测报告都落在 `.build/` 下，不进入版本库。
- 本机验证基线：macOS 27.3 · arm64 · Apple Swift 6.4.2。其他系统与架构见[已知边界](#七已知边界与待验项)。
- [开发文档](README.md)「验证」一节统一使用本页的夹具和验证命令。

## 一、快速开始

```sh
# 1. 生成夹具（首次或需要重建时）
bash Scripts/make-fixtures.sh
bash Scripts/make-fixtures.sh --out .build/seek-fixtures flash
bash Scripts/make-fixtures.sh --out .build/subtitle-fixtures subtitles
bash Scripts/make-audio-fixture.sh

# 2. 跑测试：带上真实解码用例
NEXTFRAMEPLAYER_TEST_VIDEO="$PWD/.build/qa-fixtures/h264-640x360-30fps-12s.mp4" \
NEXTFRAMEPLAYER_TEST_FLASH_VIDEO="$PWD/.build/seek-fixtures/h264-flash-320x180-120s.mp4" \
NEXTFRAMEPLAYER_TEST_SUBTITLE_VIDEO="$PWD/.build/subtitle-fixtures/h264-subtitles-640x360-30fps-12s.mp4" \
NEXTFRAMEPLAYER_TEST_AUDIO_VIDEO="$PWD/.build/qa-fixtures/h264-audio-tracks-640x360-30fps-12s.mp4" \
    swift test --disable-sandbox

# 3. 兼容矩阵实测
bash Scripts/check-compatibility.sh
```

`make-fixtures.sh` 结束时会打印第 2、3 步的完整命令，可直接复制。

前置依赖：

| 依赖 | 用途 | 缺失时 |
| --- | --- | --- |
| Xcode / Swift 工具链 | 编译与测试 | 无法构建 |
| FFmpeg（`brew install ffmpeg`，需支持 `-display_rotation`） | 生成夹具 | 只影响夹具生成，不影响已有夹具的测试 |
| bash | 两个脚本 | macOS 自带 3.2 即可，脚本未使用 bash 4 语法 |

## 二、夹具清单

| 名称 | 文件 | 参数 | 检验目的 |
| --- | --- | --- | --- |
| `primary` | `h264-640x360-30fps-12s.mp4` | H.264 / 640×360 / 30fps / 12s / GOP 30 | **测试基准**。1.0s、3.5s、4.5s 都落在帧边界，`testNativePlaybackSeekAndSwitch` 的 0.04s 断言依赖这一点 |
| `vfr` | `h264-vfr-640x360-8s.mp4` | H.264 / 30fps 名义 / 每 4 帧 +40ms 偏移 | 可变帧时长下的定位与逐帧容错 |
| `longgop` | `h264-longgop-1280x720-30fps-20s.mp4` | H.264 / 1280×720 / 30fps / 20s / GOP 300、B 帧 | 非关键帧定位耗时、逐帧可用性 |
| `hevc` | `hevc-1280x720-30fps-8s.mp4` | HEVC（`hvc1` 标签）/ 1280×720 / 30fps / 8s | 硬解与缩略图提取 |
| `uhd` | `h264-uhd-3840x2160-30fps-4s.mp4` | H.264 / 3840×2160 / 30fps / 4s | 大画面的解码、缩略图耗时与内存 |
| `portrait` | `h264-portrait-360x640-8s.mp4` | H.264 / 360×640 / 30fps / 8s | 竖屏画面及窄窗口贴合 |
| `rotated` | `h264-rotation90-640x360-8s.mp4` | H.264 / 640×360 编码 / 90° 显示旋转 | 验证显示尺寸为 360×640，窗口按实际画面旋转 |
| `flash`（单独生成） | `h264-flash-320x180-120s.mp4` | H.264 / 320×180 / 30fps / 120s | 42.2–43.2 秒唯一黄色场景，用于局部预览、采样帧点击定位和实际颜色验证 |
| `audio`（单独生成） | `h264-audio-tracks-640x360-30fps-12s.mp4` | H.264 / 640×360 / 12s，两个含不同测试音的 AAC 音轨 | 独立原生音轨选择、实际媒体选择与换片隔离 |
| `subtitles`（单独生成） | `h264-subtitles-640x360-30fps-12s.mp4` | H.264 / 640×360 / 12s，内嵌 mov_text 字幕 | 内嵌轨选择/关闭、外置字幕切换、同步与旋转播放回归 |

生成规则中两个不能省的细节：

- HEVC 必须带 `-tag:v hvc1`。缺省的 `hev1` 标签会被 AVFoundation 拒绝播放，夹具就失去意义。
- 变帧率夹具靠 `setpts` 给每 4 帧加 40ms 偏移再加 `-fps_mode vfr`，这样 `r_frame_rate` 与 `avg_frame_rate` 才会不一致，可被真实识别为 VFR。

单独生成某个夹具：

```sh
bash Scripts/make-fixtures.sh primary        # 只生成基准夹具
bash Scripts/make-fixtures.sh --force vfr    # 强制重建变帧率夹具
bash Scripts/make-fixtures.sh --out /tmp/qa  # 换个目录
bash Scripts/make-fixtures.sh --list         # 看名称与用途
```

## 三、测试分层

| 用例 | 需要夹具 | 说明 |
| --- | --- | --- |
| `testTimelineBoundsAndTimeParser` | 否 | 时间轴映射与时间码解析 |
| `testHorizontalWheelMatchesTimelineDirectionAndPreservesVertical` | 否 | 滚轮方向与 Option 细调系数 |
| `testFilmstripSamplingAndTimeEntry` | 否 | 胶片条取样时刻与时间输入解析 |
| `testNativePlaybackSeekAndSwitch` | **是**（`primary`） | 真实解码、定位、步进、切换与实际显示尺寸，需设置 `NEXTFRAMEPLAYER_TEST_VIDEO` |
| `CatalogTests` 四项 | 否 | 各自在临时目录里自建合成 SQLite 库与假视频文件，不读真实素材库 |
| `ViewStateTests` 八项 | 否 | 菜单动态标题与状态、侧栏切换和回退、播放列表去重及按序导航、时间轴标记显示偏好持久化及连接生命周期、胶片范围菜单 |
| `VideoWindowLayoutTests` 四项 | 否 | 常见与极端宽高比、面板尺寸、屏幕边界和窗口拖动算法 |
| `testNativeWindowMatchesPresentationWithPanelsAndVideoSwitches` | **是**（`primary`，建议同时生成 `portrait` 和 `rotated`） | 真实 AppKit 窗口与 AVPlayerLayer 显示矩形比较，验证贴合影片、面板开关、局部范围、调整窗口、播放沉浸隐藏上下栏时尺寸稳定、暂停恢复和换片 |
| `FilmstripTests` 七项 | 六项需要合成夹具，时间轴映射测试无需夹具 | 缓存重排与换片隔离、旧范围解码取消、实际缩略图点击、播放中悬停独立取帧、真实 VFR PTS、120s 短场景局部寻帧及长 GOP/4K 缓存实测 |
| `TimelineInteractionTests` 六项 | 一项需要合成夹具 | 双向自然滚动、按范围调整灵敏度、Option 微调、主轴锁定、限制惯性、触边共享时间轴与真实 seek |
| `SubtitleTests` 三项 | 一项需要 `subtitles` 与 `primary` 夹具 | SRT/VTT/ASS 文本、UTF-16、重叠 cue、内嵌轨选择和关闭、外置载入与同名自动匹配、字幕同步和播放中旋转不重建媒体 |
| `FrameCaptureTests` 五项 | 三项需要真实视频夹具 | 原分辨率 PNG、精确黄色帧、播放连续性、旋转像素顺序、取消及空状态 |
| `PlaybackPositionTests` 两项 | 一项需要 `primary` | 跨实例恢复、换片、未确认拖动不覆盖、从头播放、关闭记忆及文件变更隔离 |
| `AudioTrackTests` 两项 | `audio` 与 `primary` | 双音轨的真实选中项、播放状态与定位保持、换片隔离、外部 AVPlayer 播放控制同步 |
| `PictureInPictureTests` 两项 | 一项需要 `primary` | 原生画中画可用状态、旋转与关闭；系统浮窗实际交互需桌面实测 |

不设环境变量跑 `swift test` 会跳过原生媒体集成用例。原生窗口用例需要 macOS 显示服务，并自动查找与 `primary` 同目录的两个竖屏夹具；也可分别用 `NEXTFRAMEPLAYER_TEST_PORTRAIT`、`NEXTFRAMEPLAYER_TEST_ROTATED` 指定文件。若两者都缺少，用例仅覆盖横屏。完整验收执行快速开始的四条夹具生成命令，设置列出的全部媒体环境变量运行测试。

## 四、兼容矩阵

```sh
bash Scripts/check-compatibility.sh                    # 默认读 .build/qa-fixtures
bash Scripts/check-compatibility.sh --fixtures DIR     # 指定别的夹具目录
bash Scripts/check-compatibility.sh --out report.md    # 指定报告路径
```

脚本在单个 Swift 进程内用 AVFoundation 逐个实测，输出 Markdown 表格并写入 `.build/qa-results/compatibility-<UTC时间>.md`；全部通过时退出码为 0，可直接用于交付前的闸门。

各列含义与口径：

| 列 | 含义 | 判定 |
| --- | --- | --- |
| 帧间隔 / 变帧率 | 解封装后按显示时间排序取相邻差值 | 最大与最小相差超过 5ms 判为变帧率 |
| 定位误差 | `AVPlayer` 零容差定位到 1.0s / 3.5s / 4.5s 后的实际偏差，取最大 | 超过 40ms 不通过，与用例里的 0.04s 断言一致 |
| 定位耗时 | 从发起到成功读取目标时刻解码像素缓冲区的耗时，取最大 | 耗时数值用于观察；定位回调失败或解码等待超时均判失败 |
| 逐帧 | `AVPlayerItem.canStepForward` | 仅供参考，逐帧精度另需人工核对 |
| 缩略图 | `AVAssetImageGenerator` 零容差取中点帧 | 取不到帧或时间偏差超过 40ms 不通过 |

两个实现要点，改动脚本时不要退回：

- 定位必须用 `seek` 的 **completion 回调版本**。`AVPlayer` 还有一个同名但"发出即返回"的非异步重载，误用会测出接近 0ms 的耗时和滞后一帧的 `currentTime()`。
- 必须给 item 挂 `AVPlayerItemVideoOutput`。没有输出端时播放器不请求解码，测不到长 GOP 素材的真实等待。

如在受限开发沙盒内执行，AVFoundation 可能无法访问系统媒体解码服务。应在正常的本机终端复跑并保留实际结果。

## 五、Build 9 实测基线（2026-12-25 08:50–08:55 CST）

macOS 27.3 · arm64 · Swift 6.4.2，检查成功定位回调和实际像素缓冲区后，夹具 7 个，0 个未通过：

| 文件 | 编码 | 分辨率 | 帧率 | 帧间隔 | 变帧率 | 定位误差 | 定位耗时 | 逐帧 | 缩略图 |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| `h264-640x360-30fps-12s.mp4` | avc1 | 640×360 | 30.00 | 33–33 ms | 否 | 0.0 ms | 7.2 ms | 支持 | 67.2 ms |
| `h264-longgop-1280x720-30fps-20s.mp4` | avc1 | 1280×720 | 30.00 | 33–33 ms | 否 | 0.0 ms | 16.8 ms | 支持 | 19.5 ms |
| `h264-portrait-360x640-8s.mp4` | avc1 | 360×640 | 30.00 | 33–33 ms | 否 | 0.0 ms | 15.4 ms | 支持 | 34.8 ms |
| `h264-rotation90-640x360-8s.mp4` | avc1 | 360×640 | 30.00 | 33–33 ms | 否 | 0.0 ms | 16.2 ms | 支持 | 49.9 ms |
| `h264-uhd-3840x2160-30fps-4s.mp4` | avc1 | 3840×2160 | 30.00 | 33–33 ms | 否 | 0.0 ms | 31.9 ms | 支持 | 59.8 ms |
| `h264-vfr-640x360-8s.mp4` | avc1 | 640×360 | 29.88 | 33–67 ms | 是 | 0.0 ms | 16.2 ms | 支持 | 47.5 ms |
| `hevc-1280x720-30fps-8s.mp4` | hvc1 | 1280×720 | 30.00 | 33–33 ms | 否 | 0.0 ms | 6.2 ms | 支持 | 19.6 ms |

本轮带全部夹具的 `swift test` 结果为 **26 项执行 / 26 项通过 / 0 跳过**。原生窗口用例实测横屏视频画面 1080×607.5pt，窗口视频区域 1080×608pt；切换局部范围时尺寸保持一致，横屏手动缩至 920×518pt。竖屏及 90° 旋转视频画面均为 477×848pt，窗口视频区域为 477×848pt。所有差异均在 1pt 内。

120 秒夹具的 [37,47] 秒局部轴中 16 张缩略图包含 2 张黄色场景，实际点击采样时刻 42.3s，播放确认 42.3s，并由零容差读回验证黄色画面。原生 VFR 缩略图时刻与实际帧 PTS 距离小于 1ms。独立悬停预览未产生新的定位提交且播放继续进行。

| 局部胶片性能探针 | 首张 | 16 张全部 | 相同范围缓存复用 |
| --- | ---: | ---: | ---: |
| 20s 长 GOP 的 10s 局部范围 | 80–169ms | 984–1307ms | 0.2–0.6ms |
| 4K 4s 全画幅 | 158–182ms | 1132–1223ms | 0.2ms |

以上为三次本机 Debug 测试进程观察值。首张及缓存复用达到设计目标，冷抽帧的完成时间有波动，部分轮次略超过 1200ms。Build 9 的全片采样容差上界由 0.5s 收紧到 0.15s，局部窗按格宽的四分之一且不超过 0.15s，点击缩略图始终提交该图的实际采样时间。

2026-12-25 的独立 Release 复测通过 `swift test -c release --disable-sandbox --filter FilmstripTests.testNativeLocalFilmstripCacheHitOnLongGOPAnd4K` 运行三轮：

| 局部胶片 Release 观察 | 首张 | 16 张全部 | 同范围复用 |
| --- | ---: | ---: | ---: |
| 20s 长 GOP 的 10s 局部范围 | 431.5–475.0ms | 2008.6–2218.9ms | 0.1ms |
| H.264 4K 4s | 182.7–238.1ms | 1922.3–2235.7ms | 0.1–0.3ms |

下一轮性能验收目标为首张 ≤300ms、1080p 完整 16 张 ≤1.2s、4K 完整 16 张 ≤1.8s，同时保证播放和悬停的响应。此处 Release 冷抽帧多次超过目标；需要评估有上限的并发生成，完整画面确认精度和局部采样密度继续保留。

这些数字来自 Apple Silicon 与合成素材，只说明"格式能被正确解码与定位"，不代表真实码率、慢盘、Intel 实机或长时间连续浏览的表现。

### Build 10 并发取帧对照

在同一次 Release XCTest 进程中交错执行单、双生成器，各素材每组运行三次并使用新胶片缓存。长 GOP 16 张中位数 673.0→528.8ms，4K 1019.5→571.7ms，全部 12 轮完成。两种设置的实际采样时间偏差上界分别保持 29.2ms 和 25.0ms；缓存复用 0.0–0.1ms。系统媒体缓存未强制清空。点击黄色场景仍确认在 42.3s，独立悬停和换片通过回归。

Build 10 集成 Debug 测试带齐夹具 **33/33 通过、0 跳过**，兼容矩阵 7/7 通过、定位误差均 0.0ms。原生窗口测试在 920×518pt 视频区域验证播放沉浸、3s 隐藏标题和控制栏、外框不变以及暂停恢复。

Build 11 窗口与全屏 GUI 需检查播放开始后不到 1s 完成收栏，暂停时从底部恢复控件，窗口始终贴合视频且外框保持稳定。活动恢复上下栏，闲置再次收起，标题余留代理图标须消失。视频区拖动窗口、胶片/进度拖动定位及侧栏交互须互不干扰，倍速一次点击直接呈现全部选项。体感评估应记录真实设备自然滚动开关、惯性、斜向手势、鼠标单格、Option 及 10/30 秒档位差异。

Build 12 取消底栏的预览范围独立行，保留原生视图菜单。实测检查原行区域已可用于视频与拖窗，标题栏与底栏半透明遮罩 alpha 分别为 0.56、0.64；播放开始、再次闲置和鼠标退出后的自动隐藏都使用 650ms 等待与 180ms 滑动动画，暂停及操作进行中控件可用。

统一侧栏分别检查播放列表和标记同时显示、单独显隐和只读标记查询。旋转从「视频」菜单执行左转/右转/恢复时，检查横竖显示比例以及当前媒体和已确认时间未产生额外 seek；字幕按钮及字幕菜单验证嵌入轨、SRT/VTT/ASS 文本外置文件、精确同名加载、关闭和延迟调整。完整 ASS 特效与实际字幕显示样式另作实机目视验收。

### 构建可复现性

在基线提交上复跑同样结论：8 项测试全过（`testNativePlaybackSeekAndSwitch` 0.382s），矩阵 5/5 通过。

产物也可逐字节复现，比对方法：

```sh
mkdir -p /tmp/verify/NextFramePlayer
git archive HEAD | tar -x -C /tmp/verify/NextFramePlayer
cd /tmp/verify/NextFramePlayer && bash Scripts/build-app.sh arm64
shasum -a 256 dist/arm64/NextFramePlayer.app/Contents/MacOS/NextFramePlayer
```

2026-12-24 的 Build 3（可执行文件 SHA-256 `de1f4795aef5ee768b1d03be57cc5e49aa98a81ba2c1bd1fc57711b10d609d2a`）由提交 `3565e65` 逐字节复现，包内资源完全一致。

**注意**：SwiftPM 用包目录名派生资源包标识符，所以解包目录必须叫 `NextFramePlayer`。在 `NextFramePlayer-main`、`nfp-head` 之类改名的目录里构建，行为一致但二进制哈希会不同。引用 SHA-256 时应同时记录**提交号与构建目录名**，否则会被误判成源码变更。

## 六、口径约定

- 引用测试结果时写清三件事：**是否带夹具**、**主机与架构**、**测试日期**。
- 兼容性结论以矩阵报告为准，不以单次人工试玩为准；人工试玩补充矩阵测不到的观感与手感。
- 出现"跳过"必须写明原因和补齐方式，不把跳过计入通过。

## 七、已知边界与待验项

| 项 | 状态 |
| --- | --- |
| HEVC / VFR / 4K / 长 GOP / 竖屏 / 旋转视频解码与定位 | 已在 Apple Silicon 上实测，见上表 |
| Intel 实机 | 未验，矩阵脚本可直接在 Intel 上复跑 |
| 慢盘（网络卷、外置机械盘） | 未验，需真实介质 |
| 10bit / HDR / 杜比视界 | 未覆盖，夹具目前均为 8bit SDR |
| VFR 素材的逐帧精度 | 只能确认"支持逐帧"，步进是否落在真实帧边界需人工核对 |
| 长时间连续浏览的稳定性与能耗 | 未建立基准 |
| 实体触控板惯性、自然滚动设置、实体鼠标手感 | 属人工验收，结论留在工作区维护记录的立项与原型验收报告 |

## 八、维护夹具

新增一个夹具需要同步改 `Scripts/make-fixtures.sh` 三处：`fixture_order`、`fixture_file()`、`fixture_note()`，再在 `generate()` 里加一个分支，最后到本文第二节表格补一行。

只新增夹具、不改脚本逻辑时，矩阵脚本无需改动——它按目录扫描 `mp4/mov/m4v`。

素材纪律：

- 只用合成素材。真实用户素材、含人像或隐私的录屏不得进入夹具或测试。
- 夹具与报告都在 `.build/` 下，已被 `.gitignore` 忽略，不要移入版本库或 `dist/`。
- 需要对外发布兼容性结论时，按工作区规则摘成摘要，只保留版本、测试范围与结论。
