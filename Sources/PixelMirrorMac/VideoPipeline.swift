import Foundation
import PixelMirrorCore

/// At most one pending main-thread delivery. New frames replace an older pending frame.
public final class LatestFrameMailbox: @unchecked Sendable {
    private let lock = NSLock()
    private var newest: DecodedVideoFrame?
    private var scheduled = false
    private let deliver: @MainActor @Sendable (DecodedVideoFrame) -> Void
    public init(deliver: @escaping @MainActor @Sendable (DecodedVideoFrame) -> Void) { self.deliver = deliver }
    public func submit(_ frame: DecodedVideoFrame) {
        let schedule = lock.withLock { () -> Bool in
            newest = frame
            if scheduled { return false }
            scheduled = true; return true
        }
        guard schedule else { return }
        DispatchQueue.main.async { [self] in
            let frame = lock.withLock { () -> DecodedVideoFrame? in
                defer { newest = nil; scheduled = false }
                return newest
            }
            if let frame { deliver(frame) }
        }
    }
}

public final class VideoPipeline: @unchecked Sendable {
    private let token = CancellationToken()
    private let decoder: H264Decoder
    private let events: @Sendable (MirrorSessionEvent) -> Void
    private lazy var session = NativeMirrorSession { [weak self] event in self?.receive(event) }
    private var decodeFailure: String?

    public init(output: @escaping @Sendable (DecodedVideoFrame) -> Void,
                events: @escaping @Sendable (MirrorSessionEvent) -> Void) {
        decoder = H264Decoder(output: output)
        self.events = events
    }
    public func start(adb: ADBTools, serial: String, serverURL: URL) { session.start(adb: adb, serial: serial, serverURL: serverURL) }
    public func send(_ message: ScrcpyControlMessage) { session.send(message) }
    public func stop() { token.cancel(); session.stop() }

    private func receive(_ event: MirrorSessionEvent) {
        do {
            if case .stream(let stream) = event {
                switch stream {
                case .session: decoder.reset()
                case .mergedMedia(let packet): try decoder.decode(packet)
                default: break
                }
            }
            if case .ended = event {
                try decoder.finish()
                if let decodeFailure { events(.ended(decodeFailure)); return }
            }
            events(event)
        } catch { decodeFailure = error.localizedDescription; session.stop(); events(.status(error.localizedDescription)) }
    }

    public func replay(_ url: URL) {
        // Initialize the lazy session before worker/stop can access it concurrently.
        _ = session
        DispatchQueue.global(qos: .userInitiated).async { [self] in
            do {
                let file = try FileHandle(forReadingFrom: url)
                defer { try? file.close() }
                var parser = ScrcpyStreamParser()
                var firstPTS: UInt64?
                let start = ProcessInfo.processInfo.systemUptime
                events(.status("播放本机生成的 H.264 测试视频；未连接手机"))
                while let data = try file.read(upToCount: 65_536), !data.isEmpty {
                    try token.check()
                    for event in try parser.push(data) {
                        if case .mergedMedia(let packet) = event, let pts = packet.ptsMicroseconds {
                            if firstPTS == nil { firstPTS = pts }
                            let target = start + Double(pts - (firstPTS ?? pts)) / 1_000_000
                            while ProcessInfo.processInfo.systemUptime < target {
                                try token.check(); Thread.sleep(forTimeInterval: 0.005)
                            }
                        }
                        receive(.stream(event))
                        if decodeFailure != nil { throw MirrorError.message(decodeFailure!) }
                    }
                }
                try parser.finish(); try decoder.finish()
                events(.ended(nil))
            } catch { events(.ended(token.isCancelled ? nil : error.localizedDescription)) }
        }
    }
}
