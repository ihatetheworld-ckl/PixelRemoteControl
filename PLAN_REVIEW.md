# plan.md 审查与 Phase 0 开发约束

审查日期：2026-11-12。对象：仓库中的 v2.1 计划。结论：架构方向可进入 Phase 0，但不能把“终审版”当作全部事实已经验证。以下修正优先于原计划的冲突表述；真机指标继续为 `Not Tested`。

## 已核实的基础

- 官方确有 [scrcpy v5.0.1](https://github.com/Genymobile/scrcpy/releases/tag/v5.0.1)，对应短提交 `a60891a`。视频 Session Packet、CONFIG/KEY_FRAME 位及 64B 设备元数据方向正确。
- 原生 SwiftUI/AppKit + scrcpy-server + 可切换官方子进程的路线适合本项目。子进程回退是独立窗口，不能算作已经完成原生嵌入镜像。
- 当前目录起初只有 `plan.md`，尚无实现。当前主机为 Apple Silicon、macOS 27.2、Swift 6.4.2；已有 ADB 37.0.0 / 协议 1.0.41，但 Homebrew scrcpy 为 **4.0**，不能拿来冒充 5.0.1 基准。
- 官方 Release API 给出的 `scrcpy-server-v5.0.1` SHA-256 为 `764eb6f79811d5211fe9df341120882ba9994c7a61b897d7bf3fb662e53bc536`；审查时已独立下载至 `/private/tmp/pixelmirror-scrcpy-server-v5.0.1` 并用 `shasum -a 256` 计算，结果匹配。临时目录不应作为应用运行时依赖。

## 必须修正的问题

### 1. P1：剪贴板 ACK 不证明目标 App 已粘贴

原计划 3.6 / 第 223 行声称等待 ACK 即可“彻底消除”连续中文输入的覆盖竞态。实际 `Controller.setClipboard()` 先写剪贴板，再以 `Device.INJECT_MODE_ASYNC` 注入粘贴键，随后立即发 ACK；甚至写入结果为 false 时也可能发送 ACK。ACK 只能用于协议请求关联，不能当成粘贴成功、文本已被目标 App 消费的确认。

修正：保留 sequence、超时和队列，但取消可靠性绝对承诺。Mac 原生中文输入先作为实验性或显式粘贴功能；不要每个 IME commit 都无条件自动覆盖剪贴板。可靠中文交互优先验证 UHID + 手机输入法；慢速 App 连续提交、粘贴被禁、ACK 丢失和写入失败均列入真机验收。不要用另一个固定延时声称解决问题。

证据：[Controller.java v5.0.1 的 setClipboard](https://github.com/Genymobile/scrcpy/blob/v5.0.1/server/src/main/java/com/genymobile/scrcpy/control/Controller.java)。

### 2. P1：禁止显式 kill-server 还不足以保证共存

3.1 没写清“发现已有 Server，但找不到匹配客户端”的分支。AOSP 客户端遇到 Server 协议版本不匹配时会自行调用 `adb_kill_server()` 再启动，即使本应用从未传过 `kill-server` 参数。

修正：先通过不启动进程的 socket 查询 `host:version`，完整处理 `OKAY`/`FAIL`、长度前缀、短读和超时，再读取各候选二进制的 `adb version`。发现不匹配或无法确认兼容性时阻止有副作用的调用并给出诊断；不得盲目试跑 `devices` / `start-server` / scrcpy。所有子进程明确使用同一个已选 ADB 及 Server 地址，防止环境变量带偏。协议版本相同不代表具备新 mDNS 命令，应单独探测能力。初版无需用独立端口抢占 USB 设备。

证据：[AOSP adb_client.cpp 的 __adb_check_server_version](https://android.googlesource.com/platform/packages/modules/adb/+/refs/heads/main/client/adb_client.cpp)。

### 3. P1：SCID 隔离不了同一手机的全局设置

SCID、JAR 名和隧道隔离正确，但 `stay_on_while_plugged_in`、`screen_off_timeout` 和物理显示电源属于设备全局状态。两个实例各自保存/恢复旧值，仍会互相覆盖。`CleanUp` 也只是在进程退出等前提下尝试恢复，不能保证手机断电、系统杀进程或网络假死后都在 2 秒内成功。

修正：默认只开 `keep_active`，不改全局超时/充电设置；对本应用内同设备只允许一个控制会话，并说明外部 scrcpy 仍可能争用屏幕电源。2 秒作为待实测目标，分正常关闭、拔线、弱网半开、宿主崩溃分别记录结果。

证据：[CleanUp.java v5.0.1](https://github.com/Genymobile/scrcpy/blob/v5.0.1/server/src/main/java/com/genymobile/scrcpy/CleanUp.java)。

### 4. P1：补齐失败、取消和远端进程退出的所有权

3.2 的 100 次重试不约束单次 connect/read，reverse accept 和 metadata read 也可能无限阻塞；杀掉 Mac 上的 adb 客户端不等同于已经杀掉手机 app_process。

修正：每步及整个握手均有 deadline；监听、accepted socket、半成品 JAR、精确隧道规则和本地子进程必须由 session 持有并在失败/取消时统一、幂等清理。仅清理本会话已拥有的资源；不使用 remove-all、pkill app_process。forward 使用 no-rebind 或动态端口分配并记录实际端口。需要远端终止时只能在核实 PID 和会话身份后针对性处理，不能对全局进程名发信号。设备级操作带 serial；`version`、`devices`、`pair` 等 host 操作按各自语法处理。

### 5. P1：协议解析必须有内存边界与独立向量

现计划只覆盖正常帧，缺少不可信长度、流截断和 Session 切换清状态规则。

修正：显式状态机处理半包/粘包；媒体 payload 设置可配置上限（例如初版 16 MiB，这是客户端防御值，不是上游协议固定上限）。拒绝超大帧、溢出和零尺寸；EOF 未完成包需报错；音频拒绝 Session Packet；未知 codec 给出不支持错误；Session 变更清掉上一会话的 Config。经进一步核对官方 `packet_merger.c`，连续 Config 使用**最新包替换旧包**，然后仅前置到下一个媒体包并清空；不要累积不同代次的配置。配置缓存也须有上限。

控制消息精确遵循官方字节布局；UTF-8 长度按字节计算，不能截断半个字符。5.0.1 官方 `INJECT_TEXT` 上限为 300 字节，剪贴板为 `256 KiB - 14` 字节。测试应使用独立固定十六进制向量、每个切割点、随机分块和恶意长度，而非仅测自己的编码器/解码器互相吻合。

证据：[Streamer.java](https://github.com/Genymobile/scrcpy/blob/v5.0.1/server/src/main/java/com/genymobile/scrcpy/device/Streamer.java)、[packet_merger.c](https://github.com/Genymobile/scrcpy/blob/v5.0.1/app/src/packet_merger.c)、[control_msg.c](https://github.com/Genymobile/scrcpy/blob/v5.0.1/app/src/control_msg.c)、[control_msg.h](https://github.com/Genymobile/scrcpy/blob/v5.0.1/app/src/control_msg.h)。

### 6. P2：解码、排队与渲染的职责需要写清

VideoToolbox 输出的 CVPixelBuffer 可封装为未压缩 CMSampleBuffer 交给 AVSampleBufferDisplayLayer；不要同时把已手动解码的路径当作又提交压缩数据的第二次解码。选定一条最小路径，保留有界队列、背压/丢帧策略、显示失败后的 flush/recover、旋转重建时的旧回调代次隔离。os_signpost 的 decode/submit 耗时不能叫实际屏幕显示耗时或端到端延迟；后者保留相机实测。

### 7. P2：工具获取和发行许可不能只写“合规”

采用外部 ADB 的初版策略合理。不要自动安装/升级全局 Homebrew 工具或替换现有 scrcpy 4.0。5.0.1 放项目专用工具目录，客户端和 server 一并校验版本及哈希。`adb` 的 SDK 许可与 scrcpy、FFmpeg、SDL 的具体构建许可分别列出来源和待核项；计划中的法律结论需在发行前对具体产物再次核对，不能仅凭架构文字宣称完成。公证、Developer ID 和实际分发尚未实施。

### 8. P2：明确产品边界并收紧首版

首版聚焦一台 Pixel、USB、H.264、视频与基本控制。无线、音频、通知、跨品牌分别按后续阶段交付。Pixel 的调试授权、解锁、受保护内容与 Android 权限限制需实测并如实展示；不能承诺完全复制苹果的锁屏镜像、系统授权或通知行为。二维码配对后须关联目标设备，不能连接看到的任意 connect 广播。Ping 失败或 timeout 不能直接证明 AP 隔离。

## 本轮允许进入的开发范围

1. 建立可编译的 Swift Package 和简洁 README，保留 `MirrorSessionBackend` 边界。
2. 完成有边界的离线协议解析、H.264/H.265 Config 合并、控制消息序列化及实质性测试。
3. 增加只读环境审计、依赖锁文件及校验命令，不触发已有 ADB 重启，不升级全局工具。
4. 最小原型只交付确实能执行的部分。未接入真机/解码器的地方明确标注，不能用返回固定成功的 stub 宣称完成镜像。
5. 写出实际 `swift test` 结果和 Phase 0 记录；没有证据的真机功能、延迟、CPU/功耗继续 `Not Tested`。
6. 不直接跳过 Phase 0 发布正式版；后续真机测试需要选择明确设备，并使用真实测量数据。
