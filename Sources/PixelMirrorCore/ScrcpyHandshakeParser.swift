import Foundation

/// Represents the initial metadata sent by `scrcpy-server` on the first connected socket
/// (`DesktopConnection.java` / `server.c`).
public struct ScrcpyHandshakeResult: Sendable, Equatable {
    /// True if a 1-byte dummy byte was consumed (`tunnel_forward=true` mode).
    public let consumedDummyByte: Bool
    /// The 1-byte dummy value read when `tunnelForward == true` (expected `0x00`).
    public let dummyByte: UInt8?
    /// Device model name decoded from the 64-byte null-padded field (with byte 63 forced to `\0` per `server.c:613`).
    public let deviceName: String

    public init(consumedDummyByte: Bool, dummyByte: UInt8?, deviceName: String) {
        self.consumedDummyByte = consumedDummyByte
        self.dummyByte = dummyByte
        self.deviceName = deviceName
    }
}

public enum ScrcpyHandshakeError: Error, Sendable, Equatable, CustomStringConvertible {
    case unexpectedDummyByte(UInt8)
    case invalidDeviceNameUTF8
    case truncatedHandshake(receivedBytes: Int, expectedBytes: Int)
    case parserAlreadyFailed

    public var description: String {
        switch self {
        case .unexpectedDummyByte(let byte):
            return String(format: "Unexpected non-zero dummy byte on forward tunnel: 0x%02x", byte)
        case .invalidDeviceNameUTF8:
            return "Device name metadata (64B) is not valid UTF-8"
        case .truncatedHandshake(let received, let expected):
            return "Truncated first-socket handshake: received \(received) of \(expected) byte(s)"
        case .parserAlreadyFailed:
            return "Handshake parser is already in a failed state"
        }
    }
}

/// Incremental parser for the first socket opened in a `scrcpy v5.0.1` session:
/// - In `tunnelForward == true` mode, first reads 1 dummy byte (`0x00`).
/// - If `sendDeviceMeta == true` (default), reads the 64-byte device name metadata field.
/// - Any bytes pushed beyond the handshake are preserved and returned as `unconsumedTrailingData`
///   so the caller can feed them directly into `ScrcpyStreamParser` or `ScrcpyDeviceMessageParser`.
public struct ScrcpyHandshakeParser: Sendable {
    public static let deviceNameFieldLength = 64

    public let tunnelForward: Bool
    public let sendDeviceMeta: Bool
    public let requireZeroDummyByte: Bool

    public private(set) var result: ScrcpyHandshakeResult?
    private var buffer = Data()
    private var failed = false

    public init(
        tunnelForward: Bool,
        sendDeviceMeta: Bool = true,
        requireZeroDummyByte: Bool = true
    ) {
        self.tunnelForward = tunnelForward
        self.sendDeviceMeta = sendDeviceMeta
        self.requireZeroDummyByte = requireZeroDummyByte
    }

    public var expectedByteCount: Int {
        (tunnelForward ? 1 : 0) + (sendDeviceMeta ? Self.deviceNameFieldLength : 0)
    }

    public var isComplete: Bool {
        result != nil
    }

    /// Feeds bytes into the handshake parser.
    /// Once `expectedByteCount` bytes have been received, populates `result` and returns `(result, trailingBytes)`.
    /// If more bytes are still needed, returns `(nil, Data())`.
    public mutating func push(_ chunk: Data) throws -> (result: ScrcpyHandshakeResult?, trailingBytes: Data) {
        guard !failed else {
            throw ScrcpyHandshakeError.parserAlreadyFailed
        }
        if let existing = result {
            return (existing, chunk)
        }
        if !chunk.isEmpty {
            buffer.append(chunk)
        }

        let needed = expectedByteCount
        guard buffer.count >= needed else {
            return (nil, Data())
        }

        do {
            var cursor = buffer.startIndex
            var dummy: UInt8?

            if tunnelForward {
                let b = buffer[cursor]
                if requireZeroDummyByte && b != 0 {
                    throw ScrcpyHandshakeError.unexpectedDummyByte(b)
                }
                dummy = b
                cursor += 1
            }

            let deviceName: String
            if sendDeviceMeta {
                var rawField = Array(buffer[cursor ..< (cursor + Self.deviceNameFieldLength)])
                // Match server.c:613: `buf[SC_DEVICE_NAME_FIELD_LENGTH - 1] = '\0';`
                rawField[Self.deviceNameFieldLength - 1] = 0
                let nullIndex = rawField.firstIndex(of: 0) ?? (Self.deviceNameFieldLength - 1)
                let nameBytes = rawField[0 ..< nullIndex]
                guard let decoded = String(bytes: nameBytes, encoding: .utf8) else {
                    throw ScrcpyHandshakeError.invalidDeviceNameUTF8
                }
                deviceName = decoded
                cursor += Self.deviceNameFieldLength
            } else {
                deviceName = ""
            }

            let trailing = Data(buffer[cursor ..< buffer.endIndex])
            buffer.removeAll(keepingCapacity: false)

            let parsed = ScrcpyHandshakeResult(
                consumedDummyByte: tunnelForward,
                dummyByte: dummy,
                deviceName: deviceName
            )
            self.result = parsed
            return (parsed, trailing)
        } catch {
            self.failed = true
            throw error
        }
    }

    /// Verifies that the handshake has completed before EOF.
    public mutating func finish() throws {
        guard !failed else {
            throw ScrcpyHandshakeError.parserAlreadyFailed
        }
        guard result != nil else {
            failed = true
            throw ScrcpyHandshakeError.truncatedHandshake(
                receivedBytes: buffer.count,
                expectedBytes: expectedByteCount
            )
        }
    }
}
