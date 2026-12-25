# NextFramePlayerKit 接入与更新规范（公用）

本规范面向所有希望接入 `NextFramePlayerKit` 播放模块的宿主软件——现有的 ShotMap、MP4Flow、VideoLocator，以及未来任何项目。目标是让「接入一次、之后按版本升级」成为标准流程，宿主不需要每次重新开发适配层。

维护入口：

| 事项 | 位置 |
| --- | --- |
| Kit 版本清单（单一事实来源） | `KitVersion.json`（仓库根目录） |
| Kit 版本标签 | `Kit-v<版本>`（如 `Kit-v0.1.0`，annotated） |
| 版本状态自查 | `Scripts/kit-status.sh` |
| 宿主统一升级与回归 | `Scripts/kit-host-upgrade.sh` |
| 开发与集成细节 | [docs/README.md](README.md) |
| 测试与验收口径 | [docs/TESTING.md](TESTING.md) |

## 1. Kit 的独立性承诺

- **零外部包依赖**：`Package.swift` 无任何远程包，无 `Package.resolved`。
- **零运行时外部程序**：播放、解码、截帧全部走 macOS 系统框架（AVFoundation/AVKit/SwiftUI/AppKit 等），不启动 FFmpeg 或任何外部进程；FFmpeg 仅用于开发期生成测试夹具。
- **唯一内嵌依赖是源码快照**：`Vendor/MediaPlayback`（含 LICENSE）随仓库分发，版本随 Kit 冻结，不构成运行时依赖。
- 宿主因此**无需在用户机器上安装任何东西**；`NextFramePlayerKit` 一个 product 即全部所需，不包含独立 App 与 `VideoLocatorBridge`。

## 2. 接入规范

### 2.1 依赖声明：环境变量开关的本地路径依赖

宿主的 `Package.swift` 通过环境变量决定是否启用 Kit；**不设置变量时构建与接入前完全一致、零 Kit 依赖**。这是试点期的统一模式（三款宿主已验证），保证公开 CI 与默认构建不受影响：

```swift
// 宿主 Package.swift 顶部
let playerPath = ProcessInfo.processInfo.environment["<HOST>_NEXTFRAMEPLAYER_PATH"]
    .flatMap { $0.isEmpty ? nil : $0 }

// package 数组
dependencies: playerPath.map {
    [
        // ...宿主原有依赖...
        .package(path: $0),
        .product(name: "NextFramePlayerKit", package: URL(fileURLWithPath: $0).standardizedFileURL.lastPathComponent),
    ]
]! + [/* 原有依赖 */]

// target 数组（仅启用 Kit 的构建加入该依赖与源文件）
```

约定：

- 环境变量命名 `<HOST>_NEXTFRAMEPLAYER_PATH`（现有：`SHOTMAP_`、`MP4FLOW_`、`VIDEOLOCATOR_` 前缀）。
- 只引入 `NextFramePlayerKit` product；需要标签联动才额外引入 `VideoLocatorBridge`。
- Kit 源文件放在独立文件（如 `NextFrameManualVideoPlayback.swift`），并用条件编译或 typealias 保证无 Kit 时回退原实现，原逻辑不删改。

### 2.2 适配层规范

- 宿主保留全部业务职责：剪辑、队列、导出、数据库、时间轴映射、字幕策略等一律留在宿主。
- Kit 只接管播放会话（打开、播放/暂停、精确定位、逐帧、自然片尾、关闭）。
- 宿主自持 AVPlayerLayer 时使用 `PlaybackSession(automaticallyLoadsExternalSubtitles: false)` 保留原字幕行为。
- 适配层是升级的最小面：目标是 Kit 兼容更新时**宿主源码零修改**，只换依赖重建。
- 接入时发现的 Kit 兼容问题（同名扩展冲突、严格并发诊断等）反馈给 Kit 维护方在 Kit 内修复，不在宿主侧放宽构建规则。

### 2.3 宿主锁文件

每个宿主仓库根目录提交 `NextFramePlayerKit.lock.json`，声明当前锁定的 Kit 版本：

```json
{
  "kitVersion": "0.1.0",
  "kitCommit": "fd2898a744a1090a559af2fae0c5785f1f135c55",
  "verifiedAt": "2026-12-25",
  "regression": "kit-host-upgrade.sh 全流程通过（构建+回归）"
}
```

规则：

- 锁文件随宿主接入分支提交，是「宿主当前验证过的 Kit 版本」的唯一凭据。
- `kit-host-upgrade.sh` 会自动核对锁文件；升级目标与锁不一致时需要 `--force`，回归通过后用 `--write-lock` 更新。
- 试点期（尚无锁文件的宿主）允许缺省，脚本会提示；正式推广后锁文件为必备。

## 3. 版本管理

### 3.1 版本体系

Kit 版本与 App 构建版本**分开编号**：

| 体系 | 示例 | 含义 |
| --- | --- | --- |
| App 构建标签 | `v0.1.0-build14-r3` | 独立 App 的构建/修订，不作为宿主升级依据 |
| Kit 模块标签 | `Kit-v0.1.0` | 宿主可依赖的模块基线 |

`KitVersion.json` 是唯一事实来源，记录：当前 Kit 版本与标签、冻结基线 commit、平台下限、依赖声明（外部包/外部程序均为空）、Vendor 快照、系统框架清单、已登记宿主及其锁定 commit、兼容契约。

### 3.2 基线冻结规则

- 一个 Kit 版本 = 一个经过完整验收的冻结 commit。发布新版本时：更新 `KitVersion.json` → 打 `Kit-v<版本>` annotated 标签 → 完成全部宿主回归。
- 文档、脚本、清单类提交不影响 Kit 二进制行为；`Scripts/kit-status.sh` 会区分「Kit 源码相对基线是否变动」，只有 `Sources/NextFramePlayerKit` 与 `Vendor` 的变动才触发版本发布流程。

### 3.3 API 兼容契约（0.x 阶段）

- **只增不改不删**：新能力以新的可选参数、新方法、新类型加入；既有公开签名保持不变。既有宿主升级后源码零修改是验收标准之一。
- 行为默认值变化视为破坏性变更：必须提供向后兼容参数（先例：`automaticallyLoadsExternalSubtitles`），旧调用行为不变。
- 破坏性变更（改签名、删公开 API、默认行为反转）必须升主版本并提前通知全部宿主，宿主适配层同步修改后才允许发布。
- Kit 须持续通过严格并发检查（`-strict-concurrency=complete -warnings-as-errors`），因为部分宿主以该规则构建。

## 4. 统一更新流程

Kit 发布新版本后，单个宿主的标准升级步骤：

```bash
# 1. 查看 Kit 当前状态与已登记宿主
bash Scripts/kit-status.sh

# 2. 对每个宿主执行统一升级（示例：ShotMap）
bash Scripts/kit-host-upgrade.sh \
    --host /path/to/.worktrees/ShotMap-nextframeplayer \
    --env SHOTMAP_NEXTFRAMEPLAYER_PATH \
    --to 0.2.0 \
    --test-cmd "swift test --disable-sandbox --manifest-cache local"

# 3. 回归全部通过后，更新宿主锁文件
bash Scripts/kit-host-upgrade.sh ... --to 0.2.0 --write-lock
```

脚本行为：解析目标版本（`Kit-v<版本>` 标签或 commit）→ 可选 `--checkout` 把 Kit 检出到目标 → 核对宿主锁文件 → 导出开关变量、执行宿主 `swift build` + 回归 → 写锁文件。全程留日志。

多款宿主可**并行升级**：各宿主回归相互独立，全部通过后一起切换；兼容更新不要求同批发布，宿主可按自己的节奏逐个升级（先例：ShotMap 在 Kit `d796924` → `fd2898a` 更新中适配层零修改，14/14 通过）。

## 5. 回归验收最低要求

每次宿主升级 Kit（无论版本跨度多大）必须完成并留档：

1. **宿主全量测试**：启用 Kit 配置下 0 失败；默认跳过项按宿主口径注明。
2. **无 Kit 对照构建**：不设置开关变量的构建与测试仍通过（保证默认路径未受影响）。
3. **同源差分**（涉及时钟/取帧的宿主）：源时间、解码 PTS 或导出图 SHA 与升级前一致。
4. **严格构建**：以宿主自身的 release 构建规则（含严格并发）编译通过。
5. **实物核验**：至少一轮真实 App 打开、播放、定位、片尾续播（或宿主等价核心路径）冒烟。

Kit 侧发布新版本时额外执行本仓库全量测试、兼容矩阵与区间循环探针（见 [TESTING.md](TESTING.md)），并把结果写入维护记录。

## 6. 未来方向

当前为本地路径依赖试点。待 Kit 有可公开访问的源仓与发布机制后，把宿主依赖从「环境变量 + 本地路径」切换为发布版本依赖（版本号即 `Kit-v*` 标签），锁文件与升级脚本流程不变；届时宿主普通构建即可默认启用 Kit，不再需要开关变量。