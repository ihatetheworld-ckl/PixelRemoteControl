# Pixel Mirror

<img src="Assets/AppIconLight.png" width="128" alt="浅色图标"> <img src="Assets/AppIconDark.png" width="128" alt="深色图标">

在 Mac 上显示和操作 Pixel 的原生应用。AppKit 窗口、VideoToolbox 视频解码，基于锁定版本的 scrcpy-server 5.0.1。当前版本 **0.5.0**，仍在完善完整输入、音频和完整输入等能力。

## 安装

从 [GitHub Release v0.5.0](https://github.com/ihatetheworld-ckl/PixelRemoteControl/releases/tag/v0.5.0) 下载 DMG，将 **Pixel Mirror** 拖入 **Applications**，然后从“应用程序”打开。也提供 ZIP 和 `SHA256SUMS`。

需要 macOS 14 或更新版本；本次预编译包仅提供 Apple Silicon（arm64）版本。应用目前使用 ad-hoc 签名，尚未进行 Developer ID 签名和公证。

ADB 不随应用打包，需已有 Android SDK Platform-Tools 或 Homebrew `android-platform-tools`。应用优先发现现有 SDK/Brew 路径；不会为连接设备而重启共享 ADB Server。

## 使用

1. USB：连接 Pixel 并开启 USB 调试，在手机上允许这台 Mac；Wi-Fi 请按下方无线连接步骤操作。
2. 刷新设备、选择 Pixel，再点击“连接”。连接前不会自动启动手机端镜像。
3. 鼠标支持点击、拖动、滚轮；右键返回。键盘目前支持基础 ASCII，中文仍需使用手机输入法。
4. 鼠标停在镜像顶部后，**同一窗口外壳向上延伸出工具栏**；移开后平滑收回，视频位置不变。快速移入、移出时保留动画速度，菜单和拖动期间保持展开。窗口边框和视频共用连续圆角轮廓，并适配系统“减少动态效果”。
5. ⌘1 主页，⌘2 多任务，⌘[ 返回，⌘R 旋转；更多操作在工具栏和 Mac 菜单栏“设备”中。

触摸板支持双指上下/左右滑动、捏合缩放、旋转和智能缩放双击；按住 Shift 将纵向滑动转为横向。手势直接作用于手机内容，缩放、旋转需要手机应用支持。双指轻点使用 macOS 的右键设置返回。Mac 惯性不会被重复发送，抬指后的惯性由 Android 处理。完整说明在“帮助 → 触摸板手势”。

### 无线连接（Android 11+）

1. Pixel 与 Mac 连接同一 Wi-Fi，在手机「开发者选项 → 无线调试」开启无线调试。
2. 在 Mac 点击「通过 Wi-Fi 连接…」或「设备 → 无线连接…」。已配对时，选择发现的设备，或填写手机无线调试主页的「IP 地址和端口」，点击「连接镜像」。
3. 首次使用选择「首次配对」，在手机点「使用配对码配对设备」，填写弹窗的配对地址和六位码；连接地址仍填写无线调试主页的端口。**配对端口与连接端口通常不同。**
4. 配对成功后应用进入已配对连接状态；若连接端口填错，修改后重试即可。配对码不保存，不放在进程参数中。设备列表和镜像标题显示 USB / Wi-Fi。

自动发现只展示 Android TLS 无线调试服务；mDNS 被网络阻止时可手动输入地址。应用不启用传统 `adb tcpip 5555` 模式，也不重启共享 ADB Server。退出镜像不会撤销 ADB 已保存的配对。二维码配对和镜像中断后的自动恢复仍待开发。参考 [Android 官方无线调试说明](https://developer.android.com/tools/adb)。

无需手机时，可从“设备 → 播放离线样本”检查显示和窗口动画；样本是本地合成视频，不含手机内容。

![同一外壳向上延伸工具栏，图中为合成测试视频](docs/images/pixelmirror-unified-toolbar.png)

## 构建与安装到本机

完整打包需要 Xcode 26 或更新版本（包含原生 Icon Composer 编译器）；Swift 6 即可运行核心测试。

```sh
bash scripts/test.sh
bash scripts/build-app.sh
bash scripts/package-release.sh
bash scripts/install-local.sh
```

构建和签名在本地缓存 `/private/tmp/PixelRemoteControl-build` 中完成，避免 iCloud File Provider 给 `.app` 附加破坏签名的元数据。`dist/` 输出 DMG、ZIP 和校验文件；安装脚本会正常退出旧版，然后将应用安装到 `/Applications/Pixel Mirror.app` 并打开。安装目录须可写。

图标源文件为 `Assets/AppIcon.icon`：macOS 26+ 通过原生资源自动适配浅色、深色和着色外观；旧版 macOS 以独立深色 `.icns` 更新运行时 Dock 图标。`scripts/generate-app-icon.swift` 保留原创绘制代码与 16–1024 像素回退资源。

## 验证

- **57 项 XCTest 通过**：37 项核心/会话/无线/坐标测试、20 项 macOS 视频/鼠标/手势/缩放/动画测试。
- 合成 H.264 视频解码 60 帧；第二个样本验证 120 帧及横竖屏解码器重建。
- 模拟设备覆盖 Reverse、Reverse 失败后 Forward 回退、视频、按键、精确资源清理。
- Pixel 9 Pro USB 真机已验证视频、Mac 点击和滚轮，以及 860×1920 / 1920×860 实时尺寸变化。输入尺寸直接来自解码帧。
- 动画测试覆盖平滑反向、无过冲、60/120 Hz 一致性和减少动态效果；实际窗口检查展开和收回中间帧。
- Pixel 9 Pro 已通过已有信任关系进行纯无线 TLS 镜像，并观察到 Mac 主页操作返回系统桌面；本轮没有 USB ADB 传输。首次全新配对及弱网自动恢复尚未完整真机验收。
- 无线测试覆盖 IPv4/IPv6 地址、TLS 服务过滤、配对码标准输入/失败脱敏、返回码为零的连接失败、mDNS 别名、手动直连、取消及共享 ADB 版本保护。
- 新增原生 NSEvent 滚动阶段、Shift 轴转换、双指缩放/旋转、取消与延迟双击测试；缩放回归验证固定驱动轴、视频几何同步和禁用隐式动画。
- 已实际拖动窗口右侧往返缩放，并录屏检查视频与外框同步。
- 原生图标编译后检查浅色/深色 IconImageStack；已经导出系统实际渲染的两种外观。

```sh
swift run pixelmirror-cli doctor
swift run pixelmirror-cli verify-server
swift run pixelmirror-cli decode-stream Tests/Fixtures/real_h264_v5_0_1.bin
```

`doctor` 仅查询宿主环境、已有 ADB 服务及本地构件，不启动 ADB、不列举或访问手机。测试仅使用本机模拟服务，不接触真实设备。

## 当前边界

物理触摸板的完整手感、多种手机应用中的捏合/旋转，以及完整拖拽/键盘、首次授权、息屏恢复、长时间稳定性及延迟/功耗仍待系统验证。尚未实现音频、二维码配对、断线自动恢复、UHID/完整中文输入、通知及官方独立窗口回退后端。不自动读写 Mac 剪贴板，现有全局 scrcpy 不被替换。

实现分为 `PixelMirrorCore`（协议、ADB、会话与输入）、`PixelMirrorMac`（视频、原生鼠标与动画运动）和 `PixelMirror`（AppKit 窗口与交互）。锁定的第三方构件见 `Tools/dependencies.lock.json`，授权见 [NOTICE](NOTICE)。

[更新说明](docs/releases/0.5.0.md) · [实际状态](docs/PHASE0_STATUS.md) · [架构审查](PLAN_REVIEW.md) · [接手记录](docs/DEVELOPMENT_HANDOFF.md)
