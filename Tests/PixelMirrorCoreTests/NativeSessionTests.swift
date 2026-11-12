import Foundation
import XCTest
@testable import PixelMirrorCore

final class NativeSessionTests: XCTestCase {
    func testReverseAndForwardCarryVideoAndInputAndCleanOnlyOwnedRules() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        for forward in [false, true] {
            let temporary = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: temporary) }
            let fake = temporary.appendingPathComponent("adb")
            try FileManager.default.copyItem(at: root.appendingPathComponent("Tests/Fixtures/fake-adb.py"), to: fake)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fake.path)
            let config: [String: Any] = ["forward": forward, "fixture": root.appendingPathComponent("Tests/Fixtures/real_h264_v5_0_1.bin").path]
            try JSONSerialization.data(withJSONObject: config).write(to: temporary.appendingPathComponent("config.json"))

            let listener = try LocalSocket.listen()
            let token = CancellationToken()
            let probeDone = DispatchGroup(); probeDone.enter()
            DispatchQueue.global().async {
                defer { probeDone.leave() }
                while !token.isCancelled {
                    do {
                        let client = try listener.socket.accept(deadline: Date().addingTimeInterval(10), token: token)
                        _ = try client.readExactly(16, deadline: Date().addingTimeInterval(2))
                        try client.write(Data("OKAY00040029".utf8))
                    } catch { break }
                }
            }
            defer { token.cancel(); listener.socket.interrupt(); _ = probeDone.wait(timeout: .now() + 2) }
            let adb = ADBTools(executable: fake, versionText: "fixture", protocolVersion: 41, serverPort: listener.port)
            let result = SessionCapture()
            let session = NativeMirrorSession { result.record($0) }
            defer { session.stop() }
            session.start(adb: adb, serial: "fixture-pixel", serverURL: root.appendingPathComponent(ServerArtifact.relativePath))
            let frameDeadline = Date().addingTimeInterval(8)
            while result.frameCount < 60 && !result.ended && Date() < frameDeadline { Thread.sleep(forTimeInterval: 0.01) }
            XCTAssertEqual(result.frameCount, 60, "mode forward=\(forward); error=\(result.error ?? "none")")
            XCTAssertEqual(result.name, "Fixture Pixel")
            session.send(.injectKeycode(action: .down, keycode: 3, repeatCount: 0, metaState: 0))
            session.send(.injectKeycode(action: .up, keycode: 3, repeatCount: 0, metaState: 0))
            let controls = temporary.appendingPathComponent("control.bin")
            let inputDeadline = Date().addingTimeInterval(3)
            while ((try? Data(contentsOf: controls).count) ?? 0) < 28 && Date() < inputDeadline { Thread.sleep(forTimeInterval: 0.01) }
            let data = try Data(contentsOf: controls)
            XCTAssertEqual(data.count, 28)
            XCTAssertEqual(Array(data.prefix(6)), [0, 0, 0, 0, 0, 3])
            session.stop()
            let stopDeadline = Date().addingTimeInterval(6)
            while !result.ended && Date() < stopDeadline { Thread.sleep(forTimeInterval: 0.01) }
            XCTAssertTrue(result.ended)
            XCTAssertNil(result.error)
            let commands = try String(contentsOf: temporary.appendingPathComponent("commands.jsonl"), encoding: .utf8)
            XCTAssertFalse(commands.contains("kill-server"))
            XCTAssertFalse(commands.contains("--remove-all"))
            XCTAssertTrue(commands.contains("--remove"))
            XCTAssertTrue(commands.contains("scrcpy_"))
        }
    }
}

private final class SessionCapture: @unchecked Sendable {
    private let lock = NSLock()
    private var frames = 0
    private var device: String?
    private var finished = false
    private var failure: String?
    var frameCount: Int { lock.withLock { frames } }
    var name: String? { lock.withLock { device } }
    var ended: Bool { lock.withLock { finished } }
    var error: String? { lock.withLock { failure } }
    func record(_ event: MirrorSessionEvent) {
        lock.withLock {
            switch event {
            case .stream(.mergedMedia): frames += 1
            case .device(let name): device = name
            case .ended(let error): finished = true; failure = error
            default: break
            }
        }
    }
}
