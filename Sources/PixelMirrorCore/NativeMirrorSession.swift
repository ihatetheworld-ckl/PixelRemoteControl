import Foundation

public enum MirrorSessionEvent: Sendable {
    case status(String)
    case device(String)
    case stream(ScrcpyStreamEvent)
    case ended(String?)
}

/// One device, one owned session. Video and control have independent I/O queues.
public final class NativeMirrorSession: MirrorSessionBackend, @unchecked Sendable {
    public let kind: MirrorBackendKind = .nativeStream
    private let token = CancellationToken()
    private let lock = NSLock()
    private let worker = DispatchQueue(label: "PixelMirror.session", qos: .userInteractive)
    private let controls = DispatchQueue(label: "PixelMirror.control", qos: .userInteractive)
    private var ownedSockets: [LocalSocket] = []
    private var control: LocalSocket?
    private var server: RunningCommand?
    private var inputQueueSize = 0
    private var started = false
    private var endReason: String?
    private let onEvent: @Sendable (MirrorSessionEvent) -> Void

    public init(onEvent: @escaping @Sendable (MirrorSessionEvent) -> Void) { self.onEvent = onEvent }

    public func start(adb: ADBTools, serial: String, serverURL: URL, forceForward: Bool = false) {
        guard lock.withLock({ if started { return false }; started = true; return true }) else { return }
        worker.async { [self] in
            do { try run(adb: adb, serial: serial, serverURL: serverURL, forceForward: forceForward) }
            catch { if !token.isCancelled { onEvent(.ended(error.localizedDescription)); return } }
            onEvent(.ended(lock.withLock { endReason }))
        }
    }

    public func stop(reason: String? = nil) {
        if let reason { lock.withLock { endReason = reason } }
        token.cancel()
        let sockets = lock.withLock { ownedSockets }
        sockets.forEach { $0.interrupt() }
        // The worker owns process termination and exact tunnel/JAR cleanup.
    }

    public func send(_ message: ScrcpyControlMessage) {
        let admission = lock.withLock { () -> Int in
            guard !token.isCancelled, control != nil else { return 0 }
            guard inputQueueSize < 128 else { return 2 }
            inputQueueSize += 1
            return 1
        }
        if admission == 2 { stop(reason: "控制通道拥塞，已断开以避免继续积压输入"); return }
        guard admission == 1 else { return }
        controls.async { [self] in
            defer { lock.withLock { inputQueueSize -= 1 } }
            do {
                let socket = lock.withLock { control }
                let bytes = try message.serialize()
                try socket?.write(bytes, token: token)
                MirrorInputTrace.record("WIRE_INPUT type=\(message.messageType.rawValue) bytes=\(bytes.count)")
            } catch {
                if !token.isCancelled { stop(reason: "控制连接已中断：\(error.localizedDescription)") }
            }
        }
    }

    private func own(_ socket: LocalSocket) throws -> LocalSocket {
        try token.check()
        lock.withLock { ownedSockets.append(socket) }
        try token.check()
        return socket
    }

    private func run(adb: ADBTools, serial: String, serverURL: URL, forceForward: Bool) throws {
        let lease = try DeviceSessionLease(serial: serial)
        defer { lease.release() }
        _ = try ServerArtifact.verify(serverURL)
        try token.check()
        let scid = String(format: "%08x", UInt32.random(in: 0...0x7fff_ffff))
        let socketName = "localabstract:scrcpy_\(scid)"
        let remotePath = "/data/local/tmp/scrcpy-server-\(scid).jar"
        var tunnelRemoval: [String]?
        var pushed = false
        var process: RunningCommand?

        defer {
            let sockets = lock.withLock { () -> [LocalSocket] in
                let sockets = ownedSockets; ownedSockets = []; control = nil; server = nil
                return sockets
            }
            sockets.forEach { $0.interrupt() }
            // Terminating the local adb child is not proof of remote cleanup.
            if let process {
                let deadline = Date().addingTimeInterval(0.7)
                while process.isRunning && Date() < deadline { Thread.sleep(forTimeInterval: 0.02) }
                process.stop()
            }
            if let args = tunnelRemoval { _ = try? adb.run(["-s", serial] + args, timeout: 3) }
            if pushed { _ = try? adb.run(["-s", serial, "shell", "rm", "-f", remotePath], timeout: 3) }
        }

        onEvent(.status("校验服务端并推送到所选设备…"))
        _ = try adb.run(["-s", serial, "push", serverURL.path, remotePath], timeout: 30, token: token)
        pushed = true

        var forward = forceForward
        var listener: LocalSocket?
        var port: UInt16 = 0
        if !forward {
            let listening = try LocalSocket.listen()
            listener = try own(listening.socket)
            port = listening.port
            do {
                _ = try adb.run(["-s", serial, "reverse", "--no-rebind", socketName, "tcp:\(port)"], token: token)
                tunnelRemoval = ["reverse", "--remove", socketName]
            } catch {
                try token.check()
                listener?.interrupt(); listener = nil; forward = true
                onEvent(.status("Reverse 不可用，尝试 Forward…"))
            }
        }
        if forward {
            let output = try adb.run(["-s", serial, "forward", "--no-rebind", "tcp:0", socketName], token: token)
            guard let actualPort = UInt16(output.trimmingCharacters(in: .whitespacesAndNewlines)), actualPort > 0 else {
                throw MirrorError.message("ADB 未返回动态转发端口：\(output)")
            }
            port = actualPort
            tunnelRemoval = ["forward", "--remove", "tcp:\(port)"]
        }

        try token.check()
        _ = try adb.checkServer()
        let arguments = ["app_process", "/", "com.genymobile.scrcpy.Server", ServerArtifact.version,
                         "scid=\(scid)", "log_level=info", "video=true", "audio=false", "control=true",
                         "video_codec=h264", "max_size=1920", "max_fps=60", "video_bit_rate=8000000",
                         "keep_active=true", "cleanup=true", "clipboard_autosync=false", "tunnel_forward=\(forward)"]
        let shell = "CLASSPATH=\(Self.shellQuote(remotePath)) " + arguments.map(Self.shellQuote).joined(separator: " ")
        process = try RunningCommand(executable: adb.executable, arguments: ["-s", serial, "shell", shell], environment: adb.environment)
        lock.withLock { server = process }
        let deadline = Date().addingTimeInterval(15)
        onEvent(.status("正在建立\(forward ? " Forward" : " Reverse")视频与控制连接…"))
        let video: LocalSocket
        let controlSocket: LocalSocket
        if forward {
            var first: LocalSocket?
            while Date() < deadline {
                try token.check()
                if process?.isRunning == false { throw MirrorError.message("手机服务端退出：\(process?.output ?? "")") }
                do {
                    let candidate = try LocalSocket.connect(port: port, timeout: 1, token: token)
                    let dummy = try candidate.readExactly(1, deadline: min(deadline, Date().addingTimeInterval(1)), token: token)
                    guard dummy == Data([0]) else { throw MirrorError.message("Forward 握手无效") }
                    first = candidate; break
                } catch { try token.check(); Thread.sleep(forTimeInterval: 0.1) }
            }
            guard let first else { throw MirrorError.timeout("视频握手；\(process?.output ?? "")") }
            video = try own(first)
            controlSocket = try own(LocalSocket.connect(port: port, timeout: 2, token: token))
        } else {
            guard let listener else { throw MirrorError.message("本地监听已关闭") }
            video = try own(listener.accept(deadline: deadline, token: token))
            controlSocket = try own(listener.accept(deadline: deadline, token: token))
        }
        controlSocket.noDelay()
        lock.withLock { control = controlSocket }
        if let args = tunnelRemoval {
            _ = try adb.run(["-s", serial] + args, token: token)
            tunnelRemoval = nil
        }
        listener?.interrupt()
        let meta = try video.readExactly(64, deadline: deadline, token: token)
        var handshake = ScrcpyHandshakeParser(tunnelForward: false)
        let result = try handshake.push(meta)
        onEvent(.device(result.result?.deviceName ?? "Pixel"))

        // Drain the control channel without reading/synchronizing the Mac pasteboard.
        let controlDone = DispatchGroup()
        controlDone.enter()
        DispatchQueue.global(qos: .utility).async { [self] in
            defer { controlDone.leave() }
            var parser = ScrcpyDeviceMessageParser()
            do {
                while !token.isCancelled {
                    let data = try controlSocket.read(token: token)
                    if data.isEmpty { if !token.isCancelled { stop(reason: "手机控制通道已关闭") }; break }
                    _ = try parser.push(data)
                }
            } catch { if !token.isCancelled { stop(reason: "手机控制通道异常：\(error.localizedDescription)") } }
        }
        defer { controlSocket.interrupt(); _ = controlDone.wait(timeout: .now() + 1) }
        var parser = ScrcpyStreamParser()
        var receivedFrame = false
        let firstFrameDeadline = Date().addingTimeInterval(20)
        onEvent(.status("已连接，等待首帧…"))
        while !token.isCancelled {
            let data = try video.read(deadline: receivedFrame ? nil : firstFrameDeadline, token: token)
            if data.isEmpty { try parser.finish(); break }
            for event in try parser.push(data) {
                if case .codec(let codec) = event, codec != .h264 { throw MirrorError.message("当前原生原型仅支持 H.264") }
                if case .streamDisabled = event { throw MirrorError.message("手机未提供视频流") }
                if case .mergedMedia = event { receivedFrame = true }
                onEvent(.stream(event))
            }
        }
    }

    public static func shellQuote(_ string: String) -> String {
        "'" + string.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}

/// A closing session keeps its lease until cleanup finishes; a stale release cannot remove a new owner.
final class DeviceSessionLease: @unchecked Sendable {
    private final class Registry: @unchecked Sendable {
        let lock = NSLock()
        var owners: [String: UUID] = [:]
    }
    private static let registry = Registry()
    private let serial: String
    private let id = UUID()
    init(serial: String) throws {
        self.serial = serial
        try Self.registry.lock.withLock {
            guard Self.registry.owners[serial] == nil else { throw MirrorError.message("该设备的上一会话尚未退出，请稍后重试") }
            Self.registry.owners[serial] = id
        }
    }
    func release() {
        Self.registry.lock.withLock {
            if Self.registry.owners[serial] == id { Self.registry.owners.removeValue(forKey: serial) }
        }
    }
    deinit { release() }
}
