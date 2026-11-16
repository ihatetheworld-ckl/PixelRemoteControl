import AppKit
import Combine
import PixelMirrorCore
import PixelMirrorMac

@MainActor
final class MirrorModel: ObservableObject {
    @Published var devices: [ADBDevice] = []
    @Published var selected = ""
    @Published var status = "用 USB 连接 Pixel，或通过 Wi-Fi 无线调试连接。"
    @Published private(set) var connectionLabel = ""
    @Published var active = false
    @Published var refreshing = false
    @Published var hasFrame = false
    @Published var replaying = false
    @Published var title = "Pixel Mirror"
    @Published var size = ScrcpyScreenSize(width: 1080, height: 2400)
    weak var canvas: MirrorCanvas?
    private var pipeline: VideoPipeline?
    private var generation = UUID()

    func refresh() {
        guard !refreshing && !active else { return }
        refreshing = true; status = "检测 ADB 与设备…"
        Task {
            do {
                let found = try await Task.detached { try ADBTools.discover().devices() }.value
                devices = found
                if !found.contains(where: { $0.serial == selected && $0.isReady }) { selected = found.first(where: \.isReady)?.serial ?? "" }
                status = found.isEmpty ? "未检测到设备。请连接 USB，或点击「通过 Wi-Fi 连接」。" :
                    found.contains(where: { $0.state == "unauthorized" }) ? "请在手机上确认 USB 调试授权。" : "选择设备后点击连接。"
            } catch { status = error.localizedDescription }
            refreshing = false
        }
    }

    private func makePipeline() -> VideoPipeline {
        generation = UUID()
        let id = generation
        hasFrame = false; active = true
        let mailbox = LatestFrameMailbox { [weak self] frame in
            guard let self, self.generation == id else { return }
            self.canvas?.display(frame)
            if !self.hasFrame { self.hasFrame = true; self.status = self.replaying ? "本机 H.264 离线回放 · 未连接手机" : "\(self.connectionLabel) 已连接 · 可点击、拖动和滚动；键盘暂支持 ASCII" }
        }
        return VideoPipeline(output: { mailbox.submit($0) }, events: { [weak self] event in
            // Only low-frequency session/status messages cross the main actor.
            if case .stream(let stream) = event {
                guard case .session(let size) = stream else { return }
                Task { @MainActor [weak self] in
                    guard let self, self.generation == id else { return }
                    self.size = ScrcpyScreenSize(width: UInt16(clamping: size.width), height: UInt16(clamping: size.height))
                }
            } else {
                Task { @MainActor [weak self] in
                    guard let self, self.generation == id else { return }
                    switch event {
                    case .status(let text): self.status = text
                    case .device(let name): self.title = name
                    case .ended(let error):
                        self.active = false
                        self.status = error ?? (self.replaying ? "离线样本播放完成 · 未连接手机" : "连接已结束")
                    default: break
                    }
                }
            }
        })
    }

    func connect() {
        guard !active, devices.contains(where: { $0.serial == selected && $0.isReady }) else { return }
        replaying = false
        connectionLabel = devices.first(where: { $0.serial == selected })?.connectionLabel ?? ""
        let pipeline = makePipeline()
        self.pipeline = pipeline
        let serial = selected
        let id = generation
        Task {
            do {
                let tools = try await Task.detached { (try ADBTools.discover(), try ServerArtifact.locate()) }.value
                guard generation == id && active else { return }
                pipeline.start(adb: tools.0, serial: serial, serverURL: tools.1)
            } catch { if generation == id { active = false; status = error.localizedDescription } }
        }
    }

    func connectWireless(_ result: WirelessConnection) {
        if active && !replaying && selected == result.device.serial {
            devices = result.devices
            return
        }
        disconnect()
        devices = result.devices; selected = result.device.serial
        connect()
    }

    func demo() {
        guard !active else { return }
        let candidates = [Bundle.main.resourceURL?.appendingPathComponent("real_h264_v5_0_1.bin"),
                          URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent("Tests/Fixtures/real_h264_v5_0_1.bin")]
        guard let url = candidates.compactMap({ $0 }).first(where: { FileManager.default.fileExists(atPath: $0.path) }) else {
            status = "未找到离线视频样本。请使用 scripts/build-app.sh 构建应用"; return
        }
        replaying = true
        connectionLabel = ""
        title = "离线预览"
        let pipeline = makePipeline(); self.pipeline = pipeline
        pipeline.replay(url)
    }

    func disconnect() {
        canvas?.cancelPointer()
        generation = UUID()
        pipeline?.stop(); pipeline = nil
        active = false; hasFrame = false; status = "已断开连接"
        canvas?.clear()
    }
    func send(_ message: ScrcpyControlMessage) { if active && hasFrame && !replaying { pipeline?.send(message) } }
    func key(_ code: UInt32) {
        canvas?.cancelPointer()
        send(.injectKeycode(action: .down, keycode: code, repeatCount: 0, metaState: 0))
        send(.injectKeycode(action: .up, keycode: code, repeatCount: 0, metaState: 0))
    }
}
