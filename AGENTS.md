# NextFramePlayer 开工入口

先按工作区公用 README 定位规则，再读[项目 README](README.md)和[维护入口](docs/README.md)。

- NextFramePlayerKit 与独立 App 共用一个播放会话，保留现有 MediaPlayback 的受控供应商快照及许可。共同改进核对三个原有播放器的正常入口与[Kit 接入规范](docs/Kit接入与更新规范.md)。
- 可嵌入播放器是核心交付。通用播放、原生画面、寻帧、胶片、手势、字幕与音轨接口保留在 NextFramePlayerKit；独立 App 自己管理窗口和菜单、队列与历史隐私，宿主按自身业务提供回调、语言和偏好。VideoLocatorBridge 保持可选。
- 涉及公共接口、依赖或资源的修改，在独立 SwiftPM 宿主中核验实际调用、同名供应商共存、会话生命周期与语言隔离。项目内部供应商 target 使用专属名称并保持原始源码及许可；接入其他项目时核对其真实业务入口和源/代理时间映射。
- VideoLocatorBridge 仅访问用户主动选择的本地 SQLite 主索引及当前已打开视频。保持 SQLite 只读、短查询事务和按文件身份校验，用户真实库与媒体内容不得用于自动测试。
- 本地验收使用合成或获授权的视频、独立 SQLite 夹具。本地试用包和验证证据留在受控位置，推送、发布及平台设置依据工作区授权规则。
- 按改动范围使用[测试与维护检查入口](docs/TESTING.md#一快速开始)。需全量媒体 QA 时运行 `python3 -B Scripts/verify.py qa`。官网、Kit 维护工具及维护流程变更运行 `python3 -B Scripts/verify.py checks`。定向复测、诊断和只读历史复核按任务使用对应单项入口。依据当次摘要和日志记录通过、失败、跳过及未验证项，宿主业务、实体交互、安装包和实际发行仍按对应专项验收与授权执行。
