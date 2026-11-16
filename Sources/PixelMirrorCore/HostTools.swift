import CryptoKit
import Darwin
import Foundation

public enum MirrorError: Error, LocalizedError, Sendable {
    case message(String)
    case cancelled
    case timeout(String)

    public var errorDescription: String? {
        switch self {
        case .message(let text): text
        case .cancelled: "操作已取消"
        case .timeout(let step): "\(step)超时"
        }
    }
}

/// Shared cancellation token; stopping a session never kills unrelated processes.
public final class CancellationToken: @unchecked Sendable {
    private let lock = NSLock()
    private var stopped = false
    public init() {}
    public var isCancelled: Bool { lock.withLock { stopped } }
    public func cancel() { lock.withLock { stopped = true } }
    public func check() throws { if isCancelled { throw MirrorError.cancelled } }
}

public struct CommandResult: Sendable {
    public let status: Int32
    public let output: String
    public func checked() throws -> String {
        guard status == 0 else { throw MirrorError.message(output.isEmpty ? "命令失败（\(status)）" : output) }
        return output
    }
}

/// Drains both output streams even after reaching the diagnostic retention cap.
public final class RunningCommand: @unchecked Sendable {
    private let process: Process
    private let pipe = Pipe()
    private let outputLock = NSLock()
    private let readGroup = DispatchGroup()
    private var bytes = Data()

    public init(executable: URL, arguments: [String], environment: [String: String]? = nil, standardInput: Data? = nil) throws {
        guard (standardInput?.count ?? 0) <= 4096 else { throw MirrorError.message("命令输入过长") }
        process = Process()
        process.executableURL = executable
        process.arguments = arguments
        process.environment = environment
        process.standardOutput = pipe
        process.standardError = pipe
        let input = standardInput.map { _ in Pipe() }
        if let input { process.standardInput = input }
        try process.run()
        if let input, let standardInput {
            try? input.fileHandleForReading.close()
            _ = fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
            try? input.fileHandleForWriting.write(contentsOf: standardInput)
            try? input.fileHandleForWriting.close()
        }
        try? pipe.fileHandleForWriting.close()
        readGroup.enter()
        DispatchQueue.global(qos: .utility).async { [self] in
            defer { readGroup.leave() }
            while let data = try? pipe.fileHandleForReading.read(upToCount: 16_384), !data.isEmpty {
                outputLock.withLock {
                    bytes.append(data)
                    if bytes.count > 131_072 { bytes.removeFirst(bytes.count - 131_072) }
                }
            }
        }
    }

    public var isRunning: Bool { process.isRunning }
    public var output: String { outputLock.withLock { String(decoding: bytes, as: UTF8.self) } }

    public func stop() {
        if process.isRunning { process.terminate() }
        let deadline = Date().addingTimeInterval(0.3)
        while process.isRunning && Date() < deadline { Thread.sleep(forTimeInterval: 0.01) }
        if process.isRunning { Darwin.kill(process.processIdentifier, SIGKILL) }
    }

    public func wait(timeout: TimeInterval, token: CancellationToken? = nil) throws -> CommandResult {
        let deadline = Date().addingTimeInterval(timeout)
        while process.isRunning {
            if token?.isCancelled == true { stop(); throw MirrorError.cancelled }
            if Date() >= deadline { stop(); throw MirrorError.timeout("命令执行") }
            Thread.sleep(forTimeInterval: 0.02)
        }
        process.waitUntilExit()
        _ = readGroup.wait(timeout: .now() + 1)
        return CommandResult(status: process.terminationStatus, output: output.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    public static func run(_ url: URL, _ args: [String], environment: [String: String]? = nil,
                           timeout: TimeInterval = 10, token: CancellationToken? = nil,
                           standardInput: Data? = nil) throws -> CommandResult {
        try token?.check()
        return try RunningCommand(executable: url, arguments: args, environment: environment, standardInput: standardInput)
            .wait(timeout: timeout, token: token)
    }
}

public enum ServerArtifact {
    public static let version = "5.0.1"
    public static let sha256 = "764eb6f79811d5211fe9df341120882ba9994c7a61b897d7bf3fb662e53bc536"
    public static let relativePath = "Tools/scrcpy-server-v5.0.1"

    public static func verify(_ url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hash = SHA256()
        while let data = try handle.read(upToCount: 65_536), !data.isEmpty { hash.update(data: data) }
        let actual = hash.finalize().map { String(format: "%02x", $0) }.joined()
        guard actual == sha256 else { throw MirrorError.message("scrcpy-server SHA-256 不匹配，已拒绝启动") }
        return actual
    }

    public static func locate() throws -> URL {
        let candidates = [Bundle.main.resourceURL?.appendingPathComponent("scrcpy-server-v5.0.1"),
                          URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent(relativePath)]
        guard let url = candidates.compactMap({ $0 }).first(where: { FileManager.default.fileExists(atPath: $0.path) }) else {
            throw MirrorError.message("找不到锁定的 scrcpy-server。请使用 scripts/build-app.sh 构建应用")
        }
        _ = try verify(url)
        return url
    }
}

public struct ADBDevice: Sendable, Equatable, Identifiable {
    public let serial: String
    public let state: String
    public let model: String
    public var id: String { serial }
    public var isReady: Bool { state == "device" }
    public var isWireless: Bool { serial.contains("._adb-tls-connect._tcp") || (try? WirelessEndpoint(serial)) != nil }
    public var connectionLabel: String { isWireless ? "Wi-Fi" : "USB" }

    public static func parseList(_ output: String) -> [ADBDevice] {
        output.split(whereSeparator: \.isNewline).compactMap { line in
            let words = line.split(whereSeparator: \.isWhitespace).map(String.init)
            guard words.count >= 2, !line.hasPrefix("List "), !line.hasPrefix("*"), !line.hasPrefix("adb:") else { return nil }
            let model = words.first(where: { $0.hasPrefix("model:") }).map { String($0.dropFirst(6)).replacingOccurrences(of: "_", with: " ") } ?? words[0]
            return ADBDevice(serial: words[0], state: words[1], model: model)
        }
    }
}

public struct ADBTools: Sendable {
    public let executable: URL
    public let versionText: String
    public let protocolVersion: UInt32
    public let serverPort: UInt16

    public init(executable: URL, versionText: String, protocolVersion: UInt32, serverPort: UInt16 = 5037) {
        self.executable = executable; self.versionText = versionText
        self.protocolVersion = protocolVersion; self.serverPort = serverPort
    }

    public static func discover(preferred: String? = nil) throws -> ADBTools {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let paths = [preferred, "\(home)/Library/Android/sdk/platform-tools/adb", "/opt/homebrew/bin/adb", "/usr/local/bin/adb"].compactMap { $0 }
        for path in paths where FileManager.default.isExecutableFile(atPath: path) {
            let url = URL(fileURLWithPath: path)
            guard let result = try? RunningCommand.run(url, ["version"]), result.status == 0,
                  let line = result.output.split(separator: "\n").first,
                  let raw = line.split(separator: ".").last, let version = UInt32(raw) else { continue }
            return ADBTools(executable: url, versionText: result.output, protocolVersion: version)
        }
        throw MirrorError.message("未找到 ADB。请先安装 Android Platform-Tools，然后重试")
    }

    public var environment: [String: String] {
        var env = ProcessInfo.processInfo.environment
        env.removeValue(forKey: "ANDROID_ADB_SERVER_PORT")
        env.removeValue(forKey: "ADB_SERVER_PORT")
        env["ADB_SERVER_SOCKET"] = "tcp:127.0.0.1:\(serverPort)"
        return env
    }

    public func checkServer() throws -> UInt32? {
        let active = try ADBServerProbe.version(port: serverPort)
        if let active, active != protocolVersion {
            throw MirrorError.message("共享 ADB 协议为 \(active)，当前客户端为 \(protocolVersion)。为避免重启其他工具的服务，已停止调用")
        }
        return active
    }

    public func run(_ args: [String], timeout: TimeInterval = 10, token: CancellationToken? = nil) throws -> String {
        _ = try checkServer()
        return try RunningCommand.run(executable, args, environment: environment, timeout: timeout, token: token).checked()
    }

    public func devices() throws -> [ADBDevice] {
        // Explicit UI action may start a missing daemon. A mismatched existing daemon is never restarted.
        ADBDevice.parseList(try run(["devices", "-l"]))
    }
}
