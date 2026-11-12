import Darwin
import Foundation
import XCTest
@testable import PixelMirrorCore

final class HostAndStreamTests: XCTestCase {
    func testDeviceLeaseBlocksOverlapAndStaleReleaseCannotReleaseNewOwner() throws {
        let first = try DeviceSessionLease(serial: "test-device")
        XCTAssertThrowsError(try DeviceSessionLease(serial: "test-device"))
        first.release()
        let second = try DeviceSessionLease(serial: "test-device")
        first.release()
        XCTAssertThrowsError(try DeviceSessionLease(serial: "test-device"))
        second.release()
    }
    func testDeviceListPreservesOfflineAndUnauthorizedStates() {
        let devices = ADBDevice.parseList("List of devices attached\nabc device product:oriole model:Pixel_6 transport_id:1\ndef unauthorized usb:1-2\nghi offline model:Pixel_9\n")
        XCTAssertEqual(devices.map(\.state), ["device", "unauthorized", "offline"])
        XCTAssertEqual(devices[0].model, "Pixel 6")
        XCTAssertEqual(devices.filter(\.isReady).count, 1)
    }

    func testArtifactRejectsWrongDigest() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try Data("untrusted replacement".utf8).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        XCTAssertThrowsError(try ServerArtifact.verify(file))
    }

    func testCommandDrainsOutputAndHasDeadline() throws {
        let result = try RunningCommand.run(URL(fileURLWithPath: "/usr/bin/printf"), ["hello"], timeout: 2)
        XCTAssertEqual(result.output, "hello")
        XCTAssertEqual(result.status, 0)
        let start = Date()
        XCTAssertThrowsError(try RunningCommand.run(URL(fileURLWithPath: "/bin/sleep"), ["5"], timeout: 0.05))
        XCTAssertLessThan(Date().timeIntervalSince(start), 2)
    }

    func testStreamFileAcrossSmallChunksAndTruncatedPayload() throws {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Fixtures/sample_v5_0_1_video.bin")
        for size in [1, 7, 64, 65_536] {
            var frames = 0
            let bytes = try StreamFile.read(url, chunkSize: size) { if case .mergedMedia = $0 { frames += 1 } }
            XCTAssertEqual(bytes, 78); XCTAssertEqual(frames, 2)
        }
        let bad = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try Data(contentsOf: url).dropLast().write(to: bad)
        defer { try? FileManager.default.removeItem(at: bad) }
        XCTAssertThrowsError(try StreamFile.read(bad, chunkSize: 3) { _ in })
    }

    func testNonFiniteInputCannotCrashSerialization() throws {
        XCTAssertEqual(ScrcpyControlMessage.floatToU16FixedPoint(.nan), 0)
        XCTAssertEqual(ScrcpyControlMessage.floatToI16FixedPoint(.infinity), 0)
        XCTAssertEqual(ScrcpyControlMessage.floatToI16FixedPoint(-.infinity), 0)
        XCTAssertEqual(NativeMirrorSession.shellQuote("it's a file"), "'it'\\''s a file'")
    }

    func testADBVersionProbeHandlesEveryByteAsSeparateRead() throws {
        let listener = try LocalSocket.listen()
        let token = CancellationToken()
        defer { token.cancel(); listener.socket.interrupt() }
        let done = DispatchGroup(); done.enter()
        let failure = ThreadFailure()
        DispatchQueue.global().async {
            defer { done.leave() }
            do {
                let client = try listener.socket.accept(deadline: Date().addingTimeInterval(3), token: token)
                let request = try client.readExactly(16, deadline: Date().addingTimeInterval(3))
                guard request == Data("000chost:version".utf8) else { throw MirrorError.message("Wrong smart socket request") }
                for byte in "OKAY00040029".utf8 { try client.write(Data([byte])) }
            } catch { failure.set(error) }
        }
        XCTAssertEqual(try ADBServerProbe.version(port: listener.port), 41)
        XCTAssertEqual(done.wait(timeout: .now() + 3), .success)
        XCTAssertNil(failure.value)
    }

    func testSocketReadCanBeCancelledWithoutWaitingForPeer() throws {
        let listener = try LocalSocket.listen()
        let client = try LocalSocket.connect(port: listener.port)
        let server = try listener.socket.accept(deadline: Date().addingTimeInterval(2), token: CancellationToken())
        let token = CancellationToken()
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.05) { token.cancel() }
        let start = Date()
        XCTAssertThrowsError(try client.read(token: token))
        XCTAssertLessThan(Date().timeIntervalSince(start), 1)
        server.interrupt()
    }
}

private final class ThreadFailure: @unchecked Sendable {
    private let lock = NSLock()
    private var error: String?
    func set(_ error: Error) { lock.withLock { self.error = error.localizedDescription } }
    var value: String? { lock.withLock { error } }
}
