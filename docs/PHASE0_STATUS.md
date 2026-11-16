# Phase 0 当前执行状态

更新时间：2026-11-16。Antigravity 已停止，Codex 直接接手。当前为**可启动的原生验证应用**，尚未满足真机验收门槛。

## 已实现

- Swift Package：核心库、macOS 视频库、原生 `PixelMirror` 应用及诊断 CLI。
- Codec / Session / Media 增量解析、64B 设备名/Forward dummy byte、控制消息序列化及 Device Message 解析。
- 有界分块文件读取、16 MiB 媒体包上限、Config 替换和跨 Session 清理。
- ADB 二进制探测、无副作用 Smart Socket 版本查询、版本冲突拒绝、锁定 server SHA-256 校验。
- Reverse 优先/Forward 回退、动态本机端口、独立 SCID/JAR、立即移除精确隧道规则、握手/首帧超时、取消和本应用内同设备会话隔离。
- 独立控制通道、基础触控/滚轮/ASCII 按键、导航键、旋转与物理面板显示开关。
- Annex-B/AVCC 转换、VideoToolbox 解码、SPS/PPS 更新、格式切换重建、最新帧有界投递、原生 AVSampleBufferDisplayLayer 显示。
- 原生连接窗口、错误状态、离线真实视频回放、项目内 `.app` 打包。

## 实际验证

2026-11-16 本轮 `swift test` 完成，**57 项 XCTest，0 失败**；工具栏应用层已编译并用实际窗口中间帧检查。命令：

```sh
env CLANG_MODULE_CACHE_PATH=/private/tmp/pixelmirror-review-module-cache \
  SWIFTPM_MODULECACHE_OVERRIDE=/private/tmp/pixelmirror-review-module-cache \
  swift test --disable-sandbox \
  --scratch-path /private/tmp/pixelmirror-review-build \
  --cache-path /private/tmp/pixelmirror-review-cache
```

| 范围 | 实际结果 |
| --- | --- |
| 原有流/控制/握手协议 | 14 项通过 |
| 宿主工具、哈希拒绝、命令超时、取消、会话隔离和文件分块 | 8 项通过 |
| Reverse 与 Forward 的完整模拟会话 | 1 项通过，分别跑两种模式；各收到 60 个媒体帧与 28 字节按键消息；清理只移除所属规则 |
| 原生视频 | 3 项通过；60 帧真实像素、120 帧跨实际分辨率变化、无效协议样本拒绝 |
| 坐标与鼠标回归 | 4 项通过；黑边排除、横竖屏、越界释放、实际像素尺寸及首击事件 |
| 工具栏运动 | 4 项通过；无过冲、中途反向速度连续、60/120 Hz 一致、无效时间及减少动态效果 |
| 触摸板与智能缩放 | 9 项通过：7 项多指手势协议、原生 NSEvent 阶段/Shift/惯性、延迟双击及取消 |
| 连续缩放 | 3 项通过；已实际从窗口右侧拖动往返缩放。6 秒录屏 344 帧未检测到全黑帧，抽帧检查视频与边框对齐 |
| 无线 ADB | 11 项通过：地址验证、TLS 发现、配对码管道和脱敏、失败/取消、别名与手动直连、共享服务保护 |
| 原生窗口播放 | 已在窗口显示真实离线视频，见 `images/pixelmirror-native-preview.png` |
| 只读 host 审计 | SDK ADB 37.0.0、协议 41，与共享 Server 41 相容；未启动或重启该服务 |
| server 构件 | 实际计算并匹配 `764eb6f79811d5211fe9df341120882ba9994c7a61b897d7bf3fb662e53bc536` |
| 应用构建 | `bash scripts/build-app.sh` 在本地缓存目录生成带图标的 `.app`；`package-release.sh` 输出 arm64 DMG/ZIP 和 SHA256SUMS；本机安装位置 `/Applications/Pixel Mirror.app` |

额外实际命令：

```text
pixelmirror-cli decode-stream Tests/Fixtures/real_h264_v5_0_1.bin
DECODE_OK frames=60 size=320x640 bytes=178126
```

本轮另已在 Pixel 9 Pro 上验证 USB 视频、Mac 鼠标点击和滚轮。诊断观测到实际输入尺寸 860×1920，横屏为 1920×860；点击系统图标后前台组件改变，滚轮操作后系统列表位置改变。它们不证明复杂拖拽/输入、息屏恢复或端到端延迟。VideoToolbox 尚未独立确认始终使用硬件路径。

0.4.0 保持 AppKit 原生事件路由，触控尺寸直接由已解码 CVPixelBuffer 更新。顶部菜单是同一外壳向上延伸的部分，共用背景、细边框和连续圆角轮廓，画面不移位。停留 100ms 后展开、退出缓冲 180ms；阻尼运动可连续反向，约 300ms 接近目标。控件、外壳高度和上方圆角共用同一进度，菜单与拖动期间保持展开，支持系统“减少动态效果”。示例见 `images/pixelmirror-unified-toolbar.png`。

0.4.0 还将视频层、裁剪路径及外壳的几何更新放入同一无隐式动画事务，缩放期间固定驱动轴并暂停工具栏悬停动画。原生 `.icon` 资源包含浅色与深色 IconImageStack；旧系统以静态深色图标回退。双指滑动映射为手机触控，捏合与旋转共用两根稳定触点，结束/取消/失焦时抬起；智能缩放映射双击，Mac 惯性不重复注入。物理触摸板手感及多应用兼容仍待专项测试。

0.5.0 新增 Android TLS 无线调试服务发现、六位码配对及手动地址连接窗口，并显示 USB / Wi-Fi 连接方式。配对码走标准输入，错误信息不回显配对码；取消只停止本次子进程，不重启共享 ADB 服务。Pixel 9 Pro 已在仅存在 TLS 无线传输、无 USB ADB 传输的条件下实际显示镜像视频；已观察到通过 Mac 主页操作返回系统桌面。首次配对路径使用模拟 ADB 验证，本次真机使用已有信任关系。

打包额外验证：`.app` 在本地目录通过 `codesign --verify --deep --strict`。iCloud 会恢复应用根目录的 FinderInfo，因此不在项目 iCloud 目录原地签名或运行 Bundle；以 DMG/ZIP 持久保存，运行版本安装到 Applications。签名仍为 ad-hoc。

## 尚待完成和验证

| 项目 | 状态 |
| --- | --- |
| Pixel 9 Pro Wi-Fi TLS 视频 | 已验证现有信任关系下的无线传输；首次配对、复杂弱网和自动恢复尚未完整验证 |
| Pixel 9 Pro USB 视频与 H.264 客户端兼容 | 当前设备已验证；其他系统/机型 Not Tested |
| 首次授权、拒绝授权与完整锁屏行为 | Not Tested；本轮使用已授权设备 |
| 真机基础点击、滚轮 | 已验证；复杂拖拽、ASCII/IME 等完整输入场景 Not Tested |
| 实时横竖屏尺寸更新 | 已观察；连续旋转压力测试与伪息屏恢复 Not Tested |
| 首帧时间、解码/提交分布、玻璃延迟、CPU/GPU/RSS/功耗 | Not Tested |
| 官方 scrcpy 5.0.1 同条件性能基准 | Not Tested；当前全局客户端为 4.0 |
| 官方独立窗口回退后端、音频、二维码配对、UHID/中文输入、通知 | 未实现 |
| DMG/ZIP 安装包、原创图标、Applications 安装 | 已实现；详见 0.5.0 更新说明 |
| Developer ID、公证 | 未实施 |

下一步：保持当前 Pixel 连接，继续补复杂拖拽、完整键盘、断线/伪息屏恢复与真实性能数据；未测场景继续保留以上状态。
