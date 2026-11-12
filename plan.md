# Pixel Mirroring for macOS — 开源项目架构设计与工程实施计划 (v2.1 终审修订版)

> **2026-11-12 审查补充**：总体架构可进入 Phase 0，具体问题、源码证据与开发约束见 [PLAN_REVIEW.md](PLAN_REVIEW.md)，其修正优先于本文冲突表述。尤其不能把剪贴板 ACK 当成目标 App 已完成粘贴的确认，不能仅靠禁止显式 `kill-server` 保证共享 ADB 不被客户端重启，也不能把 SCID 隔离等同于手机全局设置隔离。实际首批验证及尚未完成项见 [docs/REVIEW_VALIDATION.md](docs/REVIEW_VALIDATION.md)。全部未经真机测量的指标仍为 `Not Tested`。

## 项目定位与目标声明

- **最终目标**：开发一款开源、macOS 原生、无需 Root、尽可能接近苹果 macOS「iPhone 镜像 (iPhone Mirroring)」使用体验的 Android 桌面投屏与控制软件，**优先深度适配 Google Pixel 系列**，同时兼容主流 Android 设备（Android 11+）。
- **核心架构准则**：
  1. **严格区分「已验证事实（含源码级核查）」、「合理架构设计」与「尚待实测假设」**：拒绝将未经真机实测的指标写为既定事实；未获取真实测量数据前一律标记为 **`Not Tested`**。
  2. **先基准验证（Phase 0），后正式编码**：保留 Phase 0 ~ Phase 4 演进路线、`MirrorSessionBackend` 双轨架构（Swift 原生 `VideoToolbox`/`AVSampleBufferDisplayLayer` 主航道 + 官方 `scrcpy` 子进程基准与回退通道）以及 `scrcpy v5.0.1` 版本强锁定设计。
  3. **宿主机生态友好**：与用户 Mac 上的 Android Studio、命令行 `adb` 及其他 `scrcpy` 实例和平共存，不抢占、不误杀全局 ADB 会话，不强制篡改系统输入法与用户剪贴板。

---

## 一、事实、设计与待验证假设的边界界定

| 维度 | 已验证事实 (Verified Facts — 基于 `scrcpy v5.0.1` 源码与 Android 规范) | 合理架构设计 (Architectural Design) | 尚待实测假设 (Hypotheses for Phase 0 — 当前状态: `Not Tested`) |
| :--- | :--- | :--- | :--- |
| **底层协议与版本锁定** | 1. 官方 `Genymobile/scrcpy` 锁定目标版本为 `v5.0.1`（commit `a60891a`）。<br>2. `Options.java:337` 强制校验首个参数 `clientVersion.equals(BuildConfig.VERSION_NAME)`，客户端与服务端版本不一致会立即抛出 `IllegalArgumentException` 退出。<br>3. `Server.java:53` 要求 `CLASSPATH` 的第一项必须是 `scrcpy-server.jar` 的绝对路径，供 `CleanUp` 进程读取与自清理（`unlinkSelf()`）。 | 严格锁定单一经过验证的 `scrcpy-server` (`v5.0.1`) 并校验 SHA-256；禁止混用不同版本的客户端与服务端协议。 | `scrcpy v5.0.1` 在目标 Pixel 真机（Android 14~17）各分辨率与编码格式下的长期运行稳定性（`Not Tested`）。 |
| **连接隧道与并发隔离** | 1. 官方 `scrcpy` (`server.c:636`, `DesktopConnection.java:64`) 默认优先采用 **`adb reverse`（宿主机监听，手机主动连接）**，仅在 reverse 失败或显式指定时回退至 **`adb forward`（手机监听，宿主机连接）**。<br>2. 使用 31-bit 非负随机数 `scid` 命名抽象 Socket (`scrcpy_%08x`)。<br>3. Socket 严格按 **`video` -> `audio` -> `control`** 顺序建立；仅在 `tunnel_forward=true` 时于首个 Socket 发送 1 字节 `0x00` dummy byte；首个 Socket 随后发送 64 字节设备名。<br>4. 全部 Socket 建立后**立即移除 ADB tunnel**（`server.c:725`）。 | 完整复刻官方 `reverse` 优先、`forward` 回退的状态机、随机 `scid`、Socket 顺序、64 字节 Device Meta 解析及隧道即时清理机制；对 `control` Socket 开启 `TCP_NODELAY`。 | 无线高丢包或弱网环境下 `reverse` 与 `forward` 握手耗时的实测差异（`Not Tested`）。 |
| **v5.0.1 视频与音频流协议** | 核查 `Streamer.java` 与 `demuxer.c` 源码：<br>1. 音视频流各自先发送 **4 字节大端 `codec_id`**（若为 `0` 表示设备禁用该流，客户端应继续仅视频投屏；若为 `1` 表示配置错误需终止）。<br>2. 视频流在每个编码会话开始（首次启动、设备旋转、折叠屏切换、尺寸重置）时发送 **12 字节 Session Packet**（首字节 MSB `header[0] & 0x80 != 0`，含 `client_resized` 标志、`u32 width`、`u32 height`，**无 Payload**）。<br>3. 媒体帧与配置包均为 **Media Packet**（首字节 MSB 为 `0`）：含 12 字节帧头（Bit 62 为 `CONFIG` 标志，Bit 61 为 `KEY_FRAME` 标志，低 61 位为微秒级 `PTS`，后 4 字节为 `packet_size`）+ Payload。<br>4. H.264/H.265 的 Config Packet 需与紧随其后的首个媒体帧合并（`sc_packet_merger`）。 | 严格按照 `v5.0.1` 的 `Codec Header (4B)` -> `Session Packet (12B)` -> `Media Packet (12B + Payload)` 状态机编写解复用器（Demuxer）；收到新 Session Packet 与 Config Packet 时重建 `CMVideoFormatDescription` 并更新窗口宽高比。 | Swift `VTDecompressionSession` + `AVSampleBufferDisplayLayer` 在连续快速横竖屏切换收到新 Session Packet 时的重建耗时与内存表现（`Not Tested`）。 |
| **无线连接、mDNS 与安全边界** | 1. Android 11+ TLS 无线调试基于 SPAKE2 配对（`_adb-tls-pairing._tcp`）与 TLS 连接（`_adb-tls-connect._tcp`）。<br>2. **AP 隔离（Client Isolation）会在二层/三层阻断同一 Wi-Fi 下设备间的任何直接单播与组播通信，`adb tcpip 5555` 同样无法绕过 AP 隔离**（AP 隔离下仅能使用 USB 有线连接）。<br>3. `adb tcpip 5555` 为未加密明文传统连接，仅适用于“路由器过滤了 mDNS 组播但允许局域网 TCP 单播互通”的可信网络。 | 默认仅使用 Android 11+ TLS 无线调试（支持扫码配对与配对码配对，以及 mDNS 被过滤时手动输入 TLS 无线调试的 `IP:Port`）；传统 `adb tcpip 5555` 降级为需用户明确确认风险的可信局域网应急选项。 | 不同路由器设置与 Mac 睡眠唤醒后 TLS 无线调试端口变更的自动重连耗时分布（`Not Tested`）。 |
| **防休眠与屏幕电源状态** | 1. 核查 `Controller.java:258` 与 `Device.java:99`：`scrcpy v5.0.1` 原生提供 `keep_active=true` 参数，服务端每 `4000ms` 调用 `PowerManager.userActivity(displayId)` 重置系统休眠计时器，对 USB 和未插电 Wi-Fi 均有效且不干扰前台应用。<br>2. `SC_CONTROL_MSG_TYPE_SET_DISPLAY_POWER` (`on=false`) 仅关闭物理面板显示，手机仍处于已解锁状态。 | 直接启用 `scrcpy-server` 的 `keep_active=true`（及可选 `screen_off_timeout`），**严禁使用周期性模拟触控或注入 `KEYCODE_WAKEUP` 按键**；断开连接时由 `CleanUp` 进程默认自动恢复物理屏幕亮起，不强制锁屏。 | 各 Android 版本与 OEM ROM 对 `PowerManager.userActivity(displayId)` 反射调用的权限兼容性（`Not Tested`）。 |
| **中文输入与剪贴板控制** | 1. `INJECT_TEXT` 仅支持可通过虚拟键盘字符映射表分解的字符（主要为 ASCII），不支持直接注入中文。<br>2. `Controller.java:715` 中 `SET_CLIPBOARD` 支持 64-bit `sequence` 与 `DeviceMessage.TYPE_ACK_CLIPBOARD` 确认。<br>3. 固定延时（如 `300ms`）自动回写旧剪贴板会与慢速应用的 `KEYCODE_PASTE` 处理产生竞态条件。 | 1. **禁止在窗口获焦时默认强制切换用户的 macOS 系统输入法**。<br>2. 提供 UHID 物理键盘模式与 Mac 原生输入法（基于 `SET_CLIPBOARD` + `sequence` 确认）双模式；**取消固定 `300ms` 剪贴板自动恢复机制**，改为显式告知或由用户可控触发。 | 在主流中文应用与安全输入框中，UHID 模式与剪贴板粘贴模式的实际可用性与边界限制（`Not Tested`）。 |

---

## 二、总体系统架构与双轨回退设计

系统通过 `MirrorSessionBackend` 协议解耦上层 SwiftUI 交互与底层流媒体引擎，支持 **Native Stream Backend（正式目标）** 与 **Subprocess Fallback Backend（Phase 0 基准与故障安全回退）**：

```mermaid
flowchart TB
    subgraph UI_Layer["macOS 表现与交互层 (SwiftUI + AppKit)"]
        Window["Bezel Window / MenuBarExtra\n(圆角外框 / 悬停导航栏 / 状态诊断面板)"]
        InputRouter["Input & IME Router\n(触控 / 滚轮 / UHID / NSTextInputClient)"]
    end

    subgraph Core_Layer["核心会话与 ADB 协调层 (Swift Concurrency)"]
        ADBCoord["ADB Server Coordinator\n(复用 5037 守护进程 / 版本兼容检查 / 严禁全局 kill-server)"]
        PairingMgr["TLS Wireless Pairing & Connection FSM\n(QR Pairing / mDNS / 手动 TLS IP:Port / 应急 TCP)"]
        TunnelMgr["Scrcpy Tunnel & Lifecycle Manager\n(31-bit SCID / Reverse 优先 & Forward 回退 / 即时移除 Tunnel)"]
        BackendSwitch{"MirrorSessionBackend\n渲染引擎路由"}
    end

    subgraph Native_Backend["主航道：Native Stream Backend (v5.0.1 严格协议)"]
        Demuxer["v5.0.1 Stream Demuxer\n(Codec 4B / Session Packet 12B / Media Packet + Merger)"]
        VT["VideoToolbox + AVSampleBufferDisplayLayer\n(硬件解码渲染 + 动态尺寸重建)"]
        Audio["AVAudioEngine\n(Phase 2: Opus / PCM 48kHz 播放)"]
        Ctrl["Control Channel (TCP_NODELAY)\n(Touch / Scroll / UHID / Sequence Clipboard)"]
    end

    subgraph Fallback_Backend["基准与回退：Subprocess Fallback Backend"]
        SubProc["锁定版本官方 scrcpy v5.0.1 子进程\n(硬件解码独立窗口 / 基准测试与异常兜底)"]
    end

    subgraph Android_Side["Android 设备端 (Pixel / 其他 Android)"]
        ADBD["adbd (USB / TLS Wireless Debugging)"]
        Server["scrcpy-server v5.0.1\n(CLASSPATH 首项固定 / CleanUp 守护进程 / keep_active)"]
        Companion["Phase 4 可选 Companion APK\n(通知转发 / 图片剪贴板 / 反向分享)"]
    end

    Window --> InputRouter --> BackendSwitch
    ADBCoord --> PairingMgr --> TunnelMgr --> BackendSwitch
    BackendSwitch -- "默认 / 正式模式" --> Demuxer
    BackendSwitch -- "控制通道" --> Ctrl
    BackendSwitch -. "Phase 0 基准 / 故障回退" .-> SubProc
    Demuxer --> VT --> Window
    Demuxer --> Audio
    Demuxer <== "Local Socket (Reverse/Forward)" ==> ADBD
    Ctrl <== "Local Socket (TCP_NODELAY)" ==> ADBD
    SubProc <== "ADB Tunnel" ==> ADBD
    ADBD --> Server
    Companion -. "可选本地转发通道" .-> ADBCoord
```

---

## 三、关键子系统详细设计（v2.1 源码级修正）

### 3.1 ADB 守护进程管理与多工具共存策略（端口 `5037` 协调）
当用户 Mac 上同时运行 **Android Studio**、命令行 `adb` 或其他 `scrcpy` 实例时，粗暴管理 ADB 进程会导致灾难性冲突。必须执行以下共存规范：

1. **严禁默认执行 `adb kill-server`**：
   - 在任何连接、重连或退出流程中，**绝对禁止调用 `adb kill-server`**（对应 `scrcpy` 中强制保持 `kill_adb_on_close=false`），防止中断用户正在进行的 Android Studio 调试会话或杀掉其他投屏实例。
2. **`127.0.0.1:5037` 共享守护进程探测与二进制选择策略**：
   - 启动时，先通过本地 TCP 连接探测 `127.0.0.1:5037` 是否已有活跃的 `adb server`（并发送 `000chost:version` 请求查询当前运行中的 Server 内部协议版本号，如 `0029` 即 `41`）。
   - **优先复用策略**：检索本机已安装的 `adb` 路径（优先顺序：用户在设置中指定的路径 -> Android Studio SDK `~/Library/Android/sdk/platform-tools/adb` -> Homebrew `/opt/homebrew/bin/adb` -> 应用管理的工具目录）。若外部 `adb` 版本与正在运行的 `5037` Server 协议版本一致且支持无线调试（`>= 31.0.0`），直接使用该 `adb` 客户端二进制，实现 **零重启无缝共用**。
3. **多设备与多实例的严格隔离**：
   - 所有执行的 `adb` 命令必须显式携带 **`-s <serial>`** 参数，严禁在无 `-s` 的情况下执行 `push`、`reverse`、`forward` 或 `shell`。
   - 清理端口转发时，**仅允许按精确名称移除当前会话创建的规则**：
     - `adb -s <serial> reverse --remove localabstract:scrcpy_<scid>`
     - 或 `adb -s <serial> forward --remove tcp:<local_port>`
     - **严禁调用 `adb reverse --remove-all` 或 `adb forward --remove-all`**。

### 3.2 `scrcpy v5.0.1` 连接握手、隧道回退与双端清理机制
完全对齐 `Genymobile/scrcpy v5.0.1` 的 `app/src/server.c` 与 `DesktopConnection.java`：

1. **生成 31-bit 随机 `SCID`**：
   - 每次启动会话生成 `scid = arc4random() & 0x7FFFFFFF`（31 位非负整数），格式化为 8 位小写十六进制字符串 `%08x`（例如 `scid=4a9f02c1`），对应设备端抽象域套接字名称为 `scrcpy_4a9f02c1`。
2. **推送与启动路径规范（配合 `CleanUp` 自清理）**：
   - `CleanUp.java:183` 在启动后会立即调用 `unlinkSelf()` 删除 `Server.SERVER_PATH`（即 `CLASSPATH` 中的第一个路径）。这是一种安全设计：文件从文件系统中 unlink 后，已打开该 JAR 的 `Server` 与 `CleanUp` 进程仍可继续运行，且断开后手机 `/data/local/tmp/` 不会残留任何垃圾文件。
   - 因此，每次启动会话时必须将锁定的 `scrcpy-server` 推送至 `/data/local/tmp/scrcpy-server-<scid>.jar`（按本次会话 `scid` 隔离命名，防止两个并发实例同时启动时互相删除尚未加载完的 JAR），并以该完整路径作为 `CLASSPATH` 的唯一项启动：
     ```bash
     CLASSPATH=/data/local/tmp/scrcpy-server-<scid>.jar \
       app_process / com.genymobile.scrcpy.Server 5.0.1 \
       scid=<scid> log_level=info video=true audio=<bool> control=true \
       keep_active=true cleanup=true ...
     ```
3. **Reverse 优先、Forward 回退的隧道建立 (`sc_adb_tunnel_open`)**：
   - **Step A（默认 Reverse 模式）**：
     1. 客户端在本地 `127.0.0.1` 的端口池（默认 `27183..27199`）中绑定一个空闲端口 `<local_port>` 并开始 `listen()`。
     2. 执行 `adb -s <serial> reverse localabstract:scrcpy_<scid> tcp:<local_port>`。
     3. 若成功，启动远端 `scrcpy-server`（不传 `tunnel_forward`，默认为 `false`）。
     4. 客户端在本地 `server_socket` 上按顺序调用 `accept()` 接收来自手机端的 `video` -> `audio` -> `control` 连接。
   - **Step B（Forward 回退模式）**：
     1. 若 `adb reverse` 执行失败，关闭本地监听 Socket，改为执行 `adb -s <serial> forward tcp:<local_port> localabstract:scrcpy_<scid>`。
     2. 启动远端 `scrcpy-server` 并附加参数 `tunnel_forward=true`。
     3. 客户端主动 `connect(127.0.0.1:<local_port>)` 连接第一条通道（`first_socket`），并阻塞读取 **1 字节 Dummy Byte (`0x00`)** 以确认远端 `LocalServerSocket` 已就绪（若读取返回 EOF 则关闭 Socket，间隔 `100ms` 重试，最多 100 次）。
     4. 第一条通道确认连通后，继续顺序 `connect()` 其余启用的通道（`audio`、`control`，后续通道无 dummy byte）。
4. **隧道即时卸载与首包元数据读取**：
   - 在全部所需 Socket（1~3 条）建立完成后、开始正常业务流之前：
     - 对 `control_socket` 设置 `TCP_NODELAY = 1`。
     - **立即执行 `adb -s <serial> reverse --remove localabstract:scrcpy_<scid>`（或 `forward --remove`）** 并关闭本地监听 `server_socket`（Reverse 模式下）。
     - 从 `first_socket` 完整读取 **64 字节** 的 `device_meta`，按 UTF-8 解析以 `\0` 结尾的设备型号名称。
5. **优雅关闭与异常清理**：
   - 正常关闭时：客户端先对 `video` / `audio` / `control` Socket 调用 `shutdown(SHUT_RDWR)` 唤醒阻塞读写，随后等待远端 `app_process` 进程自行退出（设置 `1000ms` Watchdog 超时；超时未退则发送 `SIGTERM`/`SIGKILL`）。
   - 手机端异常断连（拔线/Wi-Fi 断开）时：由于 `CleanUp` 独立守护进程通过管道监听 `Server` 主进程存活，一旦主进程终止，`CleanUp` 自动还原 `stay_on_while_plugged_in`、`screen_off_timeout` 与屏幕电源模式（将伪息屏的屏幕重新点亮）。

### 3.3 `scrcpy v5.0.1` 音视频流协议解析规范（源码逐项核对）
客户端 `NativeStreamBackend` 必须严格按照 `Streamer.java` 与 `demuxer.c` 的真实字节结构实现，严禁套用 v2.x/v3.x 旧结构：

```
[First Socket Only]
+-------------------------------------------------------------------+
| Dummy Byte (1B, ONLY if tunnel_forward=true)                      |
+-------------------------------------------------------------------+
| Device Name Metadata (64B, UTF-8 null-padded)                     |
+-------------------------------------------------------------------+

[Video Socket Stream (if video=true)]
+-------------------------------------------------------------------+
| Video Codec ID (4B Big-Endian u32)                                |
|   0x68323634 ("h264") | 0x68323635 ("h265") | 0x00617631 ("av1")  |
|   0x00000000 = Stream Disabled | 0x00000001 = Configuration Error |
+-------------------------------------------------------------------+
| Initial Session Packet (12B, NO payload)                          |
|   Byte 0..3: 0x8000000R (MSB=1 Session Flag, Bit 0=client_resized)|
|   Byte 4..7: Video Width (u32 BE)                                 |
|   Byte 8..11: Video Height (u32 BE)                               |
+-------------------------------------------------------------------+
| Repeated Sequence of 12B Headers:                                 |
|   Check MSB of Byte 0 (header[0] & 0x80):                         |
|   ├── If MSB == 1 -> New Session Packet (12B only, NO payload)    |
|   │                  Triggered on device rotation / fold / resize |
|   └── If MSB == 0 -> Media Packet (12B Header + N-byte Payload)   |
|                      Byte 0..7 (u64 BE pts_and_flags):            |
|                        Bit 63 = 0 (Media Packet Flag)             |
|                        Bit 62 = CONFIG Flag (1 = SPS/PPS/Extradata|
|                        Bit 61 = KEY_FRAME Flag (1 = IDR Frame)    |
|                        Bit 0..60 = PTS in microseconds (u61)      |
|                      Byte 8..11 (u32 BE): packet_size (> 0)       |
|                      Byte 12..(12+packet_size-1): Raw Payload     |
+-------------------------------------------------------------------+

[Audio Socket Stream (if audio=true)]
+-------------------------------------------------------------------+
| Audio Codec ID (4B Big-Endian u32)                                |
|   0x6f707573 ("opus") | 0x00616163 ("aac") | 0x666c6163 ("flac")  |
|   0x00726177 ("raw", S16LE 48kHz Stereo)                          |
|   0x00000000 = Audio Disabled (Continue video-only!)              |
|   0x00000001 = Configuration Error                                |
+-------------------------------------------------------------------+
| Repeated Media Packets ONLY (NO Session Packets on audio stream)  |
|   12B Frame Header (MSB=0, CONFIG/KEY/PTS + packet_size) + Payload|
+-------------------------------------------------------------------+
```

**关键实现细节**：
1. **流禁用容错 (`raw_codec_id == 0`)**：当音频流收到 `codec_id == 0`（如 Android 10 设备不支持音频捕获）时，音频 Demuxer 静默退出并在 UI 标记“当前设备不支持音频转发”，**绝不能中断视频与控制会话**。
2. **H.264/H.265 Config Packet 合并器 (`PacketMerger`)**：参照 `demuxer.c:287`，对于 H.264 和 H.265，当收到 `CONFIG` 标志（Bit 62 为 `1`）的包时：
   - 解析其中的 Annex-B NAL 单元（提取 SPS/PPS 或 VPS/SPS/PPS）以创建或更新 `CMVideoFormatDescription`。
   - 将该 Config Packet 的原始字节缓存，并在收到下一个非 Config 媒体包时**前置拼接（Prepend）**到该帧头部（符合官方 `sc_packet_merger_merge` 行为），再转换为 AVCC/HVCC 长度前缀格式送入 `VTDecompressionSession`。
3. **动态旋转与分辨率变更处理**：
   - 在视频流读取循环中，每读取一个 12 字节头部，必须先判断 `(header[0] & 0x80) != 0`。
   - 若为 **Session Packet**，不得再去读取 Payload（否则会导致后续字节流全部错位！），而是立即更新当前会话的 `width` 与 `height`，通知主线程窗口按新宽高比执行平滑缩放动画，并等待紧随其后的新 Config Packet 重建 `CMVideoFormatDescription`。

### 3.4 无线配对、连接状态机与网络安全边界
1. **二维码无线配对（QR Code Pairing）完整状态机**：
   - **Step 1（生成一次性凭证）**：用户点击「扫码配对新设备」时，每次动态生成高熵随机服务名 `serviceName = "pixelmirror-" + <10位随机字母数字>` 与随机密码 `password = <12位随机字母数字>`，渲染为二维码内容：`WIFI:T:ADB;S:<serviceName>;P:<password>;;`。
   - **Step 2（mDNS 监听与实例名精确匹配）**：启动 `NWBrowser` 浏览 `_adb-tls-pairing._tcp.local.` 服务域。当用户在手机「开发者选项 -> 无线调试 -> 使用二维码配对设备」扫码后，手机端 `adbd` 会注册一个实例名（Service Instance Name）**精确等于 `<serviceName>`** 的 mDNS 服务。
   - **Step 3（端点解析与 SPAKE2 握手）**：客户端匹配到 `<serviceName>` 后，解析其 IPv4/IPv6 地址与端口 `<pairing_port>`，在后台子进程执行 `adb pair <ip>:<pairing_port> <password>` 完成 SPAKE2 + TLS 证书交换。
   - **Step 4（自动发现连接端口并建连）**：配对成功后，监听 `_adb-tls-connect._tcp.local.`（或通过高版本宿主机 `adb mdns track-services --proto-text` 跟踪服务流），获取手机的 TLS 连接端口 `<connect_port>`，执行 `adb connect <ip>:<connect_port>`。
   - **Step 5（超时、取消与重试）**：配对会话设置 `90s` 超时计时器。若超时未发现 `<serviceName>`、握手报错或用户中途关闭/刷新弹窗，立即停止 `NWBrowser`、销毁旧随机凭证；用户点击重试时必须重新生成全新的 `<serviceName>` 与 `<password>`。
2. **区分 ADB Wi-Fi 2.0 宿主能力与底层连接协议**：
   - `adb mdns track-services --proto-text` 是宿主机高版本 `adb`（如 `platform-tools 37.0.1`）提供的**持续跟踪 mDNS 服务的宿主工具接口**（避免客户端反复轮询 `adb mdns services`）；而 `mdns_service_version: "2.0"` 是 Android 17+ 设备端 `adbd` 改进的无线调试广播机制。两者底层依然使用 TLS 无线调试协议，客户端优先通过 `track-services` 实现低延迟的端口变更感知。
3. **网络异常场景与安全边界修正**：
   - **场景 A：路由器过滤 mDNS 组播（但局域网单播互通）**：
     - 优先引导用户在手机「无线调试」页面查看显示的 `IP地址和端口`，在 Mac 端使用 **「手动输入 TLS 配对码 (`IP:Port` + 6 位配对码) 与 TLS 连接端口」** 完成加密连接。
   - **场景 B：传统未加密 `adb tcpip 5555` 应急模式（受控开启）**：
     - 仅当设备系统低于 Android 11，或用户在可信家庭/办公网中希望固定端口时，允许通过 USB 连接执行 `adb -s <serial> tcpip 5555`。
     - **强制安全提示**：启用前弹出明确提示：“传统 TCP/IP 5555 模式不包含 Android 11+ 无线调试的 TLS 传输加密，请仅在受信任的私有局域网中使用，切勿在公共 Wi-Fi 下开启。”
   - **场景 C：公共/企业 Wi-Fi 开启了 AP 隔离（Client Isolation）或跨 VLAN 阻断**：
     - **事实声明**：在开启了 AP 隔离的网络中，无线路由器直接丢弃同一 SSID 下客户端之间的所有数据包，**无论是 TLS 无线调试还是 `adb tcpip 5555` 均无法建立无线连接**。
     - **应对策略**：当检测到局域网 Ping / TCP 握手直接返回 `EHOSTUNREACH` / `ENETUNREACH` 或连接超时时，UI 诊断面板明确提示用户：“当前 Wi-Fi 可能启用了 AP 客户端隔离或防火墙拦截，请切换至 USB 数据线连接或使用手机热点/个人局域网。”

### 3.5 防休眠、物理伪息屏与设备锁定的精确控制
1. **防休眠：全面采用 `scrcpy v5.0.1` 原生 `keep_active=true`**：
   - 废除任何通过定期发送模拟触控或 `KEYCODE_WAKEUP` 按键来防休眠的做法。
   - 启动 `scrcpy-server` 时默认传入 `keep_active=true`（服务端后台线程每 4 秒调用 `PowerManager.userActivity(displayId)`），在 USB 和纯无线未插电状态下均可无感维持系统唤醒而不打扰前台应用。
   - 同时保留可选的 `stay_awake=true`（充电状态下常亮）与 `screen_off_timeout=<ms>`（由服务端 `CleanUp` 进程在任何退出情形下自动恢复系统原值）。
2. **物理面板伪息屏 (`SET_DISPLAY_POWER`) 与设备锁定 (`KEYCODE_SLEEP`) 的边界**：
   - **物理伪息屏**：发送 `ControlMessage.TYPE_SET_DISPLAY_POWER` (`on = false`) 仅关闭手机物理屏幕面板电源（`SurfaceControl.POWER_MODE_OFF`），手机仍处于未上锁的活跃状态。UI 按钮明确标注为「关闭手机屏幕显示（未锁屏）」。
   - **断开连接时的默认行为**：由 `CleanUp` 进程自动将手机物理屏幕恢复点亮（`restoreDisplayPower = true`），**默认绝不强制锁屏**。仅当用户在偏好设置中显式勾选「断开连接时自动锁定手机 (`power_off_on_close=true`)」时，才在关闭会话时锁屏。

### 3.6 中文输入法与剪贴板防竞态设计
1. **尊重用户系统输入法状态**：
   - **严禁在镜像窗口获得焦点时默认强制将 macOS 输入法切换为英文 ABC**。
   - 用户可在顶栏显式选择键盘工作模式：
     - **模式 A（Mac 原生输入法模式，适合日常聊天）**：在镜像视图上挂载 `NSTextInputClient`，用户直接使用 Mac 拼音/五笔输入法，候选词框跟随光标。当确认上屏时，纯 ASCII 字符串走 `TYPE_INJECT_TEXT`；含中文/非 ASCII 字符串走带 `sequence` 确认的 `TYPE_SET_CLIPBOARD (paste=true)`。
     - **模式 B（UHID 物理键盘模式 `--keyboard=uhid`，适合快捷键操作、终端与密码输入）**：将按键作为 HID 报告直接发往手机端虚拟物理键盘，使用手机端输入法。仅当用户处于此模式且主动勾选「获焦时自动切换为 ASCII 输入源」可选开关时，才辅助切换输入源。
2. **剪贴板同步与防竞态机制（废除固定 `300ms` 自动恢复）**：
   - **取消固定 `300ms` 写回旧剪贴板的设计**（该做法在慢速应用响应 `KEYCODE_PASTE` 时会导致粘贴内容错误，且会刷屏输入法剪贴板历史）。
   - **基于 `sequence` 与 `ACK_CLIPBOARD` 的串行化队列**：
     - 维护单调递增的 `uint64_t clipboardSequence`。每次发送 `TYPE_SET_CLIPBOARD (sequence=N, paste=true)` 后，等待服务端返回 `DeviceMessage.TYPE_ACK_CLIPBOARD (sequence=N)`（设置 `1000ms` 超时保护）后再允许发送下一次剪贴板注入，彻底消除连续快速打字时的剪贴板覆盖竞态。
     - 明确在 UI 提示用户：在「Mac 原生输入法模式」下上屏中文会同步更新手机当前剪贴板；遇到禁止粘贴的银行密码框时，请一键切换至「UHID 键盘模式」或直接在手机屏幕软键盘点击输入。

### 3.7 文件传输与多级媒体索引方案
针对 Mac -> Android 拖拽传输文件/图片，不再单一依赖已弃用的 `ACTION_MEDIA_SCANNER_SCAN_FILE`：
1. **传输落盘**：通过 `adb -s <serial> push <local_path> /sdcard/Download/PixelMirror/<filename>`（若为图片/视频，可选存入 `/sdcard/Pictures/PixelMirror/`）并实时解析传输进度百分比。
2. **多级媒体库索引刷新**：
   - **第一级（Android 10+ MediaStore Content Call）**：执行 `adb -s <serial> shell content call --uri content://media/external --method scan_file --arg /sdcard/Download/PixelMirror/<filename>`，直接请求系统 `MediaProvider` 扫描该单文件并返回新的 `content://media/...` URI。
   - **第二级（兼容回退）**：若上述命令在特定 ROM 上返回不支持，则回退发送 `SC_CONTROL_MSG_TYPE_SCAN_FILE`（服务端内部触发 `ACTION_MEDIA_SCANNER_SCAN_FILE` 广播）。
   - **UI 反馈**：传输完成后在窗口底部显示非侵入式 Toast，明确告知文件保存路径（`/sdcard/Download/PixelMirror/`）及相册索引状态。

---

## 四、分发许可、签名公证与开源合规（v2.1 严谨修订）

### 4.1 Android SDK Platform-Tools (`adb`) 分发授权合规
- **法律事实核查**：虽然 `adb` 的源代码在 AOSP 中采用 `Apache License 2.0` 授权，但 Google 官方打包分发的 `platform-tools-latest-darwin.zip` 预编译二进制包受 **《Android Software Development Kit License Agreement》** 约束，该协议不允许第三方开发者将 Google 预编译的 SDK 二进制文件直接拆包内嵌到第三方安装镜像中进行再分发。
- **合规工程方案**：
  1. **外部探测与首次启动官方下载引导（默认主方案）**：
     - 本项目的 `.dmg` 安装包与 GitHub Releases 产物中**不直接打包 Google 预编译的 `adb` 二进制文件**。
     - 应用首次启动时，自动扫描本机已安装的 `adb`（如 `/opt/homebrew/bin/adb`、`/usr/local/bin/adb`、`~/Library/Android/sdk/platform-tools/adb`）。
     - 若本机未找到满足最低版本要求的 `adb`，应用向导提供两个一键合规选项：
       - **选项 1**：若检测到本机已安装 Homebrew，一键执行 `brew install --cask android-platform-tools`。
       - **选项 2**：向用户展示 Google Android SDK 许可条款链接，经用户点击同意后，由客户端在用户本机直接从 Google 官方 HTTPS 地址（`https://dl.google.com/android/repository/platform-tools_r37.0.1-darwin.zip`）下载至 `~/Library/Application Support/PixelMirror/platform-tools/`，校验 SHA-256 后解压使用。
  2. **`scrcpy-server` 与 `scrcpy` 的合规分发**：
     - `Genymobile/scrcpy` 源码及官方 Release 产物明确采用 **Apache License 2.0** 授权。
     - App Bundle 内置锁定版本的 `scrcpy-server` (`v5.0.1`)，并在 `Contents/Resources/LICENSES/`、仓库根目录 `NOTICE` 及应用「关于与开源声明」窗口中完整包含 `scrcpy` 的 `Apache-2.0` 许可证文本与版权声明。
     - 若启用 `SubprocessFallbackBackend`，优先调用用户本机 Homebrew 安装的 `scrcpy`（校验版本为 `5.0.1`）或在应用支持目录按需下载官方 `scrcpy` 发行包（含其 `LGPL v2.1+` 构建的 FFmpeg/SDL3 动态库及源码说明链接）。

### 4.2 macOS 签名、Hardened Runtime 与公证 (Notarization)
- **分发渠道定位**：由于应用需要与宿主机 `adb server` 通信、访问 `~/.android/` 密钥以及管理外部工具进程，不适合上架受严格 `App Sandbox` 限制的 Mac App Store，定位为通过 **GitHub Releases (`.dmg` / `.zip`) 与 Homebrew Cask** 独立分发。
- **签名与 Entitlements 修正**：
  - 采用 **Developer ID Application** 证书签名，并启用 **Hardened Runtime**（`codesign --force --options runtime --timestamp`）。
  - **精简 Entitlements**：在未启用 `App Sandbox`（即 `com.apple.security.app-sandbox = false` 或不声明）的 Hardened Runtime 应用中，**macOS 默认已允许出站/入站网络连接、子进程启动及 USB 通信**，因此无需在 `.entitlements` 中冗余添加仅对 Sandbox 生效的 `com.apple.security.network.*`。构建纯 Swift 原生二进制时，可保持空 Entitlements（仅在调试构建中添加 `com.apple.security.get-task-allow`），最大化降低攻击面并顺利通过 `xcrun notarytool` 公证与 `stapler staple`。

---

## 五、Phase 0 执行规范与分阶段路线图 (Roadmap & Exit Criteria)

### 5.1 Phase 0: 技术可行性验证与真机性能基准 —— **当前唯一准入阶段**

> **Phase 0 诚实性铁律**：
> 1. 严格区分「Agent 可在本机自动执行的任务」与「必须连接物理手机并由人工配合的任务」。
> 2. **在未连接物理手机并完成真实测量前，所有真机性能、延迟、功耗与兼容性表格中的数据项必须标记为 `Not Tested`，严禁捏造、估算或生成虚假的测试通过报告！**

#### (A) Agent 可自动执行的准备与验证任务（无需真机在线即可开展）
1. **本机环境与工具链审计**：检测当前 Mac 的芯片架构、macOS 版本、Xcode / Swift 工具链版本，以及本机是否已安装 `adb` 与 `scrcpy` 及其具体版本号。
2. **获取并校验锁定版本 `scrcpy v5.0.1` 构件**：下载或定位官方 `scrcpy v5.0.1` 的 `scrcpy-server` JAR 包，计算并记录其精确的 SHA-256 哈希值。
3. **`v5.0.1` 协议解复用器与离线单元测试编写**：
   - 基于本文档 3.3 节核实的 `v5.0.1` 协议结构，编写独立的 Swift 协议解析模块（解析 64B Device Meta、4B Codec ID、12B Session Packet、12B Media Packet Header 及 H.264/H.265 `PacketMerger`）与控制消息序列化模块。
   - 使用人工构造的二进制测试向量（含 Session Packet 切换、Config Packet 合并、粘包/半包边界）运行 `swift test` 自动验证。
4. **Phase 0 原生解码最小验证工具（CLI / 极简窗口）脚手架搭建**：编写带 `os_signpost` 探针的最小原型程序，准备好一旦接入真机即可一键采集数据的脚本。

#### (B) 必须连接物理手机并由人工配合的真机验证任务
1. **官方 `scrcpy v5.0.1` 基准采集（人工配合插线 / 连接同一 Wi-Fi）**：
   - 在 USB 与 5GHz Wi-Fi 下运行官方 `scrcpy v5.0.1`，测量 CPU/GPU/内存占用。
   - **端到端玻璃延迟（Glass-to-Glass Latency）实测**：需人工在手机屏幕打开 120fps 毫秒计时器并与 Mac 屏幕并排，使用手机/相机以 240fps 慢动作拍摄后抽帧计算。
2. **原生解码原型真机联调（需人工在手机上触发旋转与交互）**：
   - 验证 `reverse` / `forward` 握手、首帧出图时间、连续旋转手机屏幕 20 次时 `Session Packet` 触发的 `VTDecompressionSession` 重建是否平滑无黑屏/崩溃。
3. **中文输入与防休眠真机实测（需人工在手机 App 中观察）**：
   - 在真机微信、浏览器、密码框中实测 `--keyboard=uhid` 与带 `sequence` 确认的 `SET_CLIPBOARD (paste=true)`。
   - 验证拔掉数据线仅用 Wi-Fi 投屏时，`keep_active=true` 能否在不干扰前台视频播放/阅读的前提下阻止手机自动锁屏。

#### (C) Phase 0 基准测试记录表模板（当前状态：`Not Tested`）

| 测试项 | 连接方式与参数 | 官方 `scrcpy v5.0.1` 基准 | Swift 原生解码原型 | 当前测试状态 |
| :--- | :--- | :--- | :--- | :--- |
| 首帧出图耗时 (Time to First Frame) | USB / 1080p / H.264 | `Not Tested` | `Not Tested` | **`Not Tested`** |
| 客户端解码+上屏耗时 (`os_signpost` P50 / P99) | USB / 1080p@60fps | N/A | `Not Tested` | **`Not Tested`** |
| 端到端玻璃延迟 (240fps 慢动作抽帧均值 / P95) | USB / 1080p@60fps | `Not Tested` | `Not Tested` | **`Not Tested`** |
| 端到端玻璃延迟 (240fps 慢动作抽帧均值 / P95) | 5GHz Wi-Fi / 1080p@60fps | `Not Tested` | `Not Tested` | **`Not Tested`** |
| 宿主机 CPU 占用率 / 常驻内存 (RSS) | 连续播放 10 分钟 | `Not Tested` | `Not Tested` | **`Not Tested`** |
| 连续 20 次横竖屏旋转重建耗时与稳定性 | 触发 `Session Packet` | `Not Tested` | `Not Tested` | **`Not Tested`** |

---

### 5.2 Phase 1 ~ Phase 4 演进计划与修订后验收标准

#### Phase 1: 双轨渲染内核、版本锁定与基础视频操控（不含音频，`audio=false`）
- **核心交付**：
  - 宿主机 `adb` 探测与 `5037` 共存协调器、`scrcpy-server v5.0.1` SHA-256 强校验。
  - 完整实现 `reverse` 优先 / `forward` 回退、31-bit 随机 `SCID`、即时移除 Tunnel 及 `CleanUp` 联动。
  - 实现 `MirrorSessionBackend`：默认使用 `NativeStreamBackend`（仅启用 `video=true, audio=false, control=true, keep_active=true`），支持一键切换至 `SubprocessFallbackBackend`。
  - SwiftUI 无边框圆角手机外壳、悬停毛玻璃工具栏（返回、主页、多任务、物理伪息屏开关、旋转、置顶）、触控/滚轮映射及基于 `sequence` 确认的纯文本剪贴板同步。
- **Phase 1 验收标准（已消除音频矛盾）**：
  - **纯视频与控制验收**：在 USB 连接下稳定解码渲染视频流，触控、滚轮、返回/主页按键及横竖屏旋转响应正常（本阶段明确设 `audio=false`，不涉及音频指标）。
  - **性能与稳定性目标（待 Phase 0 实测数据校准）**：客户端内部解码上屏耗时、CPU 占用与内存增幅达到 Phase 0 校准后的目标区间；连续运行 1 小时无崩溃或画面卡死。
  - **状态恢复验收**：正常关闭窗口或直接拔掉 USB 线时，手机端若处于物理伪息屏状态，必须在 `2s` 内自动恢复屏幕点亮，且宿主机 `adb reverse --list` / `adb forward --list` 无残留条目。

#### Phase 2: 音频流集成、无线调试配对状态机、中文输入双模式与文件传输
- **核心交付**：
  - **音频流支持 (`audio=true`)**：解析 `v5.0.1` Audio Stream（支持 `opus` 与 `raw` PCM 48kHz 双声道），通过 `AVAudioEngine` 播放并实现低延迟自适应缓冲控制；妥善处理 `codec_id == 0` 的设备端音频禁用降级。
  - **无线连接体系**：实现二维码配对（含随机 `<serviceName>`、mDNS 精确匹配、`adb pair`、90s 超时/取消/重试）、6 位配对码配对、ADB Wi-Fi 2.0 `track-services` 监听、mDNS 不可用时的手动 TLS `IP:Port` 直连及受控的传统 `tcpip 5555` 应急向导。
  - **Mac 睡眠唤醒恢复**：监听 `NSWorkspace.willSleepNotification` / `didWakeNotification` 实现指数退避自动重连。
  - **中文输入与文件拖拽**：集成 `--keyboard=uhid` 与 `NSTextInputClient` + `sequence` 剪贴板粘贴双模式（不强制篡改系统输入法）；实现拖拽文件 `adb push` 与多级 `MediaStore` 刷新。
- **Phase 2 验收标准**：
  - **音频与音画同步验收**：连续播放视频 30 分钟无明显音画累积偏移（目标音画偏差在可感知阈值内，以实测为准）；在不支持音频捕获的场景下能平滑降级为纯视频投屏。
  - **无线连接与回退验证**：在受控测试网络下，依次验证（1）二维码扫码配对、（2）mDNS 关闭下手动输入 TLS `IP:Port` 连接、（3）AP 隔离/不可达网络下的准确错误诊断提示，所有状态机分支均按设计预期工作且可随时取消。
  - **输入与文件传输验证**：UHID 模式与 Mac 原生输入法模式可正常输入中文且无剪贴板死锁或竞态错乱；拖拽图片传输后可在手机相册与 `Download` 目录查看。

#### Phase 3: 产品化加固、多品牌兼容、自动化测试与公证分发
- **核心交付**：
  - 录制真实 `scrcpy v5.0.1` 二进制流 Fixture，建立 CI 离线回放集成测试。
  - 完善 Xiaomi (HyperOS/MIUI `INJECT_EVENTS` 安全设置引导)、vivo、OPPO、Samsung 及折叠屏设备兼容性适配。
  - 完成首次启动 `adb` 合规检测/下载向导、Developer ID 签名、Hardened Runtime 配置与 Apple Notarization 公证打包脚本。
- **Phase 3 验收标准**：
  - 所有离线协议解析、控制序列化与状态机单元测试在 CI 中 100% 通过。
  - 在未开启「USB 调试（安全设置）」的小米/vivo 测试机上触发点击时，能准确识别权限拒绝并弹出图文引导。
  - 导出的 `.dmg` 通过 `spctl -a -vvv -t install` 与 `stapler validate` 校验，且安装包内不包含任何违反 Google SDK 分发协议的未授权预编译二进制文件。

#### Phase 4: 可选 Android Companion App（通知镜像与高级互通）
- **核心交付**：
  - 独立开源的 `PixelMirrorCompanion.apk`（可选安装，通过 `NotificationListenerService` 转发通知至 macOS `UNUserNotificationCenter`）。
  - 点击 Mac 通知时，优先尝试附带 `MODE_BACKGROUND_ACTIVITY_START_ALLOWED` 触发 `PendingIntent`；若受 Android 14+ `BAL` 限制失败，则自动回退通过 ADB 拉起对应 `packageName` 主界面。
  - 基于 Companion `ContentProvider` 的图片剪贴板同步与手机系统「分享 -> 发送到 Mac」。
- **Phase 4 验收标准**：
  - 未安装 Companion APK 时，主应用 Phase 1~3 全部功能独立完整运行。
  - 安装 Companion APK 后，完成真机 8 小时待机耗电对比实测并如实披露测试数据（不作“零耗电”虚假承诺）；点击通知唤醒镜像窗口并拉起目标应用（含回退拉起主 Activity）流程可靠可用。

---

## 六、v2.0 至 v2.1 架构修订前后完整对照表 (Changelog Diff)

| 序号 | 审核问题域 | v2.0 原表述（存在缺陷或不精确之处） | v2.1 修订后方案（精准对齐源码与工程规范） |
| :--- | :--- | :--- | :--- |
| **1** | **连接层与隧道机制** | 仅笼统提及“建立 Video / Audio / Control 三条本地转发 Socket 通道（`adb forward`）”，未说明 `reverse` 优先策略、随机 SCID、连接顺序与隧道清理。 | 严格复刻官方 `server.c` 与 `DesktopConnection.java`：生成 31-bit 随机 `scid`（`localabstract:scrcpy_%08x`）；**默认优先 `adb reverse`，失败回退 `adb forward`**；严格按 `video -> audio -> control` 顺序建连；仅在 `forward` 模式下于首个 Socket 读取 1B dummy byte，随后读取 64B Device Meta；对 `control` 开启 `TCP_NODELAY`；**建连完成后立即移除 ADB tunnel**，并依托 `CleanUp` 进程与 `unlinkSelf()` 实现双端无残留清理。 |
| **2** | **`v5.0.1` 视频流协议** | 沿用了旧版协议描述（“握手包 64B 设备名 + 编码 ID + 宽高，随后全是 12B PTS+Size 帧头”），遗漏了 `v5.0.1` 关键的 `Session Packet` 结构。 | 逐行核对 `v5.0.1` 的 `Streamer.java` 与 `demuxer.c`：明确每个流先发 **4B `codec_id`**（支持识别 `0=禁用流`、`1=配置错误`）；视频流通过 12B 头部的最高位（`header[0] & 0x80`）区分 **12B `Session Packet`（MSB=1，含 `client_resized`、`width`、`height`，无 Payload，在启动/旋转/折叠/重置时发送）** 与 **`Media Packet`（MSB=0，Bit 62=CONFIG，Bit 61=KEY_FRAME，Bit 0..60=PTS，后跟 `packet_size` 字节 Payload）**；增加 H.264/H.265 `PacketMerger` 逻辑。 |
| **3** | **无线安全与 AP 隔离** | 错误声称“AP 隔离环境下可通过插一次 USB 执行 `adb tcpip 5555` 彻底绕过”。 | **删除 `adb tcpip 5555` 可绕过 AP 隔离的错误结论**（明确 AP 隔离在二层/三层阻断局域网设备直接通信，任何无线直连均不可行，此时必须使用 USB 或个人热点）。明确 `adb tcpip 5555` 为无 TLS 加密的传统明文模式，仅作为用户在可信私有网络中明确确认风险后的应急手段，默认优先使用 Android 11+ TLS 无线调试。 |
| **4** | **无线未插电防休眠** | 提出“在接近系统锁屏阈值前通过 ADB `input keyevent KEYCODE_WAKEUP` 或微量合成事件刷新计时器”。 | **废除可能干扰前台应用的周期性按键或模拟触控方案**。经核查 `Controller.java:258` 与 `Device.java:99`，直接复用 `scrcpy v5.0.1` 原生内置的 **`keep_active=true`** 参数（服务端每 4000ms 调用 `PowerManager.userActivity(displayId)`），在 USB 和无线未充电下均有效且零 UI 副作用。 |
| **5** | **Platform-Tools 分发许可** | 误将 Google 预编译的 `adb` 二进制等同于 AOSP `Apache-2.0` 源码，计划直接打包进 `.dmg` 分发。 | 严格区分 AOSP 源码许可证（`Apache-2.0`）与 Google 预编译 SDK Platform-Tools 的分发协议限制。**不在安装包中直接再分发 Google 预编译 `adb` 二进制**，改为优先复用本机已有 `adb`（Android Studio / Homebrew），或通过首次启动向导引导用户在同意官方条款后从 Google 官方源下载至本地应用支持目录（或使用 CI 自编译 AOSP `adb`）。 |
| **6** | **无线二维码配对与 ADB Wi-Fi 2.0** | 仅写出二维码字符串格式，缺少服务名匹配、握手与异常闭环；将 ADB Wi-Fi 2.0 与独立连接协议混为一谈。 | 补全二维码配对闭环：动态生成随机 `<serviceName>` 与 `<password>` -> 监听 `_adb-tls-pairing._tcp` 精确匹配 `<serviceName>` -> 执行 `adb pair` SPAKE2 握手 -> 发现 `_adb-tls-connect._tcp` 建连 -> 完备的 90s 超时、取消与凭证刷新机制。厘清 `adb mdns track-services --proto-text` 是宿主机工具的流式服务跟踪能力，底层仍基于 TLS 无线调试协议。 |
| **7** | **输入法切换与剪贴板恢复** | 计划在窗口获焦时默认调用 `TISSelectInputSource` 强制切为英文输入法；计划在粘贴中文 `300ms` 后自动写回旧剪贴板。 | **禁止默认强制切换用户的系统输入法**（仅在用户处于 UHID 模式且显式开启可选开关时辅助切换）。**取消存在严重竞态条件的固定 `300ms` 剪贴板自动恢复机制**，改为使用 `scrcpy v5.0.1` 原生的 64-bit `sequence` 与 `ACK_CLIPBOARD` 消息实现串行化防竞态写入，并明确披露模式特性。 |
| **8** | **文件传输与媒体索引** | 仅依赖已在 Android 10+ 弃用的 `ACTION_MEDIA_SCANNER_SCAN_FILE` 广播刷新相册。 | 升级为多级媒体索引方案：将文件推送至 `/sdcard/Download/PixelMirror/` 后，优先调用 Android 10+ 兼容的 `adb shell content call --uri content://media/external --method scan_file --arg <path>` 触发 `MediaProvider` 索引，并将 `SC_CONTROL_MSG_TYPE_SCAN_FILE` 作为兼容性回退。 |
| **9** | **macOS 沙盒、签名与 Entitlements** | 对沙盒限制表述过于绝对，且列出了仅对 App Sandbox 生效的网络与 USB Entitlements。 | 修正为客观工程选型表述；针对非 App Store 的 Developer ID + Hardened Runtime 独立分发模式，剔除冗余的 Sandbox 专属 Entitlements（`com.apple.security.network.*` 等），保持最小化/零额外豁免的 Hardened Runtime 签名与 Apple Notarization 公证流程。 |
| **10** | **各阶段验收标准与绝对化承诺** | Phase 1 验收标准包含“无音画累积不同步”，但音频转发在 Phase 2 才交付；声称回退连接“可 100% 成功建立投屏”；部分延迟指标未标注待校准。 | **消除阶段矛盾**：Phase 1 明确限定为纯视频与控制（`audio=false`），音频与音画同步统一归入 Phase 2 交付与验收。**删除“100% 成功”等绝对化网络承诺**，改为验证各回退分支与错误诊断的正确性；所有性能指标统一标记为「待 Phase 0 实测校准的设计目标」。 |
| **11** | **ADB 进程管理与 `5037` 竞争** | 未分析与宿主机已运行的 Android Studio、其他 `scrcpy` 实例共享 `5037` 端口时的版本冲突与误杀问题。 | 新增 3.1 节专门规范 ADB 协调机制：**严禁执行 `adb kill-server` 或 `--remove-all`**；优先探测并复用与宿主机 `127.0.0.1:5037` 活跃 Server 匹配的 `adb` 客户端；所有操作强制绑定 `-s <serial>` 与独立 `<scid>`。 |
| **12** | **Phase 0 执行规范与防虚构数据** | 未区分哪些任务可自动运行、哪些需人工配合，存在在无真机时生成估算数据的风险。 | 在 5.1 节明确划分 **Agent 可自动执行任务（环境审计、哈希锁定、离线协议解析与单元测试）** 与 **必须连接物理手机人工配合的任务（240fps 慢动作测延迟、旋转与真机联调）**；确立铁律：**未取得真实测量数据前一律标记为 `Not Tested`，严禁生成虚构性能报告**。 |
