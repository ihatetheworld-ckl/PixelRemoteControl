import Foundation
import XCTest
@testable import PixelMirrorCore

final class WirelessADBTests: XCTestCase {
    func testEndpointAcceptsIPv4IPv6AndLocalHostname() throws {
        XCTAssertEqual(try WirelessEndpoint(" 192.0.2.10:37000 \n").address, "192.0.2.10:37000")
        XCTAssertEqual(try WirelessEndpoint("[fe80::1%en0]:37000").address, "[fe80::1%en0]:37000")
        XCTAssertEqual(try WirelessEndpoint("pixel.local:37000").host, "pixel.local")
    }
    func testEndpointRejectsAmbiguousInvalidAndOptionLikeInput() {
        for value in ["192.0.2.10", "192.0.2.10:0", "192.0.2.10:65536", "999.0.0.1:37000",
                      "fe80::1:37000", "[::1]:", "[::x]:37000", "[::1%]:37000", "-host:37000",
                      "https://pixel:37000", "pixel host:37000", "pixel.local:37\n000", "pixel;id:37000"] {
            XCTAssertThrowsError(try WirelessEndpoint(value), value)
        }
    }
    func testDiscoveryKeepsTLSOnlyAndDeduplicates() throws {
        let output = """
        List of discovered mdns services
        adb-fixture _adb._tcp 192.0.2.10:5555
        adb-fixture _adb-tls-connect._tcp 192.0.2.10:37000
        adb-fixture _adb-tls-connect._tcp 192.0.2.10:37000
        adb-fixture _adb-tls-pairing._tcp. [fe80::1%en0]:37123
        malformed _adb-tls-connect._tcp no-port
        """
        let services = ADBWirelessService.parseList(output)
        XCTAssertEqual(services.count, 2)
        XCTAssertEqual(services[0].serial, "adb-fixture._adb-tls-connect._tcp")
        XCTAssertEqual(services[1].kind, .pairing)
    }
    func testDeviceListDistinguishesUSBAndWireless() {
        let devices = ADBDevice.parseList("""
        List of devices attached
        fixture-usb device model:Fixture_Pixel usb:1-2
        adb-fixture._adb-tls-connect._tcp device model:Fixture_Pixel
        192.0.2.10:37000 device model:Fixture_Pixel
        [::1]:37000 device model:Fixture_Pixel
        """)
        XCTAssertEqual(devices.map(\.connectionLabel), ["USB", "Wi-Fi", "Wi-Fi", "Wi-Fi"])
    }
    func testPairingCodeUsesStdinAndNotArguments() throws {
        let fixture = try WirelessFixture()
        try fixture.adb.pairWireless(try WirelessEndpoint("192.0.2.10:37123"), code: "012345")
        XCTAssertEqual(try String(contentsOf: fixture.root.appendingPathComponent("stdin.txt"), encoding: .utf8), "012345\n")
        XCTAssertEqual(try fixture.commands(), [["pair", "192.0.2.10:37123"]])
    }
    func testPairingFailureRedactsCodeAndInvalidCodeDoesNotRunADB() throws {
        let fixture = try WirelessFixture(config: ["pair_failure": true])
        let endpoint = try WirelessEndpoint("192.0.2.10:37123")
        XCTAssertThrowsError(try fixture.adb.pairWireless(endpoint, code: "12\n345"))
        XCTAssertTrue(try fixture.commands().isEmpty)
        XCTAssertThrowsError(try fixture.adb.pairWireless(endpoint, code: "012345")) { error in
            XCTAssertFalse(error.localizedDescription.contains("012345"))
        }
    }
    func testExitZeroConnectionFailureIsRejected() throws {
        let fixture = try WirelessFixture(config: ["connect_failure": true])
        XCTAssertThrowsError(try fixture.adb.connectWireless(WirelessEndpoint("192.0.2.10:37000")))
        XCTAssertEqual(try fixture.commands().count, 1)
    }
    func testConnectSelectsReadyEndpointDevice() throws {
        let fixture = try WirelessFixture()
        let result = try fixture.adb.connectWireless(WirelessEndpoint("192.0.2.10:37000"))
        XCTAssertEqual(result.device.serial, "192.0.2.10:37000")
        XCTAssertTrue(result.device.isReady && result.device.isWireless)
    }
    func testConnectResolvesExistingMDNSAlias() throws {
        let fixture = try WirelessFixture(config: ["device": "mdns"])
        let result = try fixture.adb.connectWireless(WirelessEndpoint("192.0.2.10:37000"))
        XCTAssertEqual(result.device.serial, "adb-fixture._adb-tls-connect._tcp")
        XCTAssertEqual(result.devices.count, 1)
    }
    func testManualConnectionWithoutMDNSVerifiesTargetReadiness() throws {
        let fixture = try WirelessFixture(config: ["device": "none", "mdns": false])
        let result = try fixture.adb.connectWireless(WirelessEndpoint("192.0.2.10:37000"))
        XCTAssertEqual(result.device.model, "Fixture Pixel")
        XCTAssertTrue(try fixture.commands().contains(["-s", "192.0.2.10:37000", "get-state"]))
        let offline = try WirelessFixture(config: ["device": "none", "mdns": false, "state": "offline"])
        XCTAssertThrowsError(try offline.adb.connectWireless(WirelessEndpoint("192.0.2.10:37000")))
    }
    func testPairingCanBeCancelledAndServerMismatchNeverRunsCommand() throws {
        let fixture = try WirelessFixture(config: ["delay": 20])
        let token = CancellationToken()
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.1) { token.cancel() }
        let start = Date()
        XCTAssertThrowsError(try fixture.adb.pairWireless(WirelessEndpoint("192.0.2.10:37123"), code: "012345", token: token))
        XCTAssertLessThan(Date().timeIntervalSince(start), 2)
        let mismatch = try WirelessFixture(serverVersion: 42)
        XCTAssertThrowsError(try mismatch.adb.pairWireless(WirelessEndpoint("192.0.2.10:37123"), code: "012345"))
        XCTAssertTrue(try mismatch.commands().isEmpty)
    }
}

private final class WirelessFixture {
    let root: URL
    let adb: ADBTools
    private let listener: LocalSocket
    private let token = CancellationToken()
    private let finished = DispatchGroup()

    init(config: [String: Any] = [:], serverVersion: UInt32 = 41) throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let source = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Fixtures/fake-wireless-adb.py")
        let fake = root.appendingPathComponent("adb")
        try FileManager.default.copyItem(at: source, to: fake)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fake.path)
        try JSONSerialization.data(withJSONObject: config).write(to: root.appendingPathComponent("config.json"))
        let listening = try LocalSocket.listen()
        listener = listening.socket
        adb = ADBTools(executable: fake, versionText: "fixture", protocolVersion: 41, serverPort: listening.port)
        let token = token, listener = listener, done = finished
        let response = Data(("OKAY0004" + String(format: "%04x", serverVersion)).utf8)
        done.enter()
        DispatchQueue.global().async {
            defer { done.leave() }
            while !token.isCancelled {
                do {
                    let client = try listener.accept(deadline: Date().addingTimeInterval(10), token: token)
                    _ = try client.readExactly(16, deadline: Date().addingTimeInterval(2))
                    try client.write(response)
                } catch { break }
            }
        }
    }
    func commands() throws -> [[String]] {
        let url = root.appendingPathComponent("commands.jsonl")
        guard FileManager.default.fileExists(atPath: url.path) else { return [] }
        return try String(contentsOf: url, encoding: .utf8).split(separator: "\n").map {
            try JSONDecoder().decode([String].self, from: Data($0.utf8))
        }
    }
    deinit {
        token.cancel(); listener.interrupt(); _ = finished.wait(timeout: .now() + 2)
        try? FileManager.default.removeItem(at: root)
    }
}
