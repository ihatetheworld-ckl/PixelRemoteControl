import Darwin
import Foundation

/// Owned loopback socket. Stop interrupts I/O with shutdown; close happens once in deinit.
public final class LocalSocket: @unchecked Sendable {
    let fd: Int32
    public init(ownedFD: Int32) {
        fd = ownedFD
        var value: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &value, socklen_t(MemoryLayout.size(ofValue: value)))
        _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)
    }
    deinit { Darwin.close(fd) }
    public func interrupt() { Darwin.shutdown(fd, SHUT_RDWR) }
    public func noDelay() {
        var value: Int32 = 1
        setsockopt(fd, IPPROTO_TCP, TCP_NODELAY, &value, socklen_t(MemoryLayout.size(ofValue: value)))
    }
    private static func address(_ port: UInt16) -> sockaddr_in {
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = port.bigEndian
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        return address
    }
    private static func make() throws -> LocalSocket {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { throw failure("socket") }
        return LocalSocket(ownedFD: fd)
    }
    static func failure(_ operation: String) -> MirrorError {
        .message("\(operation)：\(String(cString: strerror(errno)))")
    }

    public static func connect(port: UInt16, timeout: TimeInterval = 2, token: CancellationToken? = nil) throws -> LocalSocket {
        let socket = try make()
        var address = address(port)
        let status = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.connect(socket.fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        if status != 0 {
            if errno == ECONNREFUSED { throw POSIXError(.ECONNREFUSED) }
            guard errno == EINPROGRESS else { throw failure("connect") }
            try socket.ready(POLLOUT, deadline: Date().addingTimeInterval(timeout), token: token)
            var error: Int32 = 0
            var length = socklen_t(MemoryLayout<Int32>.size)
            guard getsockopt(socket.fd, SOL_SOCKET, SO_ERROR, &error, &length) == 0, error == 0 else {
                if error == ECONNREFUSED { throw POSIXError(.ECONNREFUSED) }
                throw MirrorError.message("本机 TCP 连接失败（\(error)）")
            }
        }
        return socket
    }

    public static func listen() throws -> (socket: LocalSocket, port: UInt16) {
        let socket = try make()
        var address = address(0)
        let result = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.bind(socket.fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        guard result == 0, Darwin.listen(socket.fd, 4) == 0 else { throw failure("listen") }
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let status = withUnsafeMutablePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(socket.fd, $0, &length) }
        }
        guard status == 0 else { throw failure("getsockname") }
        return (socket, UInt16(bigEndian: address.sin_port))
    }

    public func accept(deadline: Date, token: CancellationToken) throws -> LocalSocket {
        while true {
            try ready(POLLIN, deadline: deadline, token: token)
            let child = Darwin.accept(fd, nil, nil)
            if child >= 0 { return LocalSocket(ownedFD: child) }
            if errno != EAGAIN && errno != EINTR { throw Self.failure("accept") }
        }
    }

    private func ready(_ events: Int32, deadline: Date?, token: CancellationToken?) throws {
        while true {
            try token?.check()
            if let deadline, Date() >= deadline { throw MirrorError.timeout("Socket I/O") }
            var info = pollfd(fd: fd, events: Int16(events), revents: 0)
            let remaining = deadline.map { max(1, min(100, Int($0.timeIntervalSinceNow * 1000))) } ?? 100
            let result = Darwin.poll(&info, 1, Int32(remaining))
            if result > 0 { return }
            if result < 0 && errno != EINTR { throw Self.failure("poll") }
        }
    }

    public func read(maxBytes: Int = 65_536, deadline: Date? = nil, token: CancellationToken? = nil) throws -> Data {
        var bytes = [UInt8](repeating: 0, count: maxBytes)
        while true {
            try ready(POLLIN, deadline: deadline, token: token)
            let count = Darwin.recv(fd, &bytes, maxBytes, 0)
            if count >= 0 { return Data(bytes.prefix(count)) }
            if errno != EAGAIN && errno != EINTR { throw Self.failure("recv") }
        }
    }
    public func readExactly(_ count: Int, deadline: Date, token: CancellationToken? = nil) throws -> Data {
        var data = Data()
        while data.count < count {
            let chunk = try read(maxBytes: count - data.count, deadline: deadline, token: token)
            guard !chunk.isEmpty else { throw MirrorError.message("连接在握手完成前关闭") }
            data.append(chunk)
        }
        return data
    }
    public func write(_ data: Data, timeout: TimeInterval = 2, token: CancellationToken? = nil) throws {
        let deadline = Date().addingTimeInterval(timeout)
        try data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            var offset = 0
            while offset < raw.count {
                try ready(POLLOUT, deadline: deadline, token: token)
                let count = Darwin.send(fd, base.advanced(by: offset), raw.count - offset, 0)
                if count > 0 { offset += count }
                else if count == 0 || (errno != EAGAIN && errno != EINTR) { throw Self.failure("send") }
            }
        }
    }
}

public enum ADBServerProbe {
    /// Direct smart-socket request; never starts an ADB daemon or invokes an ADB client.
    public static func version(port: UInt16 = 5037) throws -> UInt32? {
        let socket: LocalSocket
        do { socket = try LocalSocket.connect(port: port, timeout: 1) }
        catch let error as POSIXError where error.code == .ECONNREFUSED { return nil }
        let deadline = Date().addingTimeInterval(2)
        try socket.write(Data("000chost:version".utf8))
        let status = try socket.readExactly(4, deadline: deadline)
        guard status == Data("OKAY".utf8) || status == Data("FAIL".utf8) else { throw MirrorError.message("5037 端口不是可识别的 ADB 服务") }
        let lengthData = try socket.readExactly(4, deadline: deadline)
        guard let text = String(data: lengthData, encoding: .ascii), let count = Int(text, radix: 16), count <= 4096 else {
            throw MirrorError.message("ADB 返回了无效的长度字段")
        }
        let body = try socket.readExactly(count, deadline: deadline)
        guard status == Data("OKAY".utf8), let text = String(data: body, encoding: .ascii), let version = UInt32(text, radix: 16) else {
            throw MirrorError.message("ADB 版本查询失败")
        }
        return version
    }
}
