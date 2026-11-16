# 当前开发接手记录

更新：2026-11-16。用户已明确要求暂停 Antigravity、由 Codex 接手。Antigravity 当前执行已取消，排队的“继续工作”已清除；不依据旧续开发提示词重新启动它。

## 当前产物

- `dist/PixelMirror-0.5.0-arm64.dmg`、同名 ZIP 和 `SHA256SUMS`：可安装的预览版。本机应用位于 `/Applications/Pixel Mirror.app`。iCloud 不适合直接存放/重签 `.app`；打包脚本在本地缓存签名，再输出 DMG/ZIP。
- `Sources/PixelMirrorCore/`：协议、宿主工具、回环 Socket、ADB 协调与 NativeMirrorSession。
- `Sources/PixelMirrorMac/`：VideoToolbox 解码与 VideoPipeline。
- `Sources/PixelMirror/`：AppKit 一体式圆角窗口、顶部向外伸展动画及控制输入。
- server 在 `Tools/scrcpy-server-v5.0.1`，严格匹配锁定哈希。

当前 0.5.0：57 项测试通过，真实 60 帧及横竖屏 120 帧解码、模拟 Reverse/Forward 通过。已在 Pixel 9 Pro USB 中验证真实视频与 Mac 点击/滚轮。鼠标尺寸来自实际解码帧；工具栏从同一外壳向上连体延伸，采用保留速度的阻尼运动和内外统一连续圆角，画面位置不变。新增原创图标、DMG/ZIP 打包、本机 Applications 安装及 GitHub CI。本轮修复实时缩放的驱动轴切换和视频隐式动画，加入原生深色图标及双指滑动/捏合/旋转/智能双击，手势入口在“帮助”。物理触摸板完整手感尚未专项验证。稳定 Bundle ID 为 `me.ihtw.PixelMirror`。具体边界见 [PHASE0_STATUS.md](PHASE0_STATUS.md)。

新增 `WirelessADB.swift` 与原生无线连接窗口：TLS mDNS 发现、六位码配对、手动地址、取消和 Wi-Fi 标识。Pixel 9 Pro 已建立纯无线 TLS 镜像；首次配对使用测试替身验证。本机 ADB 共享服务不重启、不清除其他工具的连接。

## 下一条任务

当前 Pixel 9 Pro 已连接，下一步补首次全新配对真机验收、弱网/断线自动恢复、完整输入、连续旋转与息屏恢复。出现错误时检查精确会话日志，不能为修复而 kill-server 或清除全部转发。依赖缺失/哈希不符时必须拒绝启动。

真机步骤需要设备接线和手机上的首次 USB 调试授权；不能用模拟测试替代真机验收。已有本机原型可继续在离线条件下调试，正式 Phase 1 验收仍待真实结果。

## 已知限制

- 目前仅原生 H.264、无音频；文字键盘仅 ASCII，没有完整 IME/UHID。
- 官方子进程回退后端尚未实现；全局 scrcpy 4.0 未改动。
- 所有手机全局设置仍由用户和平台持有，应用只在明确操作时改变物理显示电源，不修改全局休眠/充电设置。
- 关闭本机 adb 子进程不代表远端退出已经被证明；弱网、宿主崩溃和手机断电后的实际清理需要真机测试。
- `.app` 使用 ad-hoc 签名，未做 Developer ID 签名/公证；GitHub Release 仍按预览版发布。
