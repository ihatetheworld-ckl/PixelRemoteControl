# Antigravity 本轮开发任务

> 历史任务记录。Antigravity 已按用户最新要求停止，由 Codex 直接接手；当前状态见 `docs/DEVELOPMENT_HANDOFF.md`。

用户目标：开发类似 macOS iPhone 镜像的 Pixel 镜像与控制应用；由 Antigravity 执行开发。

工作目录：`PixelRemoteControl/`。

先完整阅读 `plan.md` 和 `PLAN_REVIEW.md`。整体架构获准进入 Phase 0；审查修正优先于原计划有冲突的表述。请直接开始编码和验证，不要仅再次输出计划或要求重复确认。不要调用其他代理；本轮由当前 Antigravity 会话执行。

交付要求：

- 在当前项目内建立 Swift Package（macOS 原生方向）及清晰模块边界，至少交付可运行的离线协议核心和开发用 CLI。
- 按 scrcpy **v5.0.1** 实际源码实现 Codec / Session / Media 增量解析、Device Metadata、Config 合并（连续 Config 按上游使用最新包替换旧包）、基本控制消息序列化。不要套用 4.0 或旧版协议。按审查要求加入长度、截断、分块、未知类型和跨会话污染保护。
- 使用独立固定二进制向量覆盖端序、CONFIG/KEY_FRAME/PTS、所有分割点、旋转、连续 Config、音频禁用与配置错误、非法长度，以及控制消息 UTF-8 字节数和上限。
- 提供只读环境审计及官方依赖锁与本地哈希校验工具。可从官方公开地址下载锁定 server 到项目专用目录；实际下载后计算 SHA-256。不要升级/卸载全局 Homebrew scrcpy 或 ADB，不要 kill-server、remove-all 或修改手机设置。不要自动启动真机投屏或读写手机个人内容。
- 不要把“ACK”解释为目标 App 已粘贴；不要实现默认逐字中文剪贴板自动注入。
- 仅提交真实可运行的最小 CLI/解码脚手架；未实现的实时镜像/硬件解码明确说明，不要用假成功的实现冒充。
- 运行 `swift test` 和相应 build，修复实际失败；测试和工具输出写入 `docs/PHASE0_STATUS.md`，真机数据保留 `Not Tested`。README 给出实际可执行命令。
- 可以为原计划追加明确的审查修订说明，但保留原有路线图与未测试状态；不要删掉关键审查限制。

本机已核查：arm64、macOS 27.2、Swift 6.4.2；`/opt/homebrew/bin/adb` 是 37.0.0，`/opt/homebrew/bin/scrcpy` 是 **4.0**。

上游公布 server SHA-256（还需独立计算）：`764eb6f79811d5211fe9df341120882ba9994c7a61b897d7bf3fb662e53bc536`。

完成后列出改动文件、执行的命令与结果、未完成项。若需要下载或终端执行权限，只在确有阻塞时说明具体动作；不因日常可逆开发步骤停止。
