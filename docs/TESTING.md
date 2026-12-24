# NextFramePlayer 测试与兼容矩阵

本文说明本项目**本地 QA 夹具**怎么生成、测试怎么跑、兼容矩阵怎么测和怎么看。它只覆盖本地验证，不涉及打包、签名与发布流程（那些见[开发文档](README.md)和项目 README）。

- 夹具全部由 FFmpeg 合成，无声、无人像、无用户素材，可随时重建。
- 夹具与实测报告都落在 `.build/` 下，不进入版本库。
- 本机验证基线：macOS 27.3 · arm64 · Apple Swift 6.4.2。其他系统与架构见[已知边界](#七已知边界与待验项)。
- 本文替代[开发文档](README.md)「验证」一节里的临时 `mktemp` 加手工 ffmpeg 写法。建议把那一段改为指向本文；该文件由项目维护者统一核对，本文未改动它。

## 一、快速开始

```sh
# 1. 生成夹具（首次或需要重建时）
bash Scripts/make-fixtures.sh

# 2. 跑测试：带上真实解码用例
NEXTFRAMEPLAYER_TEST_VIDEO="$PWD/.build/qa-fixtures/h264-640x360-30fps-12s.mp4" \
    swift test --disable-sandbox

# 3. 兼容矩阵实测
bash Scripts/check-compatibility.sh
```

`make-fixtures.sh` 结束时会打印第 2、3 步的完整命令，可直接复制。

前置依赖：

| 依赖 | 用途 | 缺失时 |
| --- | --- | --- |
| Xcode / Swift 工具链 | 编译与测试 | 无法构建 |
| FFmpeg（`brew install ffmpeg`） | 生成夹具 | 只影响夹具生成，不影响已有夹具的测试 |
| bash | 两个脚本 | macOS 自带 3.2 即可，脚本未使用 bash 4 语法 |

## 二、夹具清单

| 名称 | 文件 | 参数 | 检验目的 |
| --- | --- | --- | --- |
| `primary` | `h264-640x360-30fps-12s.mp4` | H.264 / 640×360 / 30fps / 12s / GOP 30 | **测试基准**。1.0s、3.5s、4.5s 都落在帧边界，`testNativePlaybackSeekAndSwitch` 的 0.04s 断言依赖这一点 |
| `vfr` | `h264-vfr-640x360-8s.mp4` | H.264 / 30fps 名义 / 每 4 帧 +40ms 偏移 | 可变帧时长下的定位与逐帧容错 |
| `longgop` | `h264-longgop-1280x720-30fps-20s.mp4` | H.264 / 1280×720 / 30fps / 20s / GOP 300、B 帧 | 非关键帧定位耗时、逐帧可用性 |
| `hevc` | `hevc-1280x720-30fps-8s.mp4` | HEVC（`hvc1` 标签）/ 1280×720 / 30fps / 8s | 硬解与缩略图提取 |
| `uhd` | `h264-uhd-3840x2160-30fps-4s.mp4` | H.264 / 3840×2160 / 30fps / 4s | 大画面的解码、缩略图耗时与内存 |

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
| `testNativePlaybackSeekAndSwitch` | **是**（`primary`） | 唯一覆盖真实解码的用例：仅当 `NEXTFRAMEPLAYER_TEST_VIDEO` 指向该夹具时执行，否则跳过 |
| `CatalogTests` 四项 | 否 | 各自在临时目录里自建合成 SQLite 库与假视频文件，不读真实素材库 |

因此：**不设环境变量跑 `swift test` 会得到 7 通过 1 跳过**，那不是失败，但也不能当作验收证据。对外引用测试数字时，务必说明是否带夹具。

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
| 定位耗时 | 从发起到**目标帧真正解码出来**的耗时，取最大 | 仅作观察，不设阈值 |
| 逐帧 | `AVPlayerItem.canStepForward` | 仅供参考，逐帧精度另需人工核对 |
| 缩略图 | `AVAssetImageGenerator` 零容差取中点帧 | 取不到帧或时间偏差超过 40ms 不通过 |

两个实现要点，改动脚本时不要退回：

- 定位必须用 `seek` 的 **completion 回调版本**。`AVPlayer` 还有一个同名但"发出即返回"的非异步重载，误用会测出接近 0ms 的耗时和滞后一帧的 `currentTime()`。
- 必须给 item 挂 `AVPlayerItemVideoOutput`。没有输出端时播放器不请求解码，测不到长 GOP 素材的真实等待。

## 五、最近一次实测（2026-12-24）

macOS 27.3 · arm64 · Swift 6.4.2，夹具 5 个，0 个未通过：

| 文件 | 编码 | 分辨率 | 帧率 | 帧间隔 | 变帧率 | 定位误差 | 定位耗时 | 逐帧 | 缩略图 |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| `h264-640x360-30fps-12s.mp4` | avc1 | 640×360 | 30.00 | 33–33 ms | 否 | 0.0 ms | 6.0 ms | 支持 | 23.4 ms |
| `h264-longgop-1280x720-30fps-20s.mp4` | avc1 | 1280×720 | 30.00 | 33–33 ms | 否 | 0.0 ms | 16.2 ms | 支持 | 19.4 ms |
| `h264-uhd-3840x2160-30fps-4s.mp4` | avc1 | 3840×2160 | 30.00 | 33–33 ms | 否 | 0.0 ms | 48.1 ms | 支持 | 41.8 ms |
| `h264-vfr-640x360-8s.mp4` | avc1 | 640×360 | 29.88 | 33–67 ms | 是 | 0.0 ms | 22.8 ms | 支持 | 37.1 ms |
| `hevc-1280x720-30fps-8s.mp4` | hvc1 | 1280×720 | 30.00 | 33–33 ms | 否 | 0.0 ms | 5.1 ms | 支持 | 11.9 ms |

同一次运行中，带 `primary` 夹具的 `swift test` 结果为 **8 项执行 / 8 项通过 / 0 跳过**，其中 `testNativePlaybackSeekAndSwitch` 用时 0.376s。

这些数字来自 Apple Silicon 与合成素材，只说明"格式能被正确解码与定位"，不代表真实码率、慢盘、Intel 实机或长时间连续浏览的表现。

## 六、口径约定

- 引用测试结果时写清三件事：**是否带夹具**、**主机与架构**、**测试日期**。
- 兼容性结论以矩阵报告为准，不以单次人工试玩为准；人工试玩补充矩阵测不到的观感与手感。
- 出现"跳过"必须写明原因和补齐方式，不把跳过计入通过。

## 七、已知边界与待验项

| 项 | 状态 |
| --- | --- |
| HEVC / VFR / 4K / 长 GOP 解码与定位 | 已在 Apple Silicon 上实测，见上表 |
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
