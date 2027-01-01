# NextFramePlayer 定向测试与夹具维护

[返回测试入口](TESTING.md) · [历史实测](TESTING-HISTORY.md)

仅在诊断具体测试、夹具、阈值或桌面输入时取用对应章节。完整媒体 QA 沿用快速开始的一键入口。

## 逐项命令与前置依赖

各阶段的独立命令用于定向复测和诊断。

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

全量媒体 QA 默认使用[快速开始](TESTING.md#一快速开始)的 `verify.py qa`，逐项命令用于定向复测和诊断。只生成主夹具时，缺少其他素材的原生用例会跳过。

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

不设环境变量跑 `swift test` 会跳过原生媒体集成用例。原生窗口用例需要 macOS 显示服务，并自动查找与 `primary` 同目录的两个竖屏夹具；也可分别用 `NEXTFRAMEPLAYER_TEST_PORTRAIT`、`NEXTFRAMEPLAYER_TEST_ROTATED` 指定文件。若两者都缺少，用例仅覆盖横屏。完整验收执行本页逐项命令中的全部夹具生成命令，设置列出的全部媒体环境变量运行测试。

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
| 逐帧 | `AVPlayerItem.canStepForward` | 只检查能力标志。VFR 实际步进另由[历史性能与稳定性回归](TESTING-HISTORY.md#性能与稳定性回归)的源帧时间戳测试验证 |
| 缩略图 | `AVAssetImageGenerator` 零容差取中点帧 | 取不到帧或时间偏差超过 40ms 不通过 |

两个实现要点，改动脚本时不要退回：

- 定位必须用 `seek` 的 **completion 回调版本**。`AVPlayer` 还有一个同名但"发出即返回"的非异步重载，误用会测出接近 0ms 的耗时和滞后一帧的 `currentTime()`。
- 必须给 item 挂 `AVPlayerItemVideoOutput`。没有输出端时播放器不请求解码，测不到长 GOP 素材的真实等待。

如在受限开发沙盒内执行，AVFoundation 可能无法访问系统媒体解码服务。应在正常的本机终端复跑并保留实际结果。

## 中文输入法与即时跳转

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
