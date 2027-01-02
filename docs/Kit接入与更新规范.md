# ClipGlanceKit 接入与更新规范（公用）

本规范面向所有希望接入 `ClipGlanceKit` 播放模块的宿主软件——现有的 ClipArray（原 ShotMap）、MP4Flow、ClipLocate（原 VideoLocator），以及未来任何项目。目标是让「接入一次、之后按版本升级」成为标准流程，宿主不需要每次重新开发适配层。

维护入口：

| 事项 | 位置 |
| --- | --- |
| Kit 版本清单（单一事实来源） | `KitVersion.json`（仓库根目录） |
| Kit 版本标签 | `Kit-v<版本>`（如 `Kit-v0.1.0`，annotated） |
| 版本状态自查 | `Scripts/kit-status.sh` |
| 宿主统一升级与回归 | `Scripts/kit-host-upgrade.sh` |
| 更新脚本回归测试 | `python3 Scripts/test-kit-host-upgrade.py` |
| 开发与集成细节 | [docs/README.md](README.md) |
| 测试与验收口径 | [docs/TESTING.md](TESTING.md) |

**名称迁移（正式原生版本）**：Native ClipGlanceKit 1.0.0（[Kit-v1.0.0](https://github.com/ixiehao/ClipGlance/tree/Kit-v1.0.0)，`92baea2e2f44f698a836cbd85bd1483eeab93bb3`）已发布。SwiftPM package 为 `ClipGlance`，product/module 为 `ClipGlanceKit`，资源包为 `ClipGlance_ClipGlanceKit.bundle`，不包含可选兼容运行时。独立 Latest 通道的已发布基线仍为 `Kit-v0.3.1`；历史 0.x 标签和旧宿主固定提交仍使用 `NextFramePlayerKit`，历史标签和 SHA 保持原样。中央可复用工作流已支持双锁名，宿主须在实际升级并验证后记录真实版本和提交。历史原生源码树携带的是当时的清单；当前正式通道校验使用包含 `nativeBaseline` 的中央 `main` 清单和工具，历史清单中的宿主登记只作当时记录。

## 1. Kit 的独立性承诺

- **零外部包依赖**：`Package.swift` 无任何远程包，无 `Package.resolved`。
- **零运行时外部程序**：播放、解码、截帧全部走 macOS 系统框架（AVFoundation/AVKit/SwiftUI/AppKit 等），不启动 FFmpeg 或任何外部进程；FFmpeg 仅用于开发期生成测试夹具。
- **唯一内嵌依赖是源码快照**：`Vendor/MediaPlayback`（含 LICENSE）随仓库分发，版本随 Kit 冻结，不构成运行时依赖。
- 宿主因此**无需在用户机器上安装任何东西**；`ClipGlanceKit` 一个 product 即全部所需，不包含独立 App 与 `VideoLocatorBridge`。

## 2. 接入规范

### 2.1 依赖声明：环境变量开关的本地路径依赖

宿主的 `Package.swift` 通过环境变量决定是否启用 Kit；**不设置变量时构建与接入前完全一致、零 Kit 依赖**。这是试点期的统一模式（三款宿主已验证），保证公开 CI 与默认构建不受影响：

```swift
// 宿主 Package.swift，导入 PackageDescription 和 Foundation
let playerPath = ProcessInfo.processInfo.environment["<HOST>_CLIPGLANCE_PATH"]
    .flatMap { $0.isEmpty ? nil : $0 }
let playerDependencies: [Package.Dependency] = playerPath.map { [.package(path: $0)] } ?? []
let playerTargets: [Target.Dependency] = playerPath.map {
    [.product(name: "ClipGlanceKit", package: URL(fileURLWithPath: $0).standardizedFileURL.lastPathComponent)]
} ?? []

// Package 的 dependencies: 原有依赖数组 + playerDependencies
// 宿主 target 的 dependencies: 原有 target 依赖数组 + playerTargets
```

约定：

- 环境变量命名 `<HOST>_CLIPGLANCE_PATH`（现有：`SHOTMAP_`、`MP4FLOW_`、`VIDEOLOCATOR_` 前缀）。旧 `<HOST>_NEXTFRAMEPLAYER_PATH` 继续用于已发布 0.x 的旧 product；Native ClipGlanceKit 1.0.0 使用对应 `<HOST>_CLIPGLANCE_PATH`。
- 播放与胶片仅引入 `ClipGlanceKit` product。已有标签数据库的宿主应通过自己的业务接口提供 `PlaybackMarker`；仅在需要读取用户主动选择的外部 VideoLocator 本地索引时才额外引入只读 `VideoLocatorBridge`。
- Kit 源文件放在独立文件（如 `NextFrameManualVideoPlayback.swift`），并用条件编译或 typealias 保证无 Kit 时回退原实现，原逻辑不删改。

### 2.2 适配层规范

- 宿主保留全部业务职责：剪辑、队列、导出、数据库、时间轴映射、字幕策略等一律留在宿主。
- Kit 只接管播放会话（打开、播放/暂停、精确定位、逐帧、自然片尾、关闭）。
- 宿主自持 AVPlayerLayer 时使用 `PlaybackSession(automaticallyLoadsExternalSubtitles: false)` 保留原字幕行为。
- 适配层是升级的最小面：目标是 Kit 兼容更新时**宿主源码零修改**，只换依赖重建。
- 接入时发现的 Kit 兼容问题（同名扩展冲突、严格并发诊断等）反馈给 Kit 维护方在 Kit 内修复，不在宿主侧放宽构建规则。

### 2.3 宿主锁文件

每个宿主仓库根目录提交 `ClipGlanceKit.lock.json`，声明当前锁定的 Kit 版本。旧 `NextFramePlayerKit.lock.json` 继续识别；同一宿主目录只能存在一份锁，双文件阻止检查和写锁：

```json
{
  "kitVersion": "0.1.0",
  "kitCommit": "fd2898a744a1090a559af2fae0c5785f1f135c55",
  "kitTag": "Kit-v0.1.0",
  "hostCommit": "6457cb61e27647ef7e183c7f660e46cc912bf16c",
  "verifiedAt": "2026-12-25",
  "regression": "kit-host-upgrade.sh 构建与回归通过"
}
```

ClipArray 0.2.30 的 Kit 基线为 `Kit-v0.2.2`（轻量原生播放），宿主锁额外记录 `"updateChannel": "native"`。`KitVersion.json` 中的 `nativeBaseline` 独立记录原生通道已批准的冻结版本与提交，`integratedHosts` 中的 `repository` 和 `updateChannel` 对应宿主身份与通道。其他未指定通道的宿主沿用 `latest`（全局基线）。 MP4Flow 1.7.1 同样使用原生 0.2.2；ClipLocate 0.4.4 使用已登记无标签原生快照 `7c4e52a5ce680edf7212adeb319c461e124d9bcc`（`kitVersion: unversioned`，无 `kitTag`），保留较新的胶片能力。对于已登记原生快照，只有批准版本包含该提交的后继源码才提示升级；批准版本较早或分支无继承关系时报告 `native-snapshot` 并保持现有固定提交。

规则：

- 锁文件随宿主接入分支提交，是「宿主当前验证过的 Kit 版本」的唯一凭据。
- `kit-host-upgrade.sh` 会自动核对锁文件；升级目标与锁不一致时需要 `--force`，回归通过后用 `--write-lock` 更新。
- `hostCommit` 是此次回归实际使用的宿主源码提交（跳过只更新版本锁的提交）。写入正式版本锁时需使用已提交的宿主源码与配置，以便复现结果。版本锁记录规范版本号（`0.1.0`），有效版本标签写入 `kitTag`。直接指定已有 Kit 标签的 commit 也使用相同版本号；无版本标签的开发提交记录 `unversioned`。
- 脚本实际求值宿主的 SwiftPM 清单，核对指定本地路径及实际冻结 Package.swift 的 product（`ClipGlanceKit` 或历史 `NextFramePlayerKit`）；只有构建和回归命令均成功才原子写入锁文件。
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

`Scripts/check-kit-release-baselines.py --previous-ref origin/main` 检查当前清单相对于已发布清单的变更，并核验两条通道的 Git 标签及原生目标树。GitHub 的 `Protect native Kit baseline` 检查在 PR 中以目标分支提交为比较基准，在 main 推送中以前一提交为基准。全局 Kit 版本、标签或冻结提交一旦变化，原生 `nativeBaseline` 与现有原生宿主登记必须保持完全一致；独立的原生基线提升需要更高的新版本、原生源码树和匹配的冻结标签。该检查也拒绝删除原生基线、移除原生宿主通道或将兼容引擎提交登记为原生目标。

- 一个 Kit 版本对应一个经过验收的冻结源码 commit。冻结源码、执行宿主回归并记录标签和清单；既有版本标签保持不变。清单和升级脚本可以位于此后提交，源代码标签无须包含它们。
- `Scripts/kit-status.sh` 比较 `Package.swift`、`Package.resolved`（如有）、`Sources/ClipGlanceKit` 和历史 `Sources/NextFramePlayerKit` 路径与 `Vendor` 的实际构建输入及工作树改动，同时显示登记宿主的真实锁文件状态。仅文档、脚本、清单变化不触发 Kit 新版本。
- 冻结提交必须包含 `LICENSE`、`Vendor/MediaPlayback/LICENSE`、所用冻结 product 对应的 `Sources/ClipGlanceKit/Resources/Tabler/LICENSE.txt`（历史标签对应 `Sources/NextFramePlayerKit/Resources/Tabler/LICENSE.txt`）。项目根 MIT 许可的历史署名为 NextFramePlayer contributors（`839b0ff`），已审查的署名更新为 Xie Hao（`4c35d948`）；供应商和图标 MIT 许可仍分别为 MediaPlayback contributors、Paweł Kuna，保留自原始供应商快照和 Tabler Icons Outline v3.57.0（后两者见 `3565e65`、[NOTICE](NOTICE.md)）。
- 在最终冻结提交后执行 `bash Scripts/check-kit-license-archive.sh <完整提交>`；标签确定后执行 `bash Scripts/check-kit-license-archive.sh <完整提交> <标签名>`。脚本对提交和标签分别创建并解包新归档，核对路径、Git 内容和已审核文本的 SHA-256，在独立 SwiftPM 宿主中构建并使用 Kit，打包、解包并核对三份离线许可。缺失或变更均失败；合法更新许可时先核查来源和内容，再更新脚本中的哈希并记录；当前根 MIT 许可按已审核的版权署名提交 `4c35d948` 区分历史原生文本和更新后的文本。`--contents-only` 用于快速内容回归，完整归档、宿主构建与分发验收仍执行默认模式。标签必须指向该提交。保存命令、提交、标签、环境和结果到维护记录；这项检查不代替各真实宿主的发行包验收。
- SwiftPM 不保证把项目根许可和供应商许可放入宿主发行包。宿主打包时应从所用冻结源码复制这两份及 Tabler 许可，解包最终发行包，逐一核对可离线取得且与冻结源码相同；示例脚本的临时发行包不能代替真实宿主验包。
- 旧 `Kit-v0.2.1`（`9ab121e`）源码归档缺根 `LICENSE`。该版本的项目 MIT 许可可从后续提交 `839b0ff` 的根 [LICENSE](../LICENSE) 取得；分发旧版本时单独附上该文本，以及旧归档自身的 MediaPlayback 和 Tabler 许可。保留旧标签、提交与已发布产物，不修改历史归档。

### 3.3 API 兼容契约（0.x 阶段）

- **只增不改不删**：新能力以新的可选参数、新方法、新类型加入；既有公开签名保持不变。既有宿主升级后源码零修改是验收标准之一。
- 行为默认值变化视为破坏性变更：必须提供向后兼容参数（先例：`automaticallyLoadsExternalSubtitles`），旧调用行为不变。
- 破坏性变更（包括模块正式改名、改签名、删公开 API、默认行为反转）必须升主版本并提前通知全部宿主，宿主适配层同步修改后才允许发布。
- Kit 须持续通过严格并发检查（`-strict-concurrency=complete -warnings-as-errors`），因为部分宿主以该规则构建。

## 4. 统一更新流程

### 宿主自动发现更新

任何 GitHub 宿主均可在**默认分支**加入以下工作流，并在同一默认分支维护 `ClipGlanceKit.lock.json`。Kit 的公开 `main` 上的 `KitVersion.json` 是发布基线；工作流每天比较宿主锁与其所属通道的基线，落后时在宿主仓库创建一条对应版本的 Issue；`latest` 通道版本相同但提交不同时也会创建。同名已关闭 Issue 不会重复创建；开发者可重新打开。缺锁、格式错误、访问失败或 Issue 权限不足时工作流失败，不能当作已是最新版。该流程不更改依赖或版本锁。宿主需启用 Actions、Issue 和工作流的 `issues: write` 权限；开发者订阅宿主仓库 Issues，并在 GitHub 通知设置选择接收方式。

```yaml
name: Check ClipGlanceKit updates
on:
  schedule:
    - cron: '17 2 * * *'
  workflow_dispatch:
permissions:
  contents: read
  issues: write
jobs:
  kit-update:
    uses: ixiehao/ClipGlance/.github/workflows/check-host-kit.yml@main
    permissions:
      contents: read
      issues: write
```

锁若暂时位于其他分支，可在 `uses` 下加 `with: {host-ref: "分支名"}`；工作流本身仍需存在于默认分支，定时运行才会生效。也可在 Kit 仓库执行 `python3 Scripts/check-kit-host-update.py --manifest KitVersion.json --lock /path/to/host`，输出 `outdated`、`current`、`ahead`、`mismatch`、`native-snapshot` 或 `channel-mismatch`。原生通道的 `latest` 对应 `nativeBaseline`，`catalog_latest` 显示全局版本。锁如声明 `kitTag`，其版本和可获取的 Git 标签提交也必须一致；历史省略该字段的锁及已登记的无标签 native 快照按原规则比较。批准基线的标签提交需要匹配，原生目标树不得包含 `CompatibilityRuntime` 或 `Sources/NextFramePlayerCompatibilityCore`。原生锁版本超出基线或相同版本提交不符时报告 `channel-mismatch` 并使任务失败。此方法仅比较本地受检清单，不自行下载；离线或检查失败时不宣称最新。可复用工作流会从 Kit `main` 检出版本清单及检查脚本，接入方须信任该仓库的更新。将调用处的 `@main` 改为提交 SHA 只固定工作流定义，**不会固定**其从 `main` 检出的脚本；需要固定全部执行代码的宿主须另外审核和维护自己的固定方案。版本基线更新时必须同时推送冻结标签和清单，并确保标签指向清单里的提交。

#### 新增 GitHub 宿主接入清单

复制本清单到宿主的接入任务，逐项完成并记录工作流运行链接与结果：

- [ ] **确认实际依赖与版本锁。** 在宿主仓库根目录提交 `ClipGlanceKit.lock.json`，按 [2.3 宿主锁文件](#23-宿主锁文件)填写实际已验证的 `kitVersion`、完整 `kitCommit`、`kitTag`、宿主提交和回归记录；示例中的值须全部替换为宿主自己的真实记录。核对 SwiftPM 的 `Package.resolved`、显式 revision 或本地路径实际指向的提交，与锁一致；提醒检查器只读取锁，不验证实际构建依赖。检查器接受 `major.minor.patch` 数字版本及 40 或 64 位小写十六进制提交；预发布版本和 `unversioned` 会报错，不能视作已是最新版。
- [ ] **安装调用工作流。** 在宿主默认分支创建 `.github/workflows/kit-update.yml`，复制上方完整 YAML。默认检查宿主默认分支根目录的锁；锁在其他分支时，在 `kit-update` 的 `uses` 下面加入 `with: {host-ref: "实际分支名"}`。锁迁回默认分支后移除或调整该输入。该流程由宿主自行接入，未配置的仓库不会收到提醒；工作流只在非默认分支时也不会按计划运行。
- [ ] **配置权限与接收人。** 在宿主仓库启用 GitHub Actions 和 Issues，允许该工作流使用 `contents: read` 与 `issues: write`；确认可访问公开的 Kit 仓库。负责升级的开发者订阅该宿主仓库的 Issues，并在自己的 GitHub 通知设置中启用所需的站内或邮件渠道。Issue 被创建不等于通知已送达，应由接收人确认。
- [ ] **手动验收。** 工作流合入默认分支后，从宿主 Actions 页手动运行 `Check ClipGlanceKit updates`，在运行日志核对输出的 `current`、`current_commit`、`latest`、`latest_commit` 和 `status`，以及标签核验和任务结果；配置 `host-ref` 时核对它指向预期分支。`outdated` 或 `mismatch` 应创建对应版本的 Issue，或找到已存在的同名 Issue；检查其版本和提交，再运行一次应不重复创建。`current` 或 `ahead` 不创建升级 Issue。已有同名 Issue 即使已关闭也不会重新创建；若其内容对应的是先前不同的锁状态，应人工复核。检查本身不保证有人收到通知：请接收人确认，当前版本没有升级 Issue 时可按下方步骤发送一次单独测试，勿伪造或改动正式锁。
- [ ] **记录并持续维护。** 保存宿主仓库、锁所在分支、工作流运行链接、比较结果、Issue 链接及收件确认；检查失败时查缺锁、格式、标签、网络和权限，修复后重跑。工作流默认每日 02:17 UTC 运行，GitHub 定时任务可能延迟；留意 Actions 被停用的情况。同名已关闭 Issue 不会自动重建，需要继续跟进时重新打开。收到提醒后按本规范回归并更新锁，验证最终发行包的 Kit 项目、供应商及图标许可。

当宿主已经是当前版本，需要单独验证 GitHub 通知送达时，经仓库维护者授权，在宿主默认分支临时加入 `.github/workflows/test-kit-notification.yml`：

```yaml
name: Test Kit notification delivery
on:
  workflow_dispatch:
permissions:
  issues: write
jobs:
  test:
    runs-on: ubuntu-latest
    steps:
      - name: Create a marked test issue
        env:
          GH_TOKEN: ${{ github.token }}
        run: |
          gh issue create --repo "$GITHUB_REPOSITORY" \
            --title '[TEST] Kit notification delivery' \
            --body 'This is a notification delivery test. No dependency upgrade is requested.'
```

在 Actions 页手动触发后，回读测试 Issue 和运行结果，请订阅该仓库 Issues 的接收人确认站内或邮件通知。每次运行都会创建一条测试 Issue；测试结束可关闭该 Issue，并按宿主流程移除临时工作流。此测试验证宿主的 GitHub Issue 创建与通知接收渠道；正式提醒逻辑仍须按上面的 `Check ClipGlanceKit updates` 单独验收。

Kit 发布新版本后，单个宿主的标准升级步骤：

```bash
# 1. 查看 Kit 当前状态与已登记宿主
bash Scripts/kit-status.sh

# 2. 对每个宿主执行一次统一升级和回归（示例：ShotMap）
bash Scripts/kit-host-upgrade.sh \
    --host /path/to/.worktrees/ShotMap-nextframeplayer \
    --env SHOTMAP_NEXTFRAMEPLAYER_PATH \
    --to 0.2.0 --force --write-lock
```

脚本接受 `0.2.0`、`v0.2.0`、`Kit-v0.2.0`（兼容旧标签 `Kit-0.2.0`）或 commit；锁文件统一记录标准版本号。省略 `--to` 时采用宿主所在通道的基线。原生通道只接受批准的原生标签对应提交或该宿主已登记的精确原生快照，并核对兼容引擎目录；`--force` 也不能跨通道或将固定快照降至更早的批准基线。默认使用构建输入与冻结目标完全一致的现有 Kit 工作树，可复用构建缓存；如源码不同或有未提交改动，`--checkout` 将从冻结提交生成独立临时源码快照，共享工作树保持原分支。随后核对旧锁文件、实际 SwiftPM 清单，执行构建与测试，成功后写锁文件。

默认构建和测试均使用 `--disable-sandbox --manifest-cache local`，缓存优先保存在宿主的 `.build/`。宿主可用 `--build-cmd`、`--test-cmd` 指定自己的构建参数和测试命令（包括夹具环境）；`--log` 指定完整本地回归日志。真实媒体测试应提供宿主规定的合成或授权夹具。`--skip-test` 仅用于版本和锁文件校验，不能写版本锁。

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

Kit 公开源码由 [ixiehao/ClipGlance](https://github.com/ixiehao/ClipGlance) 提供，已冻结的 Kit 版本标签采用 `Kit-v` 前缀。新宿主可使用明确 commit revision 的 SwiftPM 远程依赖，并保留 `Package.resolved`（[示例](README.md#swiftpm-接入)）。三款现有宿主继续按已经验收的本地路径和锁文件更新。未来支持 SwiftPM 语义版本范围及远端升级脚本时，采用本规范相同的回归门槛。
