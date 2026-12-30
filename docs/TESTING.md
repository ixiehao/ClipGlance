# NextFramePlayer 测试与兼容矩阵

本文说明本项目**本地 QA 夹具**怎么生成、测试怎么跑、兼容矩阵怎么测和怎么看。它只覆盖本地验证，不涉及打包、签名与发布流程（那些见[开发文档](README.md)和项目 README）。

- 夹具全部由 FFmpeg 合成，除双音轨夹具的测试音外均为无声，无人像、无用户素材，可随时重建。
- 夹具与实测报告都落在 `.build/` 下，不进入版本库。
- 本机验证基线：macOS 27.3 · arm64 · Apple Swift 6.4.2。其他系统与架构见[已知边界](#七已知边界与待验项)。
- [开发文档](README.md)「验证」一节统一使用本页的夹具和验证命令。

## 一、快速开始

在能够访问 AVFoundation 解码及 AppKit 显示的 macOS 会话中，使用以下命令运行全量媒体 QA。

```sh
python3 -B Scripts/verify.py qa
```

它复用下方六组夹具生成命令、Swift 测试、兼容矩阵和 A–B 探针，自动指定合成夹具路径。每次运行在 `.build/qa-results/verify-qa-*/` 保留独立日志、`summary.json`、兼容矩阵及探针明细。缺少夹具时阻止媒体测试。测试跳过、探针覆盖不完整或任一命令失败均返回非零。报告中的 `blocked` 表示前置步骤未完成。

官网或 Kit 维护工具也有独立的本地检查入口。

```sh
python3 -B Scripts/verify.py checks
```

这个入口运行官网校验、Kit 升级与更新提醒脚本测试、维护入口自身的回归测试，以及暂存区和工作树的 `git diff --check`。Kit 登记发行与本机版本锁状态同时打印，并以 `informational` 记录。实际宿主业务验收、公开发行回读、真实 App 操作和安装包验证仍使用对应的原有入口。每次运行的日志和摘要保存在 `.build/qa-results/verify-checks-*/`。

各阶段的独立命令保留在下方，便于定向复测和诊断。

```sh
# 1. 生成夹具（首次或需要重建时）
bash Scripts/make-fixtures.sh
bash Scripts/make-fixtures.sh quality
bash Scripts/make-fixtures.sh --out .build/seek-fixtures flash
bash Scripts/make-fixtures.sh --out .build/subtitle-fixtures subtitles
bash Scripts/make-audio-fixture.sh
bash Scripts/make-build14-fixtures.sh

# 2. 跑测试：带上真实解码用例
NEXTFRAMEPLAYER_TEST_VIDEO="$PWD/.build/qa-fixtures/h264-640x360-30fps-12s.mp4" \
NEXTFRAMEPLAYER_TEST_FLASH_VIDEO="$PWD/.build/seek-fixtures/h264-flash-320x180-120s.mp4" \
NEXTFRAMEPLAYER_TEST_SUBTITLE_VIDEO="$PWD/.build/subtitle-fixtures/h264-subtitles-640x360-30fps-12s.mp4" \
NEXTFRAMEPLAYER_TEST_AUDIO_VIDEO="$PWD/.build/qa-fixtures/h264-audio-tracks-640x360-30fps-12s.mp4" \
    swift test --disable-sandbox

# 3. 兼容矩阵实测
bash Scripts/check-compatibility.sh

# 4. A–B 区间循环真实媒体探针（约 45 秒，写入 .build/range-loop-probe.log）
bash Scripts/probe-range-loop.sh
```

全量媒体 QA 默认使用本节开头的 `verify.py qa`，逐项命令用于定向复测和诊断。只生成主夹具时，缺少其他素材的原生用例会跳过。

前置依赖：

| 依赖 | 用途 | 缺失时 |
| --- | --- | --- |
| Xcode / Swift 工具链 | 编译与测试 | 无法构建 |
| FFmpeg（`brew install ffmpeg`，需支持 `-display_rotation`） | 生成夹具 | 只影响夹具生成，不影响已有夹具的测试 |
| bash | 夹具与探针脚本 | macOS 自带 3.2 即可，脚本未使用 bash 4 语法 |
| Python 3.10+ | 一键维护入口与工具回归 | 可继续使用独立的 shell 命令 |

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
| `quality`（单独生成） | `h264-filmstrip-quality-320x180-6s.mp4` | H.264 / 320×180 / 30fps / 6s | 各秒中心为黑帧，验证胶片补选清晰帧及采样时刻边界 |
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
| `TimeEntryFocusTests` | 否 | 中文时间格式、即时点击和回车、组合输入保护、弹窗重开与全选、辅助功能事件早到和取消 |
| `testHorizontalWheelMatchesTimelineDirectionAndPreservesVertical` | 否 | 滚轮方向与 Option 细调系数 |
| `testFilmstripSamplingAndTimeEntry` | 否 | 胶片条取样时刻与时间输入解析 |
| `testNativePlaybackSeekAndSwitch` | **是**（`primary`） | 真实解码、定位、步进、切换与实际显示尺寸，需设置 `NEXTFRAMEPLAYER_TEST_VIDEO` |
| `CatalogTests` 四项 | 否 | 各自在临时目录里自建合成 SQLite 库与假视频文件，不读真实素材库 |
| `ViewStateTests` 八项 | 否 | 菜单动态标题与状态、侧栏切换和回退、播放列表去重及按序导航、时间轴标记显示偏好持久化及连接生命周期、胶片范围菜单 |
| `VideoWindowLayoutTests` 七项 | 否 | 常见与极端宽高比、面板尺寸、屏幕边界和窗口拖动算法；置顶层级在全屏/画中画/切换中让位；实际大小、50% 与适合屏幕在 1×/2× backingScale、4K 夹取和竖屏下的边长 |
| `testNativeWindowMatchesPresentationWithPanelsAndVideoSwitches` | **是**（`primary`，建议同时生成 `portrait` 和 `rotated`） | 真实 AppKit 窗口与 AVPlayerLayer 显示矩形比较，验证贴合影片、面板开关、局部范围、调整窗口、小窗口仅进度条与扩大恢复偏好、播放沉浸隐藏上下栏时尺寸稳定、暂停恢复和换片 |
| `FilmstripTests` | 原生媒体用例需要合成夹具 | 缓存重排与换片隔离、旧范围解码取消、连续指针定位、播放中悬停独立取帧、真实 VFR PTS、短场景局部寻帧、长 GOP/4K 缓存、代表帧质量评分及黑帧补选、62pt 高度上限与等比例整格铺满、旋转后完整画面边缘、实时缩放旧帧稳定复用和均匀时间区间 |
| `TimelineInteractionTests` 八项 | 一项需要合成夹具 | 双向自然滚动、按范围调整灵敏度、Option 微调、主轴锁定、限制惯性、触边共享时间轴与真实 seek；主轴锁定阈值、惯性上限与交付节拍由 `TimelineWheelTuning` 断言 |
| `MemoryReleaseTests` 七项 | 四项需要 `flash` 夹具 | 空缓存无可释放与 `resume` 幂等；空闲回收在全片/10 秒/30 秒三档都完整保留屏幕上每一格且点击目标与帧时间不变；显式 `releaseSamples(outside:)` 仍按传入区间裁剪；挂起取消在途解码、恢复只重载一次且帧序列不变；换片丢弃旧片样品且旧媒体查询为空；空闲判定覆盖播放/定位/拖动/跳时弹窗/音量弹层/菜单跟踪；`PlayerFootprint` 与 `malloc_zone_pressure_relief` 可观测 |
| `SubtitleTests` 三项 | 一项需要 `subtitles` 与 `primary` 夹具 | SRT/VTT/ASS 文本、UTF-16、重叠 cue、内嵌轨选择和关闭、外置载入与同名自动匹配、字幕同步和播放中旋转不重建媒体 |
| `FrameCaptureTests` 五项 | 三项需要真实视频夹具 | 原分辨率 PNG、精确黄色帧、播放连续性、旋转像素顺序、取消及空状态 |
| `PlaybackPositionTests` 两项 | 一项需要 `primary` | 跨实例恢复、换片、未确认拖动不覆盖、从头播放、关闭记忆及文件变更隔离 |
| `AudioTrackTests` 两项 | `audio` 与 `primary` | 双音轨的真实选中项、播放状态与定位保持、换片隔离、外部 AVPlayer 播放控制同步 |
| `PictureInPictureTests` 两项 | 一项需要 `primary` | 原生画中画可用状态、旋转与关闭；系统浮窗实际交互需桌面实测 |
| `PlaybackModeAndRangeTests` 六项 | 一项需要 `primary` | 自然播放完成事件只发一次且手动定位静默；区间校验、画中画抑制与重置及 `forwardPlaybackEndTime`；到达 B 后零容差折返 A；音量 5% 步进取整、夹取与解除静音；区间几何与时间显示标题；时间输入校验 |
| `MediaInfoTests` 三项 | 一项需要 `primary` | FourCC、编码名与宽高比口径（16:9、9:16、1:1、8:5、2.31:1）；真实夹具 640×360 / 12s / 30fps / H.264（avc1）/ 0 音轨；VFR 仅名义帧率、缺失文件报错 |
| `LocalizationTests` 一项 | 否 | 中英 `.strings` 键集合一致、无空值、关键键在英文中 key 与 value 相同且中文已翻译 |
| `Build14AppTests` 十项 | 部分需要 `primary` | 偏好持久化与恢复默认的范围（保留最近列表与胶片设置）、最近打开去重/上限 20/失效原因/保留当前播放、播放列表移除、上下移、拖放、自然排序及手动队列不被目录扫描覆盖、信息面板格式化与加载、换片、清空、关闭 |
| `Build14PlaybackTests` 两项 | **是**（`primary`） | 播放完停止/顺序播放/单片循环/列表循环跨曲目行为与末项处理；菜单命令驱动共享状态（播放与静音标题键位、音量 5%、跳转请求、A/B 命令、首尾定位停在目标帧、五帧步进、信息菜单） |
| `RangeLoopProbeTests` 一项（opt-in） | `flash`、`primary`，可选 `longgop`、`vfr` | 仅 `NEXTFRAMEPLAYER_RANGE_PROBE=1` 时执行，用 `Scripts/probe-range-loop.sh` 运行并统计 A–B 落点误差、越界、漂移与黄色帧命中；未设该变量时用例直接返回并记为通过，不计为跳过 |

不设环境变量跑 `swift test` 会跳过原生媒体集成用例。原生窗口用例需要 macOS 显示服务，并自动查找与 `primary` 同目录的两个竖屏夹具；也可分别用 `NEXTFRAMEPLAYER_TEST_PORTRAIT`、`NEXTFRAMEPLAYER_TEST_ROTATED` 指定文件。若两者都缺少，用例仅覆盖横屏。完整验收执行快速开始的全部夹具生成命令，设置列出的全部媒体环境变量运行测试。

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
| 逐帧 | `AVPlayerItem.canStepForward` | 只检查能力标志。VFR 实际步进另由下文的源帧时间戳测试验证 |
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

### Build 14 实测基线（2026-12-25 15:06–15:11 CST，候选 `79772f0`）

macOS 27.3 · arm64 · Swift 6.4.2，Debug 测试进程，带齐 `primary`、`flash`、`subtitles`、`audio` 四类夹具（同目录含 `longgop`、`vfr` 等 8 个合成视频）：

- `swift test --disable-sandbox`：**75 项执行 / 75 项通过 / 0 跳过**（`VideoLocatorBridge` 4、`NextFramePlayerKit` 42、`NextFramePlayerApp` 29）。Kit 分项：Player 6、Filmstrip 7、FrameCapture 5、TimelineInteraction 6、Subtitle 3、AudioTrack 2、PictureInPicture 2、PlaybackModeAndRange 6、MediaInfo 3、Localization 1、RangeLoopProbe 1（未设探针变量时直接返回）。App 分项：Build14App 10、Build14Playback 2、PlaybackPosition 2、VideoWindowLayout 7、ViewState 8。
- `bash Scripts/check-compatibility.sh`：8 个夹具 **8/8 通过**，定位误差均 0.0 ms，定位耗时 3.6–30.6 ms，零容差缩略图 7.5–38.7 ms，VFR 帧间隔 33–67 ms 被正确识别。同机重复运行时耗时列会有数毫秒波动，判定只看是否通过。

| 文件 | 编码 | 分辨率 | 帧率 | 时长 | 变帧率 | 定位误差 | 定位耗时 | 逐帧 | 缩略图 |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| `h264-640x360-30fps-12s.mp4` | avc1 | 640x360 | 30.00 | 12.00s | 否 | 0.0 ms | 6.9 ms | 支持 | 21.7 ms |
| `h264-audio-tracks-640x360-30fps-12s.mp4` | avc1 | 640x360 | 30.00 | 12.00s | 否 | 0.0 ms | 12.1 ms | 支持 | 38.7 ms |
| `h264-longgop-1280x720-30fps-20s.mp4` | avc1 | 1280x720 | 30.00 | 20.00s | 否 | 0.0 ms | 15.9 ms | 支持 | 8.7 ms |
| `h264-portrait-360x640-8s.mp4` | avc1 | 360x640 | 30.00 | 8.00s | 否 | 0.0 ms | 10.5 ms | 支持 | 28.0 ms |
| `h264-rotation90-640x360-8s.mp4` | avc1 | 360x640 | 30.00 | 8.00s | 否 | 0.0 ms | 11.9 ms | 支持 | 29.4 ms |
| `h264-uhd-3840x2160-30fps-4s.mp4` | avc1 | 3840x2160 | 30.00 | 4.00s | 否 | 0.0 ms | 30.6 ms | 支持 | 22.5 ms |
| `h264-vfr-640x360-8s.mp4` | avc1 | 640x360 | 29.88 | 8.03s | 是 | 0.0 ms | 11.1 ms | 支持 | 25.7 ms |
| `hevc-1280x720-30fps-8s.mp4` | hvc1 | 1280x720 | 30.00 | 8.00s | 否 | 0.0 ms | 3.6 ms | 支持 | 7.5 ms |

#### A–B 区间循环真实媒体探针

`bash Scripts/probe-range-loop.sh` 以 `NEXTFRAMEPLAYER_RANGE_PROBE=1` 运行 `RangeLoopProbeTests`，约 45 秒，输出同时写入 `.build/range-loop-probe.log`。每轮到达 B 后由区间循环逻辑执行零容差 seek 回 A，样本记录折返触发时刻与回 A 后的确认时刻；`flash` 场景再用零容差 `AVAssetImageGenerator` 在每次落点时刻解码帧中点像素核对黄色。

| 场景 | 倍速 | 轮数 | 区间窗 | 帧时长 | 最大落点误差 | 平均落点误差 | 漂移 | 最大越过 B | 平均越过 B | 落点黄色帧 |
| --- | --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| `flash` 42.2–43.2s | 0.5× | 6 | 1000 ms | 33.33 ms | 0.000 ms | 0.000 ms | 0.000 ms | 0.000 ms | 0.000 ms | 6/6 |
| `flash` 42.2–43.2s | 1× | 10 | 1000 ms | 33.33 ms | 0.000 ms | 0.000 ms | 0.000 ms | 0.000 ms | 0.000 ms | 10/10 |
| `flash` 42.2–43.2s | 2× | 10 | 1000 ms | 33.33 ms | 0.000 ms | 0.000 ms | 0.000 ms | 0.000 ms | 0.000 ms | 10/10 |
| `longgop` 4.2–4.8s | 1× | 10 | 600 ms | 33.33 ms | 0.000 ms | 0.000 ms | 0.000 ms | 0.000 ms | 0.000 ms | 未核对 |
| `longgop` 4.2–5.2s | 2× | 10 | 1000 ms | 33.33 ms | 0.000 ms | 0.000 ms | 0.000 ms | 0.000 ms | 0.000 ms | 未核对 |
| `vfr` 2.2–2.8s | 1× | 10 | 600 ms | 33.47 ms | 0.000 ms | 0.000 ms | 0.000 ms | 0.000 ms | 0.000 ms | 未核对 |

判据（`RangeLoopProbeTests` 内断言，任一不满足即失败）：落点误差绝对值 ≤ **40 ms**（沿用兼容矩阵与 Build 13 的零容差 seek 预算）；越过 B 的时长 ≤ **1.5 × 帧时长 + 25 ms**（30 fps 下约 75 ms）；`flash` 每轮落点必须解码到黄色起点帧。6 个场景 56 轮全部通过，漂移 0 ms，因此 A–B 区间循环随 Build 14 交付。脚本退出码即测试结果：探针断言失败、编译失败或未实际执行探针用例时返回非零。

口径限制：落点误差与越过 B 取自 `AVPlayer.currentTime()` 在零容差 seek 完成回调与 B 边界回调时的读数，属播放器自报位置；`forwardPlaybackEndTime` 使播放停在 B 时刻，因此越过 B 为 0 反映的是原生终点约束生效。`flash` 场景的黄色帧核对提供了图像侧证据：每次落点时刻确为黄色段起点。

#### 双架构打包与体积对照

`Packaging/Info.plist` 的 `CFBundleVersion` 为 14，`CFBundleShortVersionString` 保持 0.1.0。`Scripts/build-app.sh arm64` 与 `x86_64` 均在 Release 下构建完成，`codesign --verify --deep --strict` 通过（ad-hoc 签名），解包回读 `CFBundleVersion` 为 14、`Resources` 含 `AppIcon.icns`、`NextFramePlayer_NextFramePlayerKit.bundle`、`MediaPlayback-MIT.txt`。

| 项目 | Build 13 | Build 14 | 变化 |
| --- | ---: | ---: | ---: |
| arm64 可执行文件 | 3,544,432 B | 4,241,536 B | +697,104 B（+19.7%） |
| x86_64 可执行文件 | 3,560,464 B | 4,281,184 B | +720,720 B（+20.2%） |
| Apple Silicon 试用 ZIP | 821,496 B（802.2 KiB） | 974,190 B（951.4 KiB） | +152,694 B（+18.6%） |
| Intel 试用 ZIP | 873,183 B（852.7 KiB） | 1,042,577 B（1018.1 KiB） | +169,394 B（+19.4%） |

体积增长来自 Build 14 新增的设置面板、视频信息面板、最近打开与播放列表管理、区间循环与 77 个本地化键，仍无外部依赖。以上为修复独立验收发现的问题后的重新打包数值（候选提交 `79772f0`）。`open -g -na dist/arm64/NextFramePlayer-Build14.app` 冒烟启动后进程存活；未做桌面交互，交互项由独立验收与实机测试覆盖。

### Build 14 修订候选实测基线（2026-12-25 16:02–16:10 CST，tag `v0.1.0-build14-r2`）

macOS 27.3 · arm64 · Swift 6.4.2，Debug 测试进程。除 `primary`、`flash`、`subtitles`、`audio` 四类夹具外，另用 `Scripts/make-build14-fixtures.sh` 生成歌单、同名文件、损坏文件与 A–B 长 GOP 夹具。

- `swift test --disable-sandbox`：**86 项执行 / 86 项通过 / 0 跳过**（`VideoLocatorBridge` 4、`NextFramePlayerKit` 46、`NextFramePlayerApp` 36）。新增 11 项直接来自独立验收的复现用例。Kit 侧 `Build14RevisionRangeTests` 4 项：重复片尾通知只发一次完成事件、画中画抑制不能被开关或改 A/B 绕过、抑制期间外部定位到区间外退出后不恢复、CFR/VFR × 0.5/1/2× 真实画面输出。App 侧 `Build14RevisionTests` 7 项：片尾竞态下较新用户定位优先、真实 `NSWindow.level` 跟随置顶、手动尾帧与队列/失败下一项、单片循环复用已载入项、同名最近打开位置互不影响、信息面板跟随旋转的显示尺寸、语言切换后菜单与控件名称。
- `bash Scripts/probe-range-loop.sh`：6 场景 56 轮全部通过，落点误差、漂移与越过 B 均为 0 ms，`flash` 落点黄色帧 6/6、10/10、10/10，单次运行约 45 秒。
- `bash Scripts/check-compatibility.sh`：8 个夹具 **8/8 通过**，定位误差 0.0 ms，定位耗时 3.8–27.5 ms，零容差缩略图 6.9–36.1 ms。

| 文件 | 编码 | 分辨率 | 帧率 | 时长 | 变帧率 | 定位误差 | 定位耗时 | 逐帧 | 缩略图 |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| `h264-640x360-30fps-12s.mp4` | avc1 | 640x360 | 30.00 | 12.00s | 否 | 0.0 ms | 4.7 ms | 支持 | 25.1 ms |
| `h264-audio-tracks-640x360-30fps-12s.mp4` | avc1 | 640x360 | 30.00 | 12.00s | 否 | 0.0 ms | 12.9 ms | 支持 | 36.1 ms |
| `h264-longgop-1280x720-30fps-20s.mp4` | avc1 | 1280x720 | 30.00 | 20.00s | 否 | 0.0 ms | 14.2 ms | 支持 | 6.9 ms |
| `h264-portrait-360x640-8s.mp4` | avc1 | 360x640 | 30.00 | 8.00s | 否 | 0.0 ms | 11.0 ms | 支持 | 26.7 ms |
| `h264-rotation90-640x360-8s.mp4` | avc1 | 360x640 | 30.00 | 8.00s | 否 | 0.0 ms | 12.1 ms | 支持 | 28.4 ms |
| `h264-uhd-3840x2160-30fps-4s.mp4` | avc1 | 3840x2160 | 30.00 | 4.00s | 否 | 0.0 ms | 27.5 ms | 支持 | 22.3 ms |
| `h264-vfr-640x360-8s.mp4` | avc1 | 640x360 | 29.88 | 8.03s | 是 | 0.0 ms | 11.8 ms | 支持 | 25.7 ms |
| `hevc-1280x720-30fps-8s.mp4` | hvc1 | 1280x720 | 30.00 | 8.00s | 否 | 0.0 ms | 3.8 ms | 支持 | 10.3 ms |

#### 第二组夹具

`bash Scripts/make-build14-fixtures.sh` 在 `.build/build14-fixtures` 生成（约 2 秒）：`playlist/01-red.mp4`（3s，2–3s 品红尾）、`playlist/02-green.mp4`（4s，3–4s 黄尾）、`playlist/10-blue.mp4`（5s，4–5s 青尾）、`same-name-a/Same Clip.mp4` 与 `same-name-b/Same Clip.mp4`（同名不同内容）、`faults/Unplayable.mp4`（非法容器）、`ab/ab-cfr-longgop.mp4`（12s，单条 10s GOP，0–2s 红 / 2–5s 绿 / 5s 后蓝）、`ab/ab-vfr-longgop.mp4`（同色序，每 4 帧插入 1/30s，实长 14.97s）。`faults/Missing.mp4` 故意不生成。

回归测试按 `.build/build14-fixtures` → `NFP14_EXTRA_FIXTURES` → `NEXTFRAMEPLAYER_TEST_EXTRA_FIXTURES` 的顺序查找夹具根目录；三者都没有时相关用例跳过，并在跳过消息中提示运行该脚本，不把跳过计入通过。

#### 双架构重新打包（r2）

`Packaging/Info.plist` 仍为 `CFBundleVersion` 14、`CFBundleShortVersionString` 0.1.0，既有 tag `v0.1.0-build14` 与 `试用包归档/0.1.0-build14/` 保持原样，本次归档到 `试用包归档/0.1.0-build14-r2/`。两个架构均在 Release 下重新构建，`codesign --verify --deep --strict` 通过（ad-hoc），解包回读 `CFBundleVersion` 为 14、资源含 `AppIcon.icns`、`NextFramePlayer_NextFramePlayerKit.bundle`（`Tabler` 目录 28 个文件：27 个 SVG 与 `LICENSE.txt`；`en.lproj` 与 `zh-Hans.lproj` 各 219 键）、`MediaPlayback-MIT.txt`。

| 项目 | Build 14（`79772f0`） | 修订候选 r2 | 变化 |
| --- | ---: | ---: | ---: |
| arm64 可执行文件 | 4,241,536 B | 4,325,312 B | +83,776 B（+2.0%） |
| x86_64 可执行文件 | 4,281,184 B | 4,357,280 B | +76,096 B（+1.8%） |
| Apple Silicon 试用 ZIP | 974,190 B | 986,009 B | +11,819 B（+1.2%） |
| Intel 试用 ZIP | 1,042,577 B | 1,053,703 B | +11,126 B（+1.1%） |

SHA-256：

```
e743c6ff7144e0d46d3df3f33c065b3fe1251cc8d14efe717201433123bab8a6  NextFramePlayer-0.1.0-build14-r2-Mac-AppleSilicon-Preview.zip
770df370653d8705babcac6871d905b18de002612f26773d4836c75585d72b7c  NextFramePlayer-0.1.0-build14-r2-Mac-Intel-Preview.zip
```

体积增长来自片尾代次校验、旋转显示尺寸与语言环境注入三处小改动，无新增依赖、无新增本地化键。

### Build 14 修订候选 r3 实测基线（2026-12-25 16:44–16:51 CST，tag `v0.1.0-build14-r3`）

修复 r2 在系统画中画共用的原生外部播放控制路径上的回归：外部 `player.play()` 起播不触发片尾策略、外部新定位后旧完成事件仍有效。会话把外部传输并入同一 transport 生命周期：外部真实起播建立新的运行身份并武装一次性完成事件，外部原生 seek 或明确暂停使旧事件失效，自然结尾产生的时间跳转被识别为片尾而非用户定位。原 5 组修复与 r2 全部回归保持通过。

- `swift test --disable-sandbox`：**93 项执行 / 93 项通过 / 0 跳过**（`VideoLocatorBridge` 4、`NextFramePlayerKit` 46、`NextFramePlayerApp` 43）。新增 App 侧 `Build14R2ExternalTransportTests` 7 项：外部起播自然片尾发布一次完成并顺序切到下一部、自然片尾后外部原生 seek 使旧事件失效、外部暂停再继续只发布一次完成、外部传输起停不丢失已武装事件、播放中外部定位后仍为继续播放发布一次完成、外部起播的单片循环回到开头、外部起播的列表循环从末项回到首项。
- 独立复验原探针：将复验方 `IndependentBuild14R2ExternalEOFTests` 原文临时拷入测试目标运行 **2/2 通过**（`R2_EXTERNAL_START_EOF|nativeEnds=1|publishedCompletions=1|url=02-green.mp4|playing=true`、`R2_EXTERNAL_SEEK_AFTER_EOF|validOldCompletion=false|publishedCompletion=false|confirmed=1.0`），运行后已从源码树移除。
- `bash Scripts/probe-range-loop.sh`：6 场景 56 轮全部通过，落点误差与漂移均为 0.000 ms，最大越过 B 0.110 ms（flash-0.5x，平均 0.018 ms），`flash` 落点黄色帧 6/6、10/10、10/10（共 26/26）。
- `bash Scripts/check-compatibility.sh`：8 个夹具 **8/8 通过**，定位误差 0.0 ms，定位耗时 3.7–38.0 ms，零容差缩略图 6.1–37.3 ms。

#### 双架构重新打包（r3）

`Packaging/Info.plist` 仍为 `CFBundleVersion` 14、`CFBundleShortVersionString` 0.1.0，旧 tag `v0.1.0-build14`、`v0.1.0-build14-r2` 与 `试用包归档/0.1.0-build14/`、`试用包归档/0.1.0-build14-r2/` 保持原样，本次归档到 `试用包归档/0.1.0-build14-r3/`。两个架构均在 Release 下重新构建，`codesign --verify --deep --strict` 通过（ad-hoc），解包回读 `CFBundleVersion` 为 14、资源含 `AppIcon.icns`、`NextFramePlayer_NextFramePlayerKit.bundle`（`Tabler` 目录 28 个文件：27 个 SVG 与 `LICENSE.txt`；`en.lproj` 与 `zh-Hans.lproj` 各 219 键）、`MediaPlayback-MIT.txt`。

| 项目 | 修订候选 r2 | 修订候选 r3 | 变化 |
| --- | ---: | ---: | ---: |
| arm64 可执行文件 | 4,325,312 B | 4,327,280 B | +1,968 B（+0.05%） |
| x86_64 可执行文件 | 4,357,280 B | 4,359,264 B | +1,984 B（+0.05%） |
| Apple Silicon 试用 ZIP | 986,009 B | 987,869 B | +1,860 B（+0.19%） |
| Intel 试用 ZIP | 1,053,703 B | 1,055,217 B | +1,514 B（+0.14%） |

SHA-256：

```
a2134b810adff7587d70bfaa4338881e3add8ad523a373981a2e785bb9854cbe  NextFramePlayer-0.1.0-build14-r3-Mac-AppleSilicon-Preview.zip
9db6fdce984836fd5d0b08105c2e20a8e5a1e54e9556a902be49f43115695b3c  NextFramePlayer-0.1.0-build14-r3-Mac-Intel-Preview.zip
```

体积增长来自外部传输生命周期判定与 7 项回归测试，无新增依赖、无新增本地化键。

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

### Build 14-r4 全屏退出入口

新增 `testFullscreenExitButtonExcludesOnlyItsVisibleHitRegion`，使用实际原生窗口及视频夹具验证全屏呈现时标题栏退出按钮的原生输入排除区域、被动标题、播放自动隐藏、暂停唤醒和普通窗口移除。系统原生全屏进入和点击退出、真实 AX 名称与点击目标、缩放及播放连续性由独立实包验收补充。r4 延续 r3 的外部传输修复、原有胶片预览及沉浸隐藏时序，新增一项窗口回归，完整用例集合为 94 项（Bridge 4、Kit 46、App 44）。版本号仍为 0.1.0 / Build 14，独立 `-r4` 候选与归档区分。

### Build 14-r5 关于窗口

应用菜单首组保留「关于 NextFramePlayer」，复制版本移动到关于窗口。新增 `AboutTests` 三项，验证读取版本与独立构建号时缺失或重复的边界、命名独立剪贴板复制、菜单首组与语言切换即时更新。完整用例集合 97 项（Bridge 4、Kit 46、App 47）。双语各 225 个键，许可证详情读取现有包内原始许可文件。真实关于窗口布局、正式图标、版本、深浅色、键盘操作和许可正文另由实包验收补充。版本沿用 0.1.0 / Build 14，使用 `-r5` 归档区分本地试用候选。

### Build 14-r6 历史记录隐私

新增 `HistoryPrivacyTests` 四项，覆盖关闭偏好启动时清除旧记录和损坏数据、正在播放关闭后的两个持久化键缺失、自动保存周期/seek/暂停/自然切片/手动切片/退出及重建模型均不回写、禁用再开启时尚未完成的旧续播不恢复、清除和重新开启后的新文件记录、最近菜单立即清除及续播菜单禁用。完整用例集合 101 项（Bridge 4、Kit 46、App 51），中英各 230 个本地化键。实包隔离偏好、设置布局及重启场景由独立 QA 补证。版本沿用 0.1.0 / Build 14，使用 `-r6` 归档区分本地候选。

### Build 14-r7 默认隐私与宿主集成

历史记录默认关闭，保留显式开启的已有偏好，无明确开启的旧数据在初次启动时清理。历史测试主动开启后验证已获同意行为；新增真实媒体的默认关闭、旧数据清理和重新开启跨实例用例。Kit 自带供应商 target 使用独立名称 `NextFrameMediaPlayback`，供应商源码保持原样，以避免宿主同名模块冲突；宿主指定界面语言与全局偏好独立，新增语言解析回归。原生帮助菜单与离线快捷键说明支持双语即时刷新，新增真实菜单角色与窗口测试。时间输入弹出时聚焦文本框，分别使用打开与添加视频选择器标题。外部 SwiftPM 宿主、两语言实例与本地标记联动由独立原生 agent 实测。

### Build 14-r8 跳时原生键盘焦点

时间输入换用在 popover 实际呈现和 AppKit 窗口获得焦点时请求首次 responder 的原生文本框。打开时选中当前确认时间，直接键入替换；回车提交合法目标，Esc 取消，输入不参与播放键盘事件。新增实际 `NSPopover` 展示后的 field editor 和选区测试。帮助离线常用快捷键补充五帧步进、换片、音量及视图操作。无效时间输入时浮层按内容高度紧凑展示。ShotMap 实际接入发现两个同名 View 滚轮扩展冲突，旧供应商滚轮源码仅由独立测试支持 target 编译，运行 Kit 仅使用自己的范围感知逻辑；新增宿主关闭自动同名字幕匹配的原生媒体测试。按 ShotMap 严格构建要求（`-strict-concurrency=complete -warnings-as-errors`）验证 Kit；对解码器取消、PiP 回调与事件监听 token 明确所有权。完整回归 106 项，独立实包从正常 ⌘J 入口进行不手动设置焦点的键盘复验。

### ShotMap 接入复验中的片尾起播回归

新增 `testExplicitResumeWithinFinalHalfFrameCompletesNaturally`，使用真实 H.264 夹具从最后半帧内的时间显式起播，等待一次自然片尾事件；再定位到确切总时长，确认保持暂停且不发布完成事件，并验证播放键从头开始。可通过 `NEXTFRAMEPLAYER_TEST_VIDEO` 配合 `swift test --disable-sandbox --filter PlaybackModeAndRangeTests` 运行。

### 性能与稳定性回归

2026-12-25 在 Apple Silicon、macOS 27.3、Swift 编译器 6.4.2 上带齐第一节夹具，Debug 和 Release 各通过 115 项（Bridge 4、Kit 58、App 53），均无跳过。兼容矩阵 8 项通过，A–B 实测 6 个场景共 56 轮。

按第一节生成所有夹具。性能用例单独使用 Release 构建目录，避免混用不同编译选项的中间产物。

```sh
NEXTFRAMEPLAYER_TEST_VIDEO="$PWD/.build/qa-fixtures/h264-640x360-30fps-12s.mp4" \
    swift test --disable-sandbox --manifest-cache local -c release \
    --scratch-path "$PWD/.build/qa-release" \
    --filter 'PlaybackResponsivenessTests|testNativeLocalFilmstripCacheHitOnLongGOPAnd4K'
```

- `PlaybackResponsivenessTests` 包含 7 个用例。反复打开同一素材，做 24 次零容差跳转并从视频输出核对呈现时间戳，随后连续前进 12 帧。另测取消定位、新请求取代旧请求、抑制区间循环期间显式关闭、600 次连续拖动、单生成器小缓存淘汰、字幕与双语查找。
- VFR 用例将源帧按 MP4 编辑列表映射到播放时间轴，在跨越约 67 ms 的帧间隔前后，各前进和后退 25 帧。分别测试有和没有宿主输出的会话，共 100 步，时间误差上限 10 微秒。有宿主输出时额外核对 50 个解码帧的呈现时间戳和输出所有权。
- 比较相同机器、相同夹具和相同构建配置，避免并发解码负载。优化前后交替运行 5 轮，按各轮结果取中位数。定位与逐帧计时截至会话确认，逐帧的测试观察间隔为 1 ms。胶片填满计时截至 16 张全部入缓存。首张观察间隔为 25 ms，结果仅供参考。性能数字只用于比较，正确画面、取消语义和缓存预算由断言验证。

## 六、口径约定

- 引用测试结果时写清三件事：**是否带夹具**、**主机与架构**、**测试日期**。
- 兼容性结论以矩阵报告为准，不以单次人工试玩为准；人工试玩补充矩阵测不到的观感与手感。
- 出现"跳过"必须写明原因和补齐方式，不把跳过计入通过。

## 七、已知边界与待验项

| 项 | 状态 |
| --- | --- |
| HEVC / VFR / 4K / 长 GOP / 竖屏 / 旋转视频解码与定位 | 已在 Apple Silicon 上实测，见上表 |
| Intel 实机 | **未验证**。`x86_64` 包可交叉编译、打包与签名，但从未在 Intel Mac 上启动过；Intel 侧的解码、窗口贴合、触控板手感与能耗均为未知，矩阵脚本可直接在 Intel 上复跑 |
| 慢盘（网络卷、外置机械盘） | 未验，需真实介质 |
| 10bit / HDR / 杜比视界 | 未覆盖，夹具目前均为 8bit SDR |
| VFR 素材的逐帧精度 | 合成 H.264 VFR 已双向比对源帧时间戳，其他编码、复杂编辑列表和实机画面仍待核对 |
| 长时间连续浏览的稳定性与能耗 | 未建立基准 |
| 实体触控板惯性、自然滚动设置、实体鼠标手感 | 属人工验收，结论留在工作区维护记录的立项与原型验收报告 |
| A–B 区间循环探针 | 仅在 Apple Silicon + 8 个合成素材、无并行负载的 Debug 环境运行；覆盖 0.5×/1×/2×、长 GOP、VFR 与 4 类区间窗。未覆盖慢盘、Intel 实机、系统画中画及外部传输竞争；落点读数为播放器自报位置，`flash` 场景另有黄色帧解码核对 |
| Build 14 桌面交互（菜单点击、设置面板、信息面板、置顶/全屏/PiP 切换、Retina/非 Retina 尺寸、最近打开失效路径弹窗、播放列表拖放） | 由单元测试与独立验收覆盖；实际指针操作、实体屏幕与重启后偏好由实机验收补录 |
| 修订候选的语言控件断言 | 主窗口控件的辅助功能名称只在连接辅助功能客户端时由 AppKit 发布，`swift test` 进程内通常取不到 AX 树；此时该用例降级为菜单栏与本地化解析校验，控件名称仍建议用 AX 探针或实机核对 |

### 中文输入法与即时跳转

`testTimeFeedbackKeepsPopoverSizeAcrossEdits` 比较中英文各状态的原生布局尺寸。实包应在常规和最窄窗口依次检查初始范围、`99:99` 格式错误、`12.5` 超出 12 秒片长和改正为 `５。２５`。确认弹窗、输入框和按钮位置不变，箭头不遮挡底栏时间码，改正后能直接跳到 5.25 秒。

在可显示窗口的 macOS 会话中执行 `swift test --disable-sandbox --filter TimeEntryFocusTests`。其中即时提交用例固定 SwiftUI 绑定为 9 秒，确保操作读取编辑器最新内容。弹窗用例连续显示八次，在测试进程取得前台焦点时模拟宿主重置响应者，检查焦点自动恢复、用户编辑后主动转移焦点不被打断，并检查辅助功能按压早于文本及取消不会重复跳转。若其他应用处于前台，记录焦点重置子场景未执行或中断，另用隔离的活跃窗口模拟测试自动恢复。

桌面复验使用 12 秒合成片，暂停后切换到系统拼音。分别以 ⌘J 和点击当前时间打开弹窗，确认焦点及全选。连续键入 `6.5`、`2.5`、`00:07.125`，每次末键后立即点击「跳转」，另测回车和粘贴 `５。２５`。每次都要核对播放器实际位置，不能只看输入框。另测 `2.`、`00:60`、超长、候选未确认、Esc、换片和重开，不能提交旧值。结束后恢复输入源。自动化按压和物理鼠标分开记录。

## 八、维护夹具

新增一个夹具需要同步改 `Scripts/make-fixtures.sh` 三处：`fixture_order`、`fixture_file()`、`fixture_note()`，再在 `generate()` 里加一个分支，最后到本文第二节表格补一行。

只新增夹具、不改脚本逻辑时，矩阵脚本无需改动——它按目录扫描 `mp4/mov/m4v`。

素材纪律：

- 只用合成素材。真实用户素材、含人像或隐私的录屏不得进入夹具或测试。
- 夹具与报告都在 `.build/` 下，已被 `.gitignore` 忽略，不要移入版本库或 `dist/`。
- 需要对外发布兼容性结论时，按工作区规则摘成摘要，只保留版本、测试范围与结论。
