import Darwin
import Foundation

public struct WirelessEndpoint: Sendable, Equatable {
    public let host: String
    public let port: UInt16
    public var address: String { host.contains(":") ? "[\(host)]:\(port)" : "\(host):\(port)" }

    public init(_ text: String) throws {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let host: String, rawPort: String
        if value.hasPrefix("["), let end = value.firstIndex(of: "]"), value[value.index(after: end)...].hasPrefix(":") {
            host = String(value[value.index(after: value.startIndex)..<end])
            rawPort = String(value[value.index(end, offsetBy: 2)...])
            let parts = host.split(separator: "%", omittingEmptySubsequences: false)
            var bytes = in6_addr()
            guard parts.count <= 2, let ip = parts.first, inet_pton(AF_INET6, String(ip), &bytes) == 1,
                  parts.count == 1 || (!parts[1].isEmpty && parts[1].allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || "_.-".contains($0)) })) else {
                throw Self.invalid
            }
        } else {
            let parts = value.split(separator: ":", omittingEmptySubsequences: false)
            guard parts.count == 2 else { throw Self.invalid }
            host = String(parts[0]); rawPort = String(parts[1])
            guard !host.isEmpty, host.utf8.count <= 253 else { throw Self.invalid }
            if host.allSatisfy({ $0.isNumber || $0 == "." }) {
                var bytes = in_addr()
                guard inet_pton(AF_INET, host, &bytes) == 1 else { throw Self.invalid }
            } else {
                let labels = host.split(separator: ".", omittingEmptySubsequences: false)
                guard labels.allSatisfy({ label in
                    !label.isEmpty && label.count <= 63 && label.first != "-" && label.last != "-" &&
                    label.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }
                }) else { throw Self.invalid }
            }
        }
        guard !rawPort.isEmpty, rawPort.allSatisfy({ $0.isASCII && $0.isNumber }),
              let port = UInt16(rawPort), port > 0 else { throw Self.invalid }
        self.host = host; self.port = port
    }
    private static var invalid: MirrorError { .message("请输入手机显示的 IP 地址和端口，例如 192.168.1.20:37000；IPv6 使用 [地址]:端口。") }
}

public struct ADBWirelessService: Sendable, Equatable, Identifiable {
    public enum Kind: String, Sendable { case pairing = "_adb-tls-pairing._tcp", connect = "_adb-tls-connect._tcp" }
    public let name: String
    public let kind: Kind
    public let endpoint: WirelessEndpoint
    public var id: String { "\(name).\(kind.rawValue)@\(endpoint.address)" }
    public var serial: String { "\(name).\(kind.rawValue)" }

    public static func parseList(_ output: String) -> [ADBWirelessService] {
        var seen = Set<String>()
        return output.split(whereSeparator: \.isNewline).compactMap { line in
            let words = line.split(whereSeparator: \.isWhitespace).map(String.init)
            guard words.count == 3,
                  let kind = Kind(rawValue: words[1].trimmingCharacters(in: CharacterSet(charactersIn: "."))),
                  let endpoint = try? WirelessEndpoint(words[2]) else { return nil }
            let service = ADBWirelessService(name: words[0].trimmingCharacters(in: CharacterSet(charactersIn: ".")),
                                             kind: kind, endpoint: endpoint)
            return seen.insert(service.id).inserted ? service : nil
        }
    }
}

public struct WirelessConnection: Sendable {
    public let device: ADBDevice
    public let devices: [ADBDevice]
}

extension ADBTools {
    public func wirelessServices(token: CancellationToken? = nil) throws -> [ADBWirelessService] {
        ADBWirelessService.parseList(try run(["mdns", "services"], timeout: 8, token: token))
    }

    public func pairWireless(_ endpoint: WirelessEndpoint, code: String, token: CancellationToken? = nil) throws {
        guard code.count == 6, code.allSatisfy({ $0.isASCII && $0.isNumber }) else {
            throw MirrorError.message("请输入手机配对弹窗中的 6 位数字配对码。")
        }
        _ = try checkServer()
        // Read the code from a private pipe, not the process argument list or a file.
        let result = try RunningCommand.run(executable, ["pair", endpoint.address], environment: environment,
            timeout: 45, token: token, standardInput: Data((code + "\n").utf8))
        guard result.status == 0, result.output.localizedCaseInsensitiveContains("successfully paired") else {
            // A child may echo its input on failure; never propagate the raw pairing output.
            throw MirrorError.message("配对失败。请保持手机配对弹窗打开，检查配对地址和最新配对码后重试。")
        }
    }

    public func connectWireless(_ endpoint: WirelessEndpoint, token: CancellationToken? = nil) throws -> WirelessConnection {
        let output = try run(["connect", endpoint.address], timeout: 15, token: token)
        // adb connect can exit with status zero even when connection fails.
        guard output.split(whereSeparator: \.isNewline).contains(where: {
            $0.hasPrefix("connected to ") || $0.hasPrefix("already connected to ")
        }) else {
            throw MirrorError.message("无线连接失败。请检查手机无线调试主页的连接端口、同一 Wi-Fi 及局域网访问权限。\n\(output)")
        }
        var found = ADBDevice.parseList(try run(["devices", "-l"], token: token))
        if let device = found.first(where: { $0.serial == endpoint.address && $0.isReady }) {
            return WirelessConnection(device: device, devices: found)
        }
        if let services = try? wirelessServices(token: token),
           let service = services.first(where: { $0.kind == .connect && $0.endpoint == endpoint }),
           let device = found.first(where: { $0.serial == service.serial && $0.isReady }) {
            return WirelessConnection(device: device, devices: found)
        }
        // ADB may expose a service name in `devices` while accepting the endpoint as an alias.
        guard try run(["-s", endpoint.address, "get-state"], timeout: 8, token: token)
            .trimmingCharacters(in: .whitespacesAndNewlines) == "device" else {
            throw MirrorError.message("无线连接尚未就绪。请保持无线调试开启后重试。")
        }
        let model = try run(["-s", endpoint.address, "shell", "getprop", "ro.product.model"], timeout: 8, token: token)
        let device = ADBDevice(serial: endpoint.address, state: "device", model: model.isEmpty ? "Pixel" : model)
        found.append(device)
        return WirelessConnection(device: device, devices: found)
    }
}
