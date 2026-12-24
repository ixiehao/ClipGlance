# NextFramePlayer

**快速浏览视频，精确找到画面。** 这是基于 MediaPlayback 的 macOS 原生播放器原型。使用 SwiftUI、AppKit 和 AVFoundation，打开本地视频无需另装解码工具。

## 原型功能

- Finder「打开方式」、拖入视频、⌘O，并浏览同目录或手动添加到播放列表的上一个或下一个视频。
- 以黑色视频画布和影院式深色控制栏为主体，播放列表和标记页收纳在可隐藏的侧栏。
- 视频画面、胶片条或进度轨上用鼠标滚轮、触控板滑动浏览，Option 微调。
- 全片胶片预览、精简进度轨、点击或拖动定位、±5 秒、逐帧、播放暂停、音量、倍速和原生全屏。
- 点击时间码输入目标时间，或复制已确认的时间码。
- 可选连接 VideoLocator 的主数据库，在当前视频时间轴和标记面板显示、筛选及点击标签标记。
- `NextFramePlayerKit` 可由其他 SwiftPM 项目嵌入，`VideoLocatorBridge` 可独立选择使用。

原型部署目标 macOS 13+，支持跟随系统、手动切换简体中文和英文。当前格式范围由 macOS AVFoundation 的实际解码能力决定。H.264、HEVC、VFR、长 GOP 和 4K 的本地合成素材可用 [兼容矩阵](docs/TESTING.md) 验证，HDR、实际复杂素材及 Intel 实机仍需补测。

## 打开和操作

| 操作 | 作用 |
| --- | --- |
| ⌘O | 打开视频 |
| Space | 播放/暂停 |
| ← / → | 后退/前进一帧（支持逐帧的媒体） |
| Shift + ← / → | 前后移动五帧 |
| 鼠标滚轮 / 触控板双指滑动 | 上前、下后；右前、左后 |
| Option + 滑动、拖动 | 更细定位 |
| ⌘[ / ⌘] | 上一个/下一个视频 |
| ⌃⌘F | 全屏幕 |
| ⌥⌘S | 显示 / 隐藏侧栏 |
| ⌥⌘F | 显示 / 隐藏胶片预览条 |
| ⌥⌘L | 显示 / 隐藏播放列表 |

单击视频画面可播放或暂停，双击切换全屏。播放中滚动或拖动，结束后恢复之前的播放状态。暂停中定位则保持暂停。标记点击结束后停留在目标时间点。源视频保持只读。

「视图」菜单统一控制侧栏、胶片预览条、播放列表、标记面板和全屏。隐藏胶片条仍有可拖动的进度轨。全屏播放时控件随指针出现，暂停或定位时保持可用。「语言」菜单即时切换界面语言。

## VideoLocator 标签

打开视频后，从「文件 → 标记数据 → 连接标记数据库…」选择素材库根目录中的 `VideoLocator.catalog.sqlite3`，也可从侧栏的标记页连接。有效标记在时间轴上以小标记呈现，标记页列出标签及其时间。用标签菜单勾选要显示的标签，或者在「视图」菜单隐藏时间轴标记。刷新从当前数据库重新读取，断开清除本次连接。

连接使用 SQLite 只读模式。根据素材库目录、视频相对路径及文件身份核对当前视频，时间戳元数据变化时只验证当前已打开文件的 SHA-256。仅读取匹配视频的有效时间标记。索引失效、无法访问、处于写入状态或没有匹配记录时，可继续正常播放。首版适配 VideoLocator 当前 v1 每库主索引，随子目录保存的 `VideoLocator.sqlite3` 恢复备份属于后续支持范围。数据库连接在当前运行会话内有效。

## 开发与本地试用

从本目录执行。已验证工具链为 Xcode 27.2、Swift 编译器 6.4.2，包清单为 Swift tools 5.9，使用 Swift 5 语言模式。无外部 SwiftPM 依赖。

```sh
bash Scripts/make-fixtures.sh
NEXTFRAMEPLAYER_TEST_VIDEO="$PWD/.build/qa-fixtures/h264-640x360-30fps-12s.mp4" swift test --disable-sandbox
bash Scripts/check-compatibility.sh
bash Scripts/build-app.sh arm64
bash Scripts/build-app.sh x86_64
```

夹具脚本生成无声合成视频。不设置 `NEXTFRAMEPLAYER_TEST_VIDEO` 时原生媒体集成测试会跳过。打包脚本在 `dist/<架构>/` 生成本地原型 `.app`，使用 ad-hoc 签名。当前为受控本地试用版本，未公证。技术说明和宿主接入示例见 [开发文档](docs/README.md)，可复现验收见 [TESTING](docs/TESTING.md)，共享代码和图标许可见 [NOTICE](NOTICE.md)。
