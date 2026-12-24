# NextFramePlayer 开工入口

先阅读工作区公用 README、[项目 README](README.md) 和 [维护文档](docs/README.md)。

- NextFramePlayerKit 与独立 App 共用一个播放会话，保留现有 MediaPlayback 的受控供应商快照及许可。后续共同改进需要核对三个原有播放器的正常入口。
- VideoLocatorBridge 仅访问用户主动选择的本地 SQLite 主索引及当前已打开视频。保持 SQLite 只读、短查询事务和按文件身份校验，用户真实库与媒体内容不得用于自动测试。
- 本地验收使用合成或获授权的视频、独立 SQLite 夹具。原型应用包和验证产物留在本地，推送、发布及平台设置依据工作区授权规则。
