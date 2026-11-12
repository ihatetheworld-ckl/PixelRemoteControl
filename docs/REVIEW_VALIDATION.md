# 首批实现的独立复核

> 本文件保留首批 8 项测试的历史结果；后续已完成原生应用与更多验证。当前状态请读 [PHASE0_STATUS.md](PHASE0_STATUS.md)。

验证日期：2026-11-12，约 21:38（Asia/Shanghai）。代码由 Antigravity 当前 PixelRemoteControl 会话生成；以下检查由本次审查另行执行。

## 实际验证结果

- Swift Package 构建成功，包含 `PixelMirrorCore`、`pixelmirror-cli` 及 XCTest target。
- `swift test` 执行 **8 项 XCTest，0 失败**。覆盖独立十六进制向量、每个两段切割点与逐字节输入、连续 Config 替换、Session 切换清理、61 位 PTS、非法长度/尺寸、音频错误分支和截断。
- 使用另一份人工构造的 45 字节 H.264 协议向量运行 CLI：退出码 **0**，解析 1 个 Session、1 个 Config、1 个关键媒体帧，Config 与媒体合并后为 5 字节。
- 去掉上述向量最后一个字节后，CLI 退出码 **3**，报告 `Truncated stream`，没有把不完整帧当成成功。
- 官方 `scrcpy-server-v5.0.1` 构件已独立下载并计算 SHA-256，与官方公布的 `764eb6f79811d5211fe9df341120882ba9994c7a61b897d7bf3fb662e53bc536` 一致。下载仅用于审查校验，尚未集成为应用资源。

本机受限环境中，默认 Swift 缓存路径不可写。已成功使用以下命令完成构建和测试，无需修改系统目录：

```sh
env \
  CLANG_MODULE_CACHE_PATH=/private/tmp/pixelmirror-review-module-cache \
  SWIFTPM_MODULECACHE_OVERRIDE=/private/tmp/pixelmirror-review-module-cache \
  swift test --disable-sandbox \
  --scratch-path /private/tmp/pixelmirror-review-build \
  --cache-path /private/tmp/pixelmirror-review-cache
```

`--disable-sandbox` 只涉及 SwiftPM 的构建子进程沙盒，未修改 macOS 或 Antigravity 的系统权限配置。测试没有外部包依赖，没有连接/操作手机。

## 当前交付边界

这批是**离线协议核心和检查工具**，不等于 Phase 0 全部完成，更不等于已可使用的镜像 App。

- 已实现：Codec / Session / Media 增量解析、H.264/H.265 最新 Config 前置合并、基础架构协议边界、离线 CLI 与测试。
- 后续 Phase 0 项目：64B Device Metadata、控制消息序列化、环境审计与依赖锁/校验工具、原生解码与测量脚手架。
- 后续实现还需关注：CLI 目前一次性读取整个文件，长时间录制流应改为分块读取，避免内存随文件大小增长；这不影响上述短向量测试结果。
- ADB 隧道、连接状态机、原生画面/音频、键鼠控制、无线配对、正式 UI 和发行打包尚未交付。
- Pixel 真机兼容性、首帧时间、旋转显示、中文输入、端到端延迟、CPU/GPU/内存与功耗：全部 **`Not Tested`**。

架构问题与证据见项目根目录 `PLAN_REVIEW.md`。
