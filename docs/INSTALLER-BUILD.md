# 安装包构建（DMG）

`Scripts/package-dmg.sh` 生成可直接拖入「应用程序」的磁盘映像，`build-info.json` 记录当次来源（源码提交、是否脏树、工具链版本）。同一源码与工具链下，**应用包逐字节一致**；**DMG 镜像不保证字节级一致**，每次构建的 SHA-256 都会变。实测范围与依据见下文[可复现性：已验证到什么程度](#可复现性已验证到什么程度)。

## 前置条件

| 项目 | 要求 |
| --- | --- |
| macOS | 13 或更新（实际构建在 macOS 27.3 arm64 完成） |
| Xcode / Swift | Xcode 27.2、Swift 6.4.2 |
| Python | 3.10 或更新（脚本在 `.build/dmg-tools` 建独立 venv） |
| dmgbuild | `Scripts/dmg-requirements.txt` 固定 `dmgbuild==1.6.7`、`ds-store==1.3.3`、`mac-alias==2.2.3` |
| 磁盘工具 | 系统自带 `hdiutil`；原子发布用 Darwin 的 `renamex_np(RENAME_EXCL)` |

dmgbuild 1.6.7 是第一个不再写入过时 `pBBk` 书签的版本；升级时要重新跑一遍布局校验，`Scripts/verify_dmg_layout.py` 会直接断言这一点。

## 构建

```sh
bash Scripts/package-dmg.sh                    # 两个架构都做
bash Scripts/package-dmg.sh --arch arm64       # 只做 Apple 芯片
bash Scripts/package-dmg.sh --preflight-only   # 只检查版本号、最低系统与目标路径
bash Scripts/package-dmg.sh --output-dir /path # 改输出根目录
```

输出在 `dist/`：

```
dist/NextFramePlayer-0.1.0-Mac-AppleSilicon/
├── NextFramePlayer-0.1.0-Mac-AppleSilicon.dmg
├── NextFramePlayer-0.1.0-Mac-AppleSilicon.dmg.sha256
├── NextFramePlayer.app
├── NextFramePlayer.app.dSYM
└── build-info.json
```

命名遵循 `产品名-版本-平台[-设备].扩展名`：`Mac-AppleSilicon` / `Mac-Intel`。`.sha256` 文件名是完整包名加 `.sha256`，内容同样以包名开头，可用 `shasum -a 256 -c` 直接校验。

脚本拒绝覆盖已存在的目标目录；并发运行由 `.build/package-dmg.lock` 拦截，锁里的 pid 已退出时自动判定为陈旧锁。

## 脚本做了什么

1. `bash Scripts/build-app.sh <arch>` 复用既有打包配方：写入 `Info.plist`、`AppIcon.icns`、资源 bundle、三份许可证，strip 后 ad-hoc 签名。
2. `ditto` 到暂存目录，`xcrun dsymutil` 单独产出 dSYM（不进 DMG，按公用规范单独存档）。
3. `lipo -archs` 必须等于目标架构，否则中止；随后 `codesign --verify --deep --strict`。
4. 在 `.build/dmg-tools` 建 venv 并安装固定版本 dmgbuild。
5. `swift Scripts/create-dmg-background.swift` 按架构生成 960 × 600 安装指导背景。
6. `dmgbuild` 生成 UDZO / HFS+ / 压缩级别 9 的镜像，同步写入 `.DS_Store`（不依赖 Finder GUI）。
7. `hdiutil verify`，只读挂载到新临时目录，跑 `Scripts/verify_dmg_layout.py`。
8. 在挂载点上复核签名、架构与 `NextFramePlayer-MIT.txt` 存在。
9. 卸载、写 `shasum -a 256`、写 `build-info.json`，最后用 `RENAME_EXCL` 原子发布目录。

## 背景图

设计源与导出是同一个脚本：`Scripts/create-dmg-background.swift`。

```sh
swift Scripts/create-dmg-background.swift /tmp/bg.png arm64
```

- 墨底 `#12161C`，一条琥珀短线 `#E6A64E` 作为结构线，右下琥珀 bloom。
- 标题 NextFramePlayer，副题与三行拖拽说明（英 / 中 / 日），底部标注架构、最低系统与「ad-hoc signed, not notarized」。
- `arch` 参数决定底部兼容性文案：`Apple Silicon · macOS 13 or later`、`Intel · macOS 13 or later`、`universal · Apple Silicon / Intel · macOS 13 or later`。
- 琥珀与纸白的对比只有 1.92:1，因此两者不直接相邻，靠墨底缝隙分离——改版时保持这个结构，不要为了「更亮」把琥珀文字放到白底上。
- Finder 图标下方的文件名由系统绘制，浅色模式为深色文字、深色模式可为浅色文字。两个名称区域使用显式 sRGB `#767676` 中灰色底面，实测与黑、白文字分别为 4.62:1 和 4.54:1。安装包构建时对挂载后的背景执行 `Scripts/verify-dmg-label-contrast.swift`。

背景是 Finder 图标视图的窗口背景，由 `.background.png` 别名引用。别名身份（卷名 + 节点 ID）在挂载后会变，`verify_dmg_layout.py` 校验的是「别名指向的节点就是 `.background.png`」，而不是写死的编号。

## 布局不变量

改 `Scripts/dmg-settings.py` 或换 dmgbuild 版本后，`Scripts/verify_dmg_layout.py` 必须仍然通过。它断言：

| 项 | 期望值 |
| --- | --- |
| 视图 | icon view，无工具栏 / 侧栏 / 状态栏 / 路径栏 / 标签页 |
| 窗口 | `{{160, 120}, {960, 600}}`，与背景图尺寸一致 |
| 背景 | `backgroundType` 为 2，别名指向 `.background.png` |
| 图标尺寸 | 128 |
| 应用位置 | `Iloc` 为 `(260, 298)` |
| Applications 位置 | `Iloc` 为 `(700, 298)` |
| Applications | 符号链接，`readlink` 为 `/Applications` |
| 书签 | 不含 `pBBk` |

应用图标与 Applications 快捷方式必须落在背景图的箭头两端；背景图、`window_rect`、`icon_locations` 三者要一起改，不能只改其中一个。

## 交付前核对

```sh
hdiutil attach "dist/NextFramePlayer-0.1.0-Mac-AppleSilicon/NextFramePlayer-0.1.0-Mac-AppleSilicon.dmg"
codesign --verify --deep --strict --verbose=2 "/Volumes/NextFramePlayer 0.1.0 arm64 Installer/NextFramePlayer.app"
lipo -archs "/Volumes/NextFramePlayer 0.1.0 arm64 Installer/NextFramePlayer.app/Contents/MacOS/NextFramePlayer"
defaults read "/Volumes/NextFramePlayer 0.1.0 arm64 Installer/NextFramePlayer.app/Contents/Info" CFBundleShortVersionString
shasum -a 256 -c "dist/NextFramePlayer-0.1.0-Mac-AppleSilicon/NextFramePlayer-0.1.0-Mac-AppleSilicon.dmg.sha256"
hdiutil detach "/Volumes/NextFramePlayer 0.1.0 arm64 Installer"
```

新品牌本地包卷名为 `ClipGlance <版本> <架构> Installer`，应用包为 `ClipGlance.app`。上面的 0.1.0 命令对应历史安装包。

再把应用拖进「应用程序」实际启动一次，确认能打开视频、胶片条出现。`spctl -a` 在本机可能因安全评估被覆盖而返回 `override=security disabled`，不能当作公证或 Gatekeeper 放行证据；对外只写 ad-hoc 签名、未公证。

## 可复现性：已验证到什么程度

**应用包逐字节一致（已验证）。** 2026-12-26 在 `b782174` 工作树连续两次运行 `bash Scripts/package-dmg.sh --arch arm64`：两份产物里的 `NextFramePlayer.app` 内全部文件哈希相同（应用包与 dSYM 逐文件一致）；把重建的 `NextFramePlayer.app` 与已发布 arm64 DMG（SHA-256 `53ba8db1…5c`）只读挂载出的 `NextFramePlayer.app` 比较，35 个文件也逐一相同。`b782174`、`5597e9d` 与标签 `v0.1.0-beta.1` 指向的 `839b0ff` 都没有改动应用构建输入（`5597e9d` 只新增 `Scripts/` 制包脚本，`7a175b5` 与 `b782174` 只改官网、README 与文档），所以 `.app` 与 `dSYM` 可由公开源码复现。

**DMG 镜像不保证字节级一致（实测）。** 上述两次构建的 DMG SHA-256 分别是 `2c71cf1a…f4` 与 `c80850b5…43`，也都不同于已发布镜像的 `53ba8db1…5c`。只读挂载后逐文件比较，差异只有两处：

- 卷内文件与目录的修改时间随构建时刻变化；
- `.DS_Store` 的别名书签记录了 `.background.png` 在新建成卷里的节点 ID，每次建卷分配不同（两次构建的 16,388 字节中仅 8 字节不同）。

其余文件（`NextFramePlayer.app`、`.background.png`、`.VolumeIcon.icns`、`Applications` 符号链接）内容完全一致；问题不在 `dmgbuild` 版本，而在 HFS+ 卷本身每次都带新的时间戳与节点号。

**对外口径。** 只声称「应用内容由同一源码与同一工具链复现」；每个 DMG 的完整性以随包发布的 `.dmg.sha256` 为准，追溯以 `build-info.json` 里的 `source_commit`、`source_dirty` 和工具链版本为准，再配合发布标签与制包提交。不要声称 DMG 的 SHA-256 可跨构建复现。

## 已知限制

- Intel 包能交叉编译、签名并通过上述全部结构与签名校验，但从未在 Intel 实机运行过。发布说明必须保留这句话。
- 卷文件系统固定 HFS+：`.DS_Store` 的图标视图布局依赖它，改成 APFS 会让 Finder 忽略布局。
- dSYM 只留在 `dist/`，不进镜像，也不随 Release 发布；需要符号化时从同一提交重建。

## NextFramePlayer 0.2.0 独立兼容引擎附件

主程序 ZIP 内置原生播放和兼容播放入口。首次使用兼容播放时可按需下载对应架构引擎，或离线选择解压后的引擎目录。应用显示附件大小和下载进度，支持取消及失败重试；下载 ZIP 的大小和 SHA-256 由签名主程序资源固定，安装后继续使用原有签名与运行时清单校验。主程序可离线启动并使用系统播放器。

`Scripts/package-split-release.py` 从已有双架构验收归档提取已签名引擎与精确对应源码，接受两个架构的 Release 产品目录，生成两个主程序 ZIP、两个兼容引擎 ZIP、一个双架构共享源码 ZIP 和 SHA-256 文件。主程序 ZIP 上限为 2,000,000 字节。完整引擎和源码下载量另计。`--sign-identity` 选择正式签名身份，后续对实际 ZIP 执行公证及应用票据附加。

正式发行时公开主程序、引擎附件和 `NextFramePlayer-0.2.0-CompatibilitySource.zip` 于同一版本下载页，保持源码免费提供。源码附件内含两架构构建配置、原始归档、补丁、构建工具、许可证和原有重建及 LGPL 库替换说明；各引擎和主程序内均提供离线许可证及同版本下载位置。应用内「关于 → 许可与致谢」提供源码下载入口。参见 [FFmpeg 许可合规清单](https://www.ffmpeg.org/legal.html) 和 [GNU LGPL 2.1](https://www.gnu.org/licenses/old-licenses/lgpl-2.1.html)。

Build 21 的独立引擎和源码沿用同一版本已公证附件。可使用 `Scripts/package-split-release.py --reuse-attachments <Build18 最终附件目录>` 生成新主程序 ZIP 公证提交；主程序票据装订后，`Scripts/package-split-dmg.sh <arch> <已公证 App> <output.dmg> <Developer ID>` 使用现有安装背景、Finder 布局与 Applications 快捷方式生成签名 DMG。最终 DMG 公证并附加票据后，验证实际挂载布局、签名、架构和应用附件元数据。设置页顶部「兼容播放引擎」提供状态、下载及本地 ZIP/目录安装；帮助菜单的「检查依赖…」打开状态区，并提供引擎安装。第三方源码从「关于 → 开源许可证」一键获取或导入本地 ZIP；普通播放无需源码。

Build 24 在「设置 → 播放组件」提供兼容引擎卡片，原生解码优先，正常打开视频时按需自动回退至兼容引擎，沿用主播放器。引擎及源码均由主程序签名资源中的附件大小与 SHA-256 固定，一键取得后验证，再分别在应用支持目录中安装或解压。安装期间卡片显示进度、取消、错误与重试；已验证的本地 ZIP 可直接导入。源码只解压供查看，不执行其中的构建脚本。
