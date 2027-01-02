# NextFramePlayer 测试与兼容矩阵

本页是本地测试、维护检查与证据复核的统一入口。合成媒体与日志位于 `.build/`，数据库测试使用独立临时 SQLite。FFmpeg 仅生成夹具，构建与运行不依赖它。真实用户媒体、用户库、人像或私人录屏不得进入自动测试。

按本轮任务取用资料：

| 任务 | 入口 |
| --- | --- |
| 全量媒体 QA、官网或 Kit 维护工具、检查已有报告 | [快速开始](#一快速开始)、[证据复用与口径](#六口径约定) |
| 单项命令、夹具或测试覆盖诊断 | [定向测试与夹具](TESTING-DETAILS.md) 的相关章节 |
| 历史 Build、性能、兼容或特定缺陷基线 | [历史实测索引](#五历史实测与回归) 的对应章节 |
| 真机、窗口与实体交互待验项 | [已知边界](#七已知边界与待验项) |
| Kit 宿主、打包、实际发行 | [Kit 接入规范](Kit接入与更新规范.md)、[开发与集成](README.md) 的对应专项 |

已读本页和现有报告后，按证据缺口直接取用链接对应章节。只读历史登记或维护审查无需展开夹具细目和全部历史；定向诊断不需要重新加载本页。需要过去的具体结论时查相应历史章节，勿以历史实测代替当前验证。

## 一、快速开始

在能够访问 AVFoundation 解码及 AppKit 显示的 macOS 会话中，使用以下命令运行全量媒体 QA。

```sh
python3 -B Scripts/verify.py qa
```

它复用[六组夹具生成命令](TESTING-DETAILS.md#逐项命令与前置依赖)、Swift 测试、兼容矩阵和 A–B 探针，自动指定合成夹具路径。每次运行在 `.build/qa-results/verify-qa-*/` 保留独立日志、`summary.json`、兼容矩阵及探针明细。校验 19 个必需合成夹具及应不存在的 Missing.mp4、9 个兼容矩阵文件和 6 个探针场景。夹具缺失或生成失败时阻止媒体测试，测试跳过、覆盖不完整或任一命令失败均返回非零。并行全量 QA 锁冲突也返回失败；报告中的 `blocked` 表示前置步骤未完成或当前没有执行资格。普通 Swift 测试可能因缺少夹具跳过媒体用例，未设置探针环境变量时探针可直接返回，因此不能据此确认全量 QA。

当前 main/latest 含集成兼容引擎专项 XCTest。运行全量 QA 前须配置本轮实际候选的本地输入；原生源码树没有此专项，仍可直接使用 `verify.py qa`。

| 环境变量 | 全量 QA 输入 |
| --- | --- |
| `NFP_G1_RUNTIME` | 与编译时 `TrustedManifestID.h` 对应、已核验签名与文件身份的本地 G0Runtime 目录 |
| `NFP_G1_POSITIVE_FIXTURE` | 合成正起点 MKV，原始帧 60 对应源时钟 7 秒（现有 `n1-origin-pos5.mkv`） |
| `NFP_G1_INVALID_TIMELINE_FIXTURE` | 合成 H.264/MP3 AVI，独立帧标记完整而时间戳缺项（`avi-h264-mp3.avi`） |
| `NFP_G1_UNIFIED_CLOSE_FIXTURE` | 已核验的合成双音轨 MKV（`sync-two-track.mkv`），实际统一时基播放与关闭生命周期验证 |
| `NFP_G1_ROTATION_FIXTURE` | 合成竖屏四色非对称 MKV（`portrait-quadrants.mkv`），旋转、展示自然比例、截帧及零尺寸恢复验证 |
| `CLIP_MATRIX_FIXTURES` | `CompatibilityFormatMatrixTests.swift` 定义的 18 种合成格式及本轮生成的 `manifest-rational.json`，含真实文件 SHA-256、整数 PTS/time_base 与独立解码的帧标记 |
| `NFP_SPLIT_ENGINE_ZIP`、`NFP_COMPONENT_SOURCE_ZIP` | 本轮确切的兼容引擎和对应源码 ZIP |
| `NFP_SPLIT_ENGINE_METADATA` | 与两份 ZIP 的 SHA-256 和大小相同的候选组件元数据 JSON；About 测试自动沿用此文件 |
| `NFP_SPLIT_ENGINE_URL`、`NFP_SPLIT_ENGINE_SLOW_URL`、`NFP_COMPONENT_SOURCE_URL` | `http://127.0.0.1` 等回环地址的本地附件服务器；普通、限速引擎下载及首轮可取消的源码下载分别提供真实候选内容，支持下载、取消、404、重试和离线安装回归 |

`verify.py qa` 核对上述本地输入、两个 ZIP 与元数据、兼容清单 SHA 和 18 个格式夹具身份；实际运行时仍由产品可信入口验证。输入缺失或不一致时记录 `compatibility-inputs: blocked` 并返回非零。专项矩阵的 `CLIP_MATRIX_OUTPUT` 由脚本设为本轮独立证据目录；全量入口拒绝 `CLIP_MATRIX_FILES` 子集和公开下载模式，核对 18 行结果及 G1、未索引播放、统一时基关闭、旋转与零尺寸恢复、组件安装、下载取消与重试/离线验证的实际成功标志。独立定向诊断仍可调用相关 XCTest；未执行完整配置、媒体矩阵与探针的结果不等同全量 QA。

兼容全量入口同时编译并执行 `Tests/CompatibilityRuntimeTests/TrustedRuntimeTests.c` 的真实 C 故障注入，在本轮独立授权记录目录中核对描述符、快照清理、运行时引用与授权列表错误返回，保存四项通过标志，不读取用户替换授权记录。

官网或 Kit 维护工具也有独立的本地检查入口。

```sh
python3 -B Scripts/verify.py checks
```

这个入口运行官网校验、历史冻结归档许可内容回归、Kit 升级与更新提醒脚本测试、版本发布通道检查及其回归测试、维护入口自身的回归测试，以及暂存区和工作树的 `git diff --check`。完整许可归档与独立宿主打包门禁仍通过 `Scripts/check-kit-license-archive.sh` 的默认模式单独执行。Kit 登记发行与本机版本锁状态同时打印，并以 `informational` 记录。实际宿主业务验收、公开发行回读、真实 App 操作和安装包验证仍使用对应的原有入口。每次运行的日志和摘要保存在 `.build/qa-results/verify-checks-*/`。

## 二、夹具清单

[合成夹具清单](TESTING-DETAILS.md#二夹具清单)包含文件名、编码、媒体参数及生成细节。

## 三、测试分层

[测试分层与环境变量](TESTING-DETAILS.md#三测试分层)包含各用例的覆盖、媒体及窗口条件。

## 四、兼容矩阵

[兼容矩阵命令与判定口径](TESTING-DETAILS.md#四兼容矩阵)包含逐项实测、误差阈值和解码服务限制。历史实测表见下一节。

## 五、历史实测与回归

<a id="五build-9-实测基线2026-12-25-08500855-cst"></a>
- [五、Build 9 实测基线（2026-12-25 08:50–08:55 CST）](TESTING-HISTORY.md#五build-9-实测基线2026-12-25-08500855-cst)
<a id="build-10-并发取帧对照"></a>
- [Build 10 并发取帧对照](TESTING-HISTORY.md#build-10-并发取帧对照)
<a id="build-14-实测基线2026-12-25-15061511-cst候选-79772f0"></a>
- [Build 14 实测基线（2026-12-25 15:06–15:11 CST，候选 `79772f0`）](TESTING-HISTORY.md#build-14-实测基线2026-12-25-15061511-cst候选-79772f0)
<a id="ab-区间循环真实媒体探针"></a>
- [A–B 区间循环真实媒体探针](TESTING-HISTORY.md#ab-区间循环真实媒体探针)
<a id="双架构打包与体积对照"></a>
- [双架构打包与体积对照](TESTING-HISTORY.md#双架构打包与体积对照)
<a id="build-14-修订候选实测基线2026-12-25-16021610-csttag-v010-build14-r2"></a>
- [Build 14 修订候选实测基线（2026-12-25 16:02–16:10 CST，tag `v0.1.0-build14-r2`）](TESTING-HISTORY.md#build-14-修订候选实测基线2026-12-25-16021610-csttag-v010-build14-r2)
<a id="第二组夹具"></a>
- [第二组夹具](TESTING-HISTORY.md#第二组夹具)
<a id="双架构重新打包r2"></a>
- [双架构重新打包（r2）](TESTING-HISTORY.md#双架构重新打包r2)
<a id="build-14-修订候选-r3-实测基线2026-12-25-16441651-csttag-v010-build14-r3"></a>
- [Build 14 修订候选 r3 实测基线（2026-12-25 16:44–16:51 CST，tag `v0.1.0-build14-r3`）](TESTING-HISTORY.md#build-14-修订候选-r3-实测基线2026-12-25-16441651-csttag-v010-build14-r3)
<a id="双架构重新打包r3"></a>
- [双架构重新打包（r3）](TESTING-HISTORY.md#双架构重新打包r3)
<a id="构建可复现性"></a>
- [构建可复现性](TESTING-HISTORY.md#构建可复现性)
<a id="build-14-r4-全屏退出入口"></a>
- [Build 14-r4 全屏退出入口](TESTING-HISTORY.md#build-14-r4-全屏退出入口)
<a id="build-14-r5-关于窗口"></a>
- [Build 14-r5 关于窗口](TESTING-HISTORY.md#build-14-r5-关于窗口)
<a id="build-14-r6-历史记录隐私"></a>
- [Build 14-r6 历史记录隐私](TESTING-HISTORY.md#build-14-r6-历史记录隐私)
<a id="build-14-r7-默认隐私与宿主集成"></a>
- [Build 14-r7 默认隐私与宿主集成](TESTING-HISTORY.md#build-14-r7-默认隐私与宿主集成)
<a id="build-14-r8-跳时原生键盘焦点"></a>
- [Build 14-r8 跳时原生键盘焦点](TESTING-HISTORY.md#build-14-r8-跳时原生键盘焦点)
<a id="shotmap-接入复验中的片尾起播回归"></a>
- [ShotMap 接入复验中的片尾起播回归](TESTING-HISTORY.md#shotmap-接入复验中的片尾起播回归)
<a id="性能与稳定性回归"></a>
- [性能与稳定性回归](TESTING-HISTORY.md#性能与稳定性回归)

## 六、口径约定

- 已有 `summary.json` 和对应日志可用于同一任务的核验、交接与报告。核对报告 profile、head、结果、必需阶段及覆盖，查当次实际源代码（包括未提交改动）、夹具、配置、工具链与环境身份。摘要只记录 Git head、主机和架构，还需已有记录补足其它身份。仅在输入与验收范围一致且证据完整时复用为当前结果；来源不明或已变化时复核受影响的检查，要求全量 QA 时仍使用统一入口。
- 只读历史复核引用指定版本与当次结果，缺失的当前状态注明未验证。复用一键入口已经通过的有效子检查，除排错、独立验证或输入变化需要外无需重复运行。单项测试、Kit 登记或旧版本成功各自保留其覆盖范围。

- 引用测试结果时写清三件事：**是否带夹具**、**主机与架构**、**测试日期**。
- 兼容性结论以矩阵报告为准，不以单次人工试玩为准；人工试玩补充矩阵测不到的观感与手感。
- 出现"跳过"必须写明原因和补齐方式，不把跳过计入通过。

## 七、已知边界与待验项

| 项 | 状态 |
| --- | --- |
| HEVC / VFR / 4K / 长 GOP / 竖屏 / 旋转视频解码与定位 | 已在 Apple Silicon 上实测，见[历史实测](TESTING-HISTORY.md) |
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

[定向桌面与焦点验收](TESTING-DETAILS.md#中文输入法与即时跳转)包含实包和合成片复测步骤，含实际播放器位置、输入源和取消边界。

## 八、维护夹具

[夹具新增及素材纪律](TESTING-DETAILS.md#八维护夹具)。
