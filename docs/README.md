# NextFramePlayer 开发与集成

## 组件结构

| SwiftPM target | 职责 |
| --- | --- |
| `NextFrameMediaPlayback` | 私有供应商 target，现有共享时间边界、时间码、AVPlayer seek。复制自工作区 MediaPlayback 目录，源码保持一致。使用专属 target 名称，宿主可以继续保留自己的 MediaPlayback 模块。旧版公开 View 滚轮扩展仅由测试支持 target 编译，Kit 的运行依赖采用自己的范围感知滚轮逻辑。 |
| `NextFramePlayerKit` | 播放会话、原生画面、胶片条、播放控制、输入、标记显示、多语言界面。 |
| `VideoLocatorBridge` | 当前视频的本地主库只读验证和时间标记查询。 |
| `NextFramePlayerApp` | 独立窗口、播放列表、视图及语言菜单、数据库连接和标签筛选、关于窗口。 |

应用菜单的「关于 NextFramePlayer」由 `AboutWindow` 提供紧凑单页，`AboutVersion` 读取运行包的名称、版本和独立构建号，版本复制入口位于版本行。简介下方按「官网 · 源代码 · 报告问题」排列三项官方入口，与工作区其他项目一致：官网 `https://ixiehao.github.io/NextFramePlayer/` 跟随界面语言（中文走 `/zh/`），源码指向 `https://github.com/ixiehao/NextFramePlayer`，反馈指向该仓库的 `issues/new/choose`。三项地址集中在 `ProjectLinks` 中定义，测试锁定语言映射与地址形态；站点源文件在 `website/`，由 `.github/workflows/deploy-pages.yml` 发布到 GitHub Pages。许可详情直接读取包内 `MediaPlayback-MIT.txt` 及 Kit 资源包 `Tabler/LICENSE.txt`，可离线查看。

设置中的「隐私 → 保存历史记录」由 `PlayerModel.savesHistory` 控制，使用 `privacy.saveHistory` 偏好，缺失时默认关闭。已有明确选择予以保留；没有明确开启的旧版本记录在启动时删除。关闭时同步移除 `recent.videos` 和 `playback.positionRecords` 两项持久化数据及内存列表和恢复检查点，停止自动保存，并取消仍在加载中的历史续播请求。启动时若已关闭也清除残留数据。重新开启后当前媒体历史资格维持关闭，下次打开才重新记录；恢复默认保留该隐私偏好。当前播放队列和已打开媒体仍供会话使用。该开关范围为本应用记录的最近打开与续播位置。

「打开文件时」保存在 `playback.autoplayOnOpen`，默认暂停；手动打开、选择或切换视频时生效，自然播完后的顺序播放仍自动继续。启动时后台检查 GitHub 的正式版最新发布，帮助菜单也可手动检查；新版本提供发布页面链接，不自动下载。GitHub 在尚无正式版时可能将 latest 重定向到发布列表，此时手动检查显示尚无正式版。此功能会发起网络请求，播放器和 Kit 的其他功能不依赖联网。

界面提供英语、简体中文、繁體中文和日语。跟随系统按完整的语言偏好列表匹配，找不到受支持的语言时回退英语；Kit 宿主可为各个视图显式选择语言，不改变其他实例或应用偏好。

正常播放与胶片预览通过系统框架实现。胶片高度上限为 62pt。按视频实际显示宽高比和可用宽度向上取整格数，再用可用宽度均分给所有格并等比计算实际高度，使整条胶片由完整画面紧密铺满。极窄画面最多同时解码 96 张代表帧，额外细格复用对应时段的代表帧。独立播放器最多用两个生成器，单独嵌入的 `EmbeddedFilmstrip` 用一个。每个生成器优先返回离播放头最近的一张，再批量提交其余时刻。按统一的 60,000 时间刻度匹配乱序结果，逐张显示；批量取帧个别缺失时有界重试。先取各格中心帧，利用亮度、对比度与细节评分识别低质量画面，再按需在格内 20% 与 80% 的时刻补选，只有明显改善才替换中心帧。候选帧实际时刻须在该格内，缓存只保留最终选中的缩略图。单张请求上限为 224×144，采样容差取格宽对应时长的四分之一与 0.15 秒中的较小值。每格按视频显示比例完整呈现，上下贴合且格间无空隙，最右一格也完整显示。全部格子共用等分的时间轴。悬停弹窗同样完整显示。单击胶片始终提交白色悬停线对应的时间，与悬停取帧共用时间轴。

缩略图缓存按素材 UUID 和请求时刻索引，预算 24 MiB。素材、范围、格数和缓存都不变时复用最近一次布局。窗口实时缩放时立即更新整格数量和比例高度，旧布局同素材的缓存帧按新格位置稳定复用，直到对应的新缩略图返回；同一时间范围的格数变化合并等待 120ms 再启动解码。换片取消解码并清空缓存，旧请求无法写入新媒体。悬停期间复用独立生成器，普通移动与拖动分别以 80 ms 和 120 ms 为取帧起点的最短间隔。悬停采用零容差，最大 480×270，解码超过 200 ms 时可降至 240×135。指针移到末端时取总时长前一个时间刻度，移出后释放生成器。

三种预览范围（全片、当前时间附近 10/30s）由共同的 `TimeAxis` 映射到胶片、标记带与细进度轨，独立应用通过「视图 → 胶片预览范围」切换，嵌入宿主可提供 Binding 或通过更多菜单切换。局部范围保持稳定，手势到边缘时以四分之一窗平移，非手势以半窗平移；标记带只显示当前范围内的标签。隐藏胶片条时进度轨可浏览全片。Kit 的滚轮路由按当前范围调整位移、锁定主轴、限制惯性并将重叠区域的滚轮优先交给胶片或进度轨。MediaPlayback 供应商快照保持原样。

播放会话提供可观察的 `presentationSize`（AVFoundation 实际显示尺寸，包含旋转等显示信息），关闭或换片时清空。独立 App 按画面显示比例拟合窗口，暂停与播放都使用覆盖式控制栏、标题及侧栏，控制栏向下滑出及唤醒时保持画面和外框稳定。窗口空间不足时自动进入紧凑模式，只保留底部 24pt 的全片进度条，隐藏标题、胶片、标记、控制行和侧栏，视频点击及快捷键仍可操作；扩大窗口跨过带 24pt 回差的阈值后恢复原有控件及用户偏好。原生窗口不设置文件代理 URL，避免沉浸时残留代理图标。宿主可按自身布局消费 `presentationSize`，`PlayerView` 保持等比完整显示，也可通过可选 `onWindowedControlHeightChange` 接收实际控制栏高度；`immersivePlayback` 可选开启覆盖式沉浸控件，`onChromeVisibilityChange` 将显隐同步给宿主窗口。`allowsWindowDrag` 可选允许从视频画面拖动窗口，宿主通过 `windowDragExclusion` 排除额外交互区域，胶片、进度轨与侧栏保留各自的输入。

`PlaybackSession.rotateVideo(by:)` 以四分之一圈为单位改变显示方向，`displaySize` 为旋转后的窗口布局尺寸。使用 AVPlayerLayer 显示变换，胶片及悬停预览对已缓存图像应用相同方向，胶片随新宽高比重排并按需补齐新的采样时刻，无需提交 seek。换片复位。独立 App 的视频信息面板随 `displaySize` 刷新「显示分辨率」与宽高比（640×360 右转 90° 后显示 360×640、9:16），「编码分辨率」始终为素材原始值，复制纯文本与面板使用同一份数据源。`loadSubtitleFile(_:)` 支持当前影片的 SRT、WebVTT、ASS/SSA 文本，按原生 `confirmedTime`、外置字幕偏移读取活动 cue；原生 AVMediaSelectionGroup 提供内嵌轨选择。具体内嵌格式由系统支持，ASS/SSA 外置轨使用纯文本统一样式。本地精确同名字幕默认自动匹配，手动选择优先，异步结果通过素材及请求身份防串片。自有 AVPlayerLayer 的嵌入宿主可使用 `PlaybackSession(automaticallyLoadsExternalSubtitles: false)` 禁止自动同名字幕匹配，仍可显式选择字幕轨或加载字幕文件。

`PlaybackSession.captureCurrentFrame()` 使用独立零容差解码器返回 `CapturedVideoFrame`（含真实采样时刻、全分辨率图像及 `pngData()`），可由宿主自行保存或复制；播放器叠加的字幕与窗口控件不参与图像。独立应用通过本地播放位置记录恢复影片，宿主可继续显式使用 `open(_:at:)`。`audioTracks` 和 `selectedAudioTrackID` 提供原生音轨可观察状态，`selectAudioTrack(_:)` 切换当前媒体的音轨。画中画由宿主持有 `PlaybackPictureInPicture(session:)`，可将其作为 `PlayerView` 的可选参数 `pictureInPicture` 传入；实际视频层提供 AVKit 内容源，系统播放控制同步至同一会话，关闭时调用 `stop()`。手动旋转须先恢复方向才能进入画中画，系统画中画不包含外置字幕。

`PlaybackSession.completion`（`PlaybackCompletion{mediaID,url,eventID,transportGeneration}`）只在当前媒体自然播放完成时一次性发出；换片、手动拖到末尾、逐帧到末尾与区间循环折返都不会触发，宿主据此自行实现续播或循环策略，独立 App 的 `PlaybackMode`（播放完停止 / 顺序播放 / 单片循环 / 列表循环）全部在 App 层推导。每次实际起播只武装一次事件：重复或迟到的 `.AVPlayerItemDidPlayToEndTime` 通知被忽略，暂停、seek、逐帧、scrub 与换片都会递增 `transportGeneration` 并清空事件。通过 `setExternalTransportActive(true)` 交给系统画中画等原生外部传输后，原生 `player.play()` 起播与普通起播共用同一运行身份并同样武装一次性完成事件；原生外部 seek 或明确暂停会使旧事件失效（播放中的外部 seek 会继续为后续播放建立新的运行身份），自然播完时外部传输停止产生的时间跳转不会被误判为用户定位，仍由片尾通知唯一消费。宿主在处理回调时应先调用 `isValidCompletion(_:)`，只有返回 `true` 时才把该事件当作最新意图；这样同一轮 run loop 内较新的用户定位会压过排队中的自动跳片或单片回环。`open(_:at:expectedResumeDuration:autoplay:)` 可让宿主自动续播时从开头起播。音量可用 `adjustVolume(by:)` 以 0.05 步进调整，结果四舍五入到两位并夹取在 0–1，调高音量时自动解除静音。

`PlaybackSession` 提供可选的 A–B 区间循环接口，宿主不调用时行为与旧版一致：`setRangeStart(at:)` / `setRangeEnd(at:)` 以确认时刻或显式时间设置 A/B（B 须晚于 A 至少一帧），`setRangeLoopActive(_:)` 开关循环，`clearPlaybackRange()` 清除，`setRangeLoopSuppressed(_:)` 供宿主在系统画中画等外部传输期间暂停并恢复用户开关（当前状态见只读的 `isRangeLoopSuppressed`），抑制期间 `setRangeLoopActive(true)` 与重新设置 A/B 都不能绕过抑制，只会记下恢复意图并保持原生终点无效；退出抑制时只有媒体未换、仍就绪且确认位置（以及原生播放位置）仍落在当前 A–B 内才恢复循环，外部传输或用户把位置移到区间外时保留新位置、保留 A/B 但不恢复，`notice` 承载可本地化的校验与失败提示键。实现由 `AVPlayerItem.forwardPlaybackEndTime`、边界时间观察者与 10 ms 周期时钟三重互补，到达 B 后以零容差 seek 回到 A 并恢复播放；手动定位到区间外会退出循环但保留 A/B，区间循环优先于自然片尾。`PlayerView` 新增可选 `timeDisplay` Binding 与 `timeEntryRequest` 计数（`TimeDisplayMode` 为 `.elapsed` / `.remaining`），用于底栏右侧时间文本在总时长与剩余时长间切换以及由菜单触发时间输入；新增可选 `language`（`PlayerLanguage`），宿主传入具体语言可让控件标题、tooltip 与辅助功能名称使用该实例的语言，不写入全局语言偏好；未传入时沿用 `PlayerText.language` 的当前值，嵌入宿主的原有布局与播放策略不受影响。

## SwiftPM 接入

宿主调用 `seek(to:resumePlayback: true)` 可从任意小于媒体总时长的有效时间继续播放，包括最后半帧内的时间，并正常接收自然片尾事件。显式定位到总时长仍保留末帧静态预览，宿主可按自身播放策略从头重播。

开始拖动时，即使目标与刚取消的 seek 已公布的位置相同，也会重新提交预览定位，避免显示位置与原生播放时钟不一致。连续手势中的重复目标仍会合并。

已经拥有播放区域和控制栏的宿主可单独嵌入 `EmbeddedFilmstrip(session:markers:range:)`，使用同一会话的时间范围、增量取帧缓存、精确指针定位、标记带和无 seek 悬停预览。宿主可以传入本地化标签、活动通知和标记点击回调。`seekAndWait(to:resumePlayback:tolerance:)` 直接等待本次原生定位结果，默认零容差。成功时返回对应的 `PlaybackMoment`。调用方取消等待、切换媒体或后续请求取代本次定位时返回 `nil`。取消仅中止仍属于该请求的传输，避免误恢复播放或取消更新的定位。`pauseAndCancelPendingTransport()` 供宿主取消选择或关闭预览时退役未完成手势。

宿主首次接入后保留其业务适配层，日常更新通过切换 Kit 依赖到明确的源码提交或版本后重新构建、回归验证。公开源码仓为 [ixiehao/NextFramePlayer](https://github.com/ixiehao/NextFramePlayer)，当前模块冻结在 `Kit-v0.2.2`（`07faf3ae5a20dd6d3c6cf2af4698e2e7e53428ed`）。三款现有宿主继续使用已经验收的本地路径与 `Kit-v0.2.1` 版本锁。新宿主可按下文固定该公开提交。

Kit 的版本管理、宿主锁文件、统一升级脚本与回归验收要求见公用规范 [Kit接入与更新规范](Kit接入与更新规范.md)；版本清单在仓库根目录 `KitVersion.json`，状态自查用 `Scripts/kit-status.sh`，宿主升级用 `Scripts/kit-host-upgrade.sh`。

宿主应用加入本项目路径依赖，目标依赖选取 `NextFramePlayerKit` product。如需标签联动，再添加 `VideoLocatorBridge` product。假设工作区项目目录相邻，例如在现有 Package.swift 的对应数组中加入：

```swift
// Package dependencies
.package(path: "../NextFramePlayer")

// Host target dependencies
.product(name: "NextFramePlayerKit", package: "NextFramePlayer")
// Optional local catalog access:
// .product(name: "VideoLocatorBridge", package: "NextFramePlayer")
```

公开源码的 SwiftPM 依赖可固定同一冻结提交，避免将独立 App 的发布版本误用作 Kit 版本选择：

```swift
.package(url: "https://github.com/ixiehao/NextFramePlayer.git",
         revision: "07faf3ae5a20dd6d3c6cf2af4698e2e7e53428ed")
// 宿主 target dependencies
.product(name: "NextFramePlayerKit", package: "NextFramePlayer")
```

公开 Kit 标签下的本项目源码同样适用仓库根目录的 [MIT 许可](../LICENSE)。旧 `Kit-v0.2.1` 源码归档缺少该文件，使用时需另附 `839b0ff` 中的项目许可；新冻结提交的归档和宿主发行包许可检查见 [Kit接入与更新规范](Kit接入与更新规范.md#32-基线冻结规则)。

Kit 不依赖独立 App target；宿主保留自身 MediaPlayback target、窗口菜单、数据存储和播放列表策略。实际接入 ShotMap 时按其 release 构建规则验证 Kit 的完整并发诊断和 warnings-as-errors，原生解码取消、PiP delegate 回调及事件 monitor 生命周期明确隔离。Kit 会话默认只按宿主显式调用打开媒体与定位，独立 App 历史偏好留在 App 层。多播放器同一窗口时，宿主用 `keyboardEnabled` 让当前活动播放器接收播放快捷键，语言用 `PlayerView(language:)` 按实例传入，`PlayerText.string(_:language:)` 可用于宿主自定义控件。

以下为 SwiftUI 宿主视图示例。

```swift
import SwiftUI
import NextFramePlayerKit

struct HostPreview: View {
    let video: URL
    let startTime: Double
    @StateObject private var session = PlaybackSession(resumesPlaybackAfterScrub: false)

    var body: some View {
        PlayerView(session: session, markers: [
            PlaybackMarker(id: "review-1", time: 4.5, label: "Review")
        ], language: .english)
        .task(id: video) { session.open(video, at: startTime) }
        .onDisappear { session.close() }
        .onReceive(session.$lastCommit) { moment in
            guard let moment else { return }
            // Use moment.url, moment.mediaID, moment.confirmedTime.
            // The host owns its selection, tag, capture and export actions.
        }
    }
}
```

独立应用全屏时在半透明标题栏右端提供文字加 Tabler `minimize` 图标的退出按钮，共用已有全屏切换动作和沉浸显隐状态，按钮自身悬停期间延迟隐藏，原生视频输入排除可见按钮区域。独立播放应用默认手势结束后恢复原播放状态，宿主根据任务选择是否恢复。`PlaybackSession(openTimeout:)` 支持指定本地文件打开超时（默认 30 秒，传入 nil 可取消截止时间）。逐帧时优先通过原生时间跳转通知确认位置沿指定方向变化，并保留有界超时检查。超时提示用户，保留此前的 `lastCommit`。没有视频输出的会话在逐帧期间临时添加 `AVPlayerItemVideoOutput`，完成、取消或换片时只移除自己创建的输出。`PlayerView` 的可选文件打开、上一下一个视频和全屏动作按宿主窗口提供；可向 `filmstripVisibility`、`filmstripRange` 传入宿主的 Binding，以共享菜单及预览范围状态。宿主传入自定义 `PlaybackMarker` 标签，可监听 `lastCommit` 获取精确定位完成事件。源/代理/合成时间轴的映射和高精度取帧仍需要由对应宿主适配。

### 跳转到时间

`TimeEntryFeedback` 在首次布局时按当前语言测量有效范围和两条错误提示，使用同一块空间切换内容，仅将当前提示提供给辅助功能。弹窗高度保持稳定，箭头与底栏时间码之间留有间距。

`PlayerView` 为每次打开的弹窗记录弹窗和媒体标识。提交时再核对两个标识、就绪状态及片长，换片或关闭后丢弃迟到的动作。弹窗内暂停处理播放器快捷键。独立应用和嵌入视图共用这条路径。

`FocusedTimeEntryField` 在弹窗窗口中设置初始响应者，并在显示阶段短时复核实际键盘响应者，处理菜单释放焦点及 SwiftUI 在布局后重置焦点的情况。首个输入事件到达时必要时恢复原生编辑器。用户点击、键盘操作或编辑后停止自动聚焦，关闭或拆除视图同步取消请求。

`TimeEntryField` 的按钮和回车同步读取 AppKit 当前编辑器，SwiftUI 绑定只负责初值和提示。只有本输入框直接接收数字和时间分隔符，保留系统输入源、组合输入及编辑快捷键。秒数的小数点两侧均须有数字，分和小时须为整数。未确认的组合文本禁止提交。辅助功能的 `AXPress` 与键盘事件走不同队列，因此仅此路径在最后一次编辑后合并等待 140 ms，取消、拆除控件或正常提交会撤销待处理动作。

## 验证

```sh
bash Scripts/make-fixtures.sh
bash Scripts/make-fixtures.sh quality
bash Scripts/make-fixtures.sh --out .build/seek-fixtures flash
bash Scripts/make-fixtures.sh --out .build/subtitle-fixtures subtitles
bash Scripts/make-audio-fixture.sh
bash Scripts/make-build14-fixtures.sh
NEXTFRAMEPLAYER_TEST_VIDEO="$PWD/.build/qa-fixtures/h264-640x360-30fps-12s.mp4" \
NEXTFRAMEPLAYER_TEST_FLASH_VIDEO="$PWD/.build/seek-fixtures/h264-flash-320x180-120s.mp4" \
NEXTFRAMEPLAYER_TEST_SUBTITLE_VIDEO="$PWD/.build/subtitle-fixtures/h264-subtitles-640x360-30fps-12s.mp4" \
NEXTFRAMEPLAYER_TEST_AUDIO_VIDEO="$PWD/.build/qa-fixtures/h264-audio-tracks-640x360-30fps-12s.mp4" swift test --disable-sandbox
bash Scripts/check-compatibility.sh
bash Scripts/probe-range-loop.sh
```

无视频夹具时原生媒体集成测试显式跳过。本地数据库测试生成临时 SQLite、模拟用户标记及真实文件 stat，断言路径匹配、指纹复核、异常时间、已删除标记、内部收藏和只读字节保持。FFmpeg 只用于开发生成视频夹具；构建和运行原型均不依赖它。完整操作和兼容矩阵判定口径见 [测试文档](TESTING.md)。

在实际 App 中检查打开、横竖屏和旋转视频的窗口贴合、胶片条点击拖动、滚轮反向、Option 细微定位、播放恢复、逐帧、换片、窄窗口、标记与标签筛选、断开和刷新。真实触控板与鼠标手感需在实体设备核验。回归素材和验证结论留在工作区维护记录。

## 手感与内存

滚动与触控板参数集中在 `TimelineWheelTuning`：交付节拍 16ms、抬手提交延迟 80ms、主轴锁定阈值 3 点、惯性系数 0.45 且每段手势上限 `min(1.5, span × 0.08)`。`TimelineInteractionTests` 对这些数值和上限行为逐一断言，改参数必须同步改测试。`PlaybackSession.schedulePreview()` 在首帧立即 seek，之后按固定 33ms 截止时间推进，不再每次 seek 后额外等待一个周期。

空闲回收分三级：暂停且无操作 20 秒后，`FilmstripSampler.releaseIdleSamples()` 以胶片条最后一次呈现的轴与格数为准，保留屏幕上每一格的样品，只回收不在可见集合里的过期缓存；应用隐藏或播放器视图拆除时调用 `suspend()`，撤销在途请求（`requestID` 换代并取消解码器）并清空全部缩略图；重新显示、切回前台或视图重建时 `resume()` 递增 `reloadToken`，胶片条的加载任务随之重启一次并自动补齐。三种回收后都调用 `PlayerMemory.releaseFreePages()` 把 `malloc` 空闲页归还系统，`PlayerFootprint.residentBytes` 提供 RSS 读数用于对照。空闲判定收敛在 `PlayerIdleSnapshot`：播放、定位、拖动、跳时弹窗、音量弹层、菜单跟踪任一进行中都不算空闲，媒体、范围、锚点与胶片可见性变化会重启倒计时。`releaseSamples(outside:)` 仍保留显式区间的裁剪语义，供调用方按需使用。缓存发布单一 `cachedBytes`，每次赋值都会通知，等尺寸替换也不会被 SwiftUI 的差值比较略过。

## 已知边界

Intel 实机尚未验证：`x86_64` 包能交叉编译、打包与签名，但没有在 Intel Mac 上运行过，Intel 侧的解码、窗口贴合、手感与能耗均为未知。HDR、10bit、杜比视界与慢盘素材同样未覆盖。完整清单见 [测试文档](TESTING.md) 第七节。

## 打包与官网

`bash Scripts/package-dmg.sh` 生成双架构可拖拽安装的 DMG，构建步骤、布局不变量与交付核对命令见 [安装包构建](INSTALLER-BUILD.md)。官网在 `website/`，英文根路径、`zh/`、`ja/` 三语共用 `styles.css`；`python3 Scripts/check-site.py` 在本地与 CI 校验页面结构、语言互链、本地资源、OG 卡尺寸与 sitemap，`.github/workflows/deploy-pages.yml` 在 main 分支推送后发布到 GitHub Pages。页面图片与社交卡由 `Scripts/make-site-assets.py` 一次生成，导出记录与哈希在 `website/assets/EXPORTS.md`。

## 后续路线

ShotMap、VideoLocator、MP4Flow 都已在集成分支 `codex/nextframeplayer-integration` 按 `Kit-v0.2.1` 接入同一个播放器并通过各自业务验收；**当前公开发行版（ShotMap v0.2.27、MP4Flow v1.6.1、VideoLocator v0.4.0）尚未包含 NextFramePlayerKit**，在各宿主把集成分支并入公开发行版之前，对外只能说「集成分支已接入并验证」。后续重点从「逐个接入」转为「基线一致与公开发行同步」：新增宿主一律走 `docs/Kit接入与更新规范.md` 的版本锁与回归清单，Kit 升级先在一处验证再整体推进；宿主发布时同步更新 `KitVersion.json` 的 `integratedHosts` 与 `publicReleaseContainsKit`。产品侧继续观察独立浏览器的定位效率、实体滚轮与触控板手势、更多格式的可选兼容提供者、跨应用文件时间交接及长期书签。
