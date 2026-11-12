import Foundation

// MARK: - Android Input Constants & Coordinate Types (scrcpy v5.0.1)

public enum AndroidKeyEventAction: UInt8, Sendable, Equatable {
    case down = 0
    case up = 1
    case multiple = 2
}

public enum AndroidMotionEventAction: UInt8, Sendable, Equatable {
    case down = 0
    case up = 1
    case move = 2
    case cancel = 3
    case outside = 4
    case pointerDown = 5
    case pointerUp = 6
    case hoverMove = 7
    case scroll = 8
    case hoverEnter = 9
    case hoverExit = 10
    case buttonPress = 11
    case buttonRelease = 12
}

public enum ScrcpyCopyKey: UInt8, Sendable, Equatable {
    case none = 0
    case copy = 1
    case cut = 2
}

public struct ScrcpyScreenSize: Sendable, Equatable {
    public let width: UInt16
    public let height: UInt16

    public init(width: UInt16, height: UInt16) {
        self.width = width
        self.height = height
    }
}

public struct ScrcpyPoint: Sendable, Equatable {
    public let x: Int32
    public let y: Int32

    public init(x: Int32, y: Int32) {
        self.x = x
        self.y = y
    }
}

public struct ScrcpyPosition: Sendable, Equatable {
    public let point: ScrcpyPoint
    public let screenSize: ScrcpyScreenSize

    public init(point: ScrcpyPoint, screenSize: ScrcpyScreenSize) {
        self.point = point
        self.screenSize = screenSize
    }

    public init(x: Int32, y: Int32, width: UInt16, height: UInt16) {
        self.point = ScrcpyPoint(x: x, y: y)
        self.screenSize = ScrcpyScreenSize(width: width, height: height)
    }
}

public enum ScrcpyPointerID {
    public static let mouse: UInt64 = UInt64(bitPattern: -1)
    public static let genericFinger: UInt64 = UInt64(bitPattern: -2)
    public static let virtualFinger: UInt64 = UInt64(bitPattern: -3)
}

// MARK: - Control Message Types (Client -> Server, scrcpy v5.0.1 control_msg.h)

public enum ScrcpyControlMessageType: UInt8, Sendable, Equatable {
    case injectKeycode = 0
    case injectText = 1
    case injectTouchEvent = 2
    case injectScrollEvent = 3
    case backOrScreenOn = 4
    case expandNotificationPanel = 5
    case expandSettingsPanel = 6
    case collapsePanels = 7
    case getClipboard = 8
    case setClipboard = 9
    case setDisplayPower = 10
    case rotateDevice = 11
    case uhidCreate = 12
    case uhidInput = 13
    case uhidDestroy = 14
    case openHardKeyboardSettings = 15
    case startApp = 16
    case resetVideo = 17
    case cameraSetTorch = 18
    case cameraZoomIn = 19
    case cameraZoomOut = 20
    case resizeDisplay = 21
    case scanFile = 22
}

public enum ScrcpyControlMessageError: Error, Sendable, Equatable, CustomStringConvertible {
    case uhidReportDescriptorTooLarge(size: Int, maxAllowed: Int)
    case uhidInputDataTooLarge(size: Int, maxAllowed: Int)

    public var description: String {
        switch self {
        case .uhidReportDescriptorTooLarge(let size, let maxAllowed):
            return "UHID report descriptor size \(size) exceeds maximum \(maxAllowed) bytes"
        case .uhidInputDataTooLarge(let size, let maxAllowed):
            return "UHID input payload size \(size) exceeds maximum \(maxAllowed) bytes"
        }
    }
}

/// Control messages sent from client to `scrcpy-server` v5.0.1.
/// Verified against `app/src/control_msg.h` and `app/src/control_msg.c`.
public enum ScrcpyControlMessage: Sendable, Equatable {
    public static let maxMessageSize = 1 << 18 // 262,144 bytes (256 KiB)
    public static let injectTextMaxBytes = 300
    public static let clipboardTextMaxBytes = (1 << 18) - 14 // 262,130 bytes
    public static let scanFilePathMaxBytes = 256
    public static let uhidNameMaxBytes = 127
    public static let startAppNameMaxBytes = 255
    public static let uhidMaxDataBytes = 4096

    case injectKeycode(action: AndroidKeyEventAction, keycode: UInt32, repeatCount: UInt32, metaState: UInt32)
    case injectText(String)
    case injectTouchEvent(
        action: AndroidMotionEventAction,
        pointerId: UInt64,
        position: ScrcpyPosition,
        pressure: Float,
        actionButton: UInt32,
        buttons: UInt32
    )
    case injectScrollEvent(
        position: ScrcpyPosition,
        hScroll: Float,
        vScroll: Float,
        buttons: UInt32
    )
    case backOrScreenOn(action: AndroidKeyEventAction)
    case expandNotificationPanel
    case expandSettingsPanel
    case collapsePanels
    case getClipboard(copyKey: ScrcpyCopyKey)
    /// Note: Receiving `ackClipboard(sequence)` from the server only confirms protocol handling of `setClipboard`,
    /// NOT that the target Android application has consumed `KEYCODE_PASTE` or accepted the text.
    case setClipboard(sequence: UInt64, text: String, paste: Bool)
    case setDisplayPower(on: Bool)
    case rotateDevice
    case uhidCreate(id: UInt16, vendorId: UInt16, productId: UInt16, name: String?, reportDescriptor: Data)
    case uhidInput(id: UInt16, data: Data)
    case uhidDestroy(id: UInt16)
    case openHardKeyboardSettings
    case startApp(name: String)
    case resetVideo
    case cameraSetTorch(on: Bool)
    case cameraZoomIn
    case cameraZoomOut
    case resizeDisplay(width: UInt16, height: UInt16)
    case scanFile(path: String)

    public var messageType: ScrcpyControlMessageType {
        switch self {
        case .injectKeycode: return .injectKeycode
        case .injectText: return .injectText
        case .injectTouchEvent: return .injectTouchEvent
        case .injectScrollEvent: return .injectScrollEvent
        case .backOrScreenOn: return .backOrScreenOn
        case .expandNotificationPanel: return .expandNotificationPanel
        case .expandSettingsPanel: return .expandSettingsPanel
        case .collapsePanels: return .collapsePanels
        case .getClipboard: return .getClipboard
        case .setClipboard: return .setClipboard
        case .setDisplayPower: return .setDisplayPower
        case .rotateDevice: return .rotateDevice
        case .uhidCreate: return .uhidCreate
        case .uhidInput: return .uhidInput
        case .uhidDestroy: return .uhidDestroy
        case .openHardKeyboardSettings: return .openHardKeyboardSettings
        case .startApp: return .startApp
        case .resetVideo: return .resetVideo
        case .cameraSetTorch: return .cameraSetTorch
        case .cameraZoomIn: return .cameraZoomIn
        case .cameraZoomOut: return .cameraZoomOut
        case .resizeDisplay: return .resizeDisplay
        case .scanFile: return .scanFile
        }
    }

    /// Matches `sc_control_msg_is_droppable` in `control_msg.c`.
    public var isDroppable: Bool {
        switch self {
        case .uhidCreate, .uhidDestroy:
            return false
        default:
            return true
        }
    }

    /// Serializes the control message into its wire representation matching `sc_control_msg_serialize`.
    public func serialize() throws -> Data {
        var out = Data()
        out.append(messageType.rawValue)

        switch self {
        case let .injectKeycode(action, keycode, repeatCount, metaState):
            out.reserveCapacity(14)
            out.append(action.rawValue)
            out.appendUInt32BE(keycode)
            out.appendUInt32BE(repeatCount)
            out.appendUInt32BE(metaState)

        case let .injectText(text):
            out.appendLengthPrefixedUTF8(text, maxBytes: Self.injectTextMaxBytes)

        case let .injectTouchEvent(action, pointerId, position, pressure, actionButton, buttons):
            out.reserveCapacity(32)
            out.append(action.rawValue)
            out.appendUInt64BE(pointerId)
            out.appendPosition(position)
            out.appendUInt16BE(Self.floatToU16FixedPoint(pressure))
            out.appendUInt32BE(actionButton)
            out.appendUInt32BE(buttons)

        case let .injectScrollEvent(position, hScroll, vScroll, buttons):
            out.reserveCapacity(21)
            out.appendPosition(position)
            let hNorm = min(max(hScroll / 16.0, -1.0), 1.0)
            let vNorm = min(max(vScroll / 16.0, -1.0), 1.0)
            let hFixed = UInt16(bitPattern: Self.floatToI16FixedPoint(hNorm))
            let vFixed = UInt16(bitPattern: Self.floatToI16FixedPoint(vNorm))
            out.appendUInt16BE(hFixed)
            out.appendUInt16BE(vFixed)
            out.appendUInt32BE(buttons)

        case let .backOrScreenOn(action):
            out.append(action.rawValue)

        case .expandNotificationPanel,
             .expandSettingsPanel,
             .collapsePanels,
             .rotateDevice,
             .openHardKeyboardSettings,
             .resetVideo,
             .cameraZoomIn,
             .cameraZoomOut:
            break

        case let .getClipboard(copyKey):
            out.append(copyKey.rawValue)

        case let .setClipboard(sequence, text, paste):
            out.appendUInt64BE(sequence)
            out.append(paste ? 1 : 0)
            out.appendLengthPrefixedUTF8(text, maxBytes: Self.clipboardTextMaxBytes)

        case let .setDisplayPower(on):
            out.append(on ? 1 : 0)

        case let .uhidCreate(id, vendorId, productId, name, reportDescriptor):
            guard reportDescriptor.count <= Int(UInt16.max) else {
                throw ScrcpyControlMessageError.uhidReportDescriptorTooLarge(
                    size: reportDescriptor.count,
                    maxAllowed: Int(UInt16.max)
                )
            }
            out.appendUInt16BE(id)
            out.appendUInt16BE(vendorId)
            out.appendUInt16BE(productId)
            out.appendTinyLengthPrefixedUTF8(name ?? "", maxBytes: Self.uhidNameMaxBytes)
            out.appendUInt16BE(UInt16(reportDescriptor.count))
            out.append(reportDescriptor)

        case let .uhidInput(id, data):
            guard data.count <= Self.uhidMaxDataBytes && data.count <= Int(UInt16.max) else {
                throw ScrcpyControlMessageError.uhidInputDataTooLarge(
                    size: data.count,
                    maxAllowed: Self.uhidMaxDataBytes
                )
            }
            out.appendUInt16BE(id)
            out.appendUInt16BE(UInt16(data.count))
            out.append(data)

        case let .uhidDestroy(id):
            out.appendUInt16BE(id)

        case let .startApp(name):
            out.appendTinyLengthPrefixedUTF8(name, maxBytes: Self.startAppNameMaxBytes)

        case let .cameraSetTorch(on):
            out.append(on ? 1 : 0)

        case let .resizeDisplay(width, height):
            out.appendUInt16BE(width)
            out.appendUInt16BE(height)

        case let .scanFile(path):
            out.appendLengthPrefixedUTF8(path, maxBytes: Self.scanFilePathMaxBytes)
        }

        return out
    }

    // MARK: - Exact Fixed-Point & UTF-8 Truncation Helpers (util/binary.h & util/str.c)

    /// Exact port of `sc_float_to_u16fp` in `app/src/util/binary.h`.
    public static func floatToU16FixedPoint(_ f: Float) -> UInt16 {
        guard f.isFinite else { return 0 }
        let clamped = min(max(f, 0.0), 1.0)
        var u = UInt32(clamped * Float(1 << 16))
        if u >= 0xffff {
            u = 0xffff
        }
        return UInt16(u)
    }

    /// Exact port of `sc_float_to_i16fp` in `app/src/util/binary.h`.
    public static func floatToI16FixedPoint(_ f: Float) -> Int16 {
        guard f.isFinite else { return 0 }
        let clamped = min(max(f, -1.0), 1.0)
        var i = Int32(clamped * Float(1 << 15))
        if i < -0x8000 {
            i = -0x8000
        } else if i >= 0x7fff {
            i = 0x7fff
        }
        return Int16(i)
    }

    /// Exact port of `sc_str_utf8_truncation_index` in `app/src/util/str.c`:
    /// Returns a slice of UTF-8 bytes of length `<= maxBytes` without splitting a multi-byte codepoint.
    public static func utf8TruncatedBytes(_ string: String, maxBytes: Int) -> [UInt8] {
        guard maxBytes > 0 else { return [] }
        let utf8 = Array(string.utf8)
        if utf8.count <= maxBytes {
            return utf8
        }
        var len = maxBytes
        // While utf8[len] is a UTF-8 continuation byte (10xxxxxx), step back to the start of the codepoint
        while len > 0 && (utf8[len] & 0x80) != 0 && (utf8[len] & 0xc0) != 0xc0 {
            len -= 1
        }
        return Array(utf8[0 ..< len])
    }
}

// MARK: - Device Message Types & Incremental Parser (Server -> Client, device_msg.h / device_msg.c)

public enum ScrcpyDeviceMessage: Sendable, Equatable {
    /// Device clipboard changed (`DEVICE_MSG_TYPE_CLIPBOARD = 0`).
    case clipboard(String)
    /// Protocol-level acknowledgement for `setClipboard(sequence:)` (`DEVICE_MSG_TYPE_ACK_CLIPBOARD = 1`).
    /// IMPORTANT: `Controller.setClipboard` sends this immediately after queuing an async `KEYCODE_PASTE`
    /// (and even if `Device.setClipboardText` returned `false`). It MUST NOT be treated as confirmation
    /// that the target Android application has finished pasting or consuming the clipboard text.
    case ackClipboard(sequence: UInt64)
    /// UHID output report from the device (`DEVICE_MSG_TYPE_UHID_OUTPUT = 2`).
    case uhidOutput(id: UInt16, data: Data)
}

public enum ScrcpyDeviceMessageError: Error, Sendable, Equatable, CustomStringConvertible {
    case unknownMessageType(UInt8)
    case clipboardPayloadTooLarge(size: UInt32, maxAllowed: UInt32)
    case invalidClipboardUTF8
    case truncatedMessage(remainingBytes: Int)
    case parserAlreadyFailed

    public var description: String {
        switch self {
        case .unknownMessageType(let raw):
            return "Unknown device message type: \(raw)"
        case .clipboardPayloadTooLarge(let size, let maxAllowed):
            return "Device clipboard message length \(size) exceeds maximum \(maxAllowed) bytes"
        case .invalidClipboardUTF8:
            return "Device clipboard payload is not valid UTF-8"
        case .truncatedMessage(let remaining):
            return "Truncated device message stream at EOF with \(remaining) unconsumed byte(s)"
        case .parserAlreadyFailed:
            return "Device message parser is in a terminal error state"
        }
    }
}

/// Incremental, memory-bounded parser for `DeviceMessage` packets received on the control socket.
/// Verified against `app/src/device_msg.h` and `app/src/device_msg.c` in `scrcpy v5.0.1`.
public struct ScrcpyDeviceMessageParser: Sendable {
    public static let defaultMaxClipboardBytes: UInt32 = (1 << 18) - 5 // 262,139 bytes (DEVICE_MSG_TEXT_MAX_LENGTH)

    public let maxClipboardBytes: UInt32
    private var buffer = Data()
    private var failed = false

    public init(maxClipboardBytes: UInt32 = ScrcpyDeviceMessageParser.defaultMaxClipboardBytes) {
        self.maxClipboardBytes = maxClipboardBytes
    }

    public var bufferedByteCount: Int {
        buffer.count
    }

    public mutating func push(_ chunk: Data) throws -> [ScrcpyDeviceMessage] {
        guard !failed else {
            throw ScrcpyDeviceMessageError.parserAlreadyFailed
        }
        if chunk.isEmpty {
            return []
        }

        buffer.append(chunk)
        var messages: [ScrcpyDeviceMessage] = []

        do {
            while !buffer.isEmpty {
                let typeByte = buffer[buffer.startIndex]
                switch typeByte {
                case 0: // DEVICE_MSG_TYPE_CLIPBOARD
                    guard buffer.count >= 5 else {
                        return messages
                    }
                    let textLength = readUInt32BE(at: 1)
                    guard textLength <= maxClipboardBytes else {
                        throw ScrcpyDeviceMessageError.clipboardPayloadTooLarge(
                            size: textLength,
                            maxAllowed: maxClipboardBytes
                        )
                    }
                    let totalFrameSize = 5 + Int(textLength)
                    guard buffer.count >= totalFrameSize else {
                        return messages
                    }
                    let start = buffer.startIndex + 5
                    let textBytes = buffer[start ..< (start + Int(textLength))]
                    guard let decoded = String(data: Data(textBytes), encoding: .utf8) else {
                        throw ScrcpyDeviceMessageError.invalidClipboardUTF8
                    }
                    consumeBytes(totalFrameSize)
                    messages.append(.clipboard(decoded))

                case 1: // DEVICE_MSG_TYPE_ACK_CLIPBOARD
                    guard buffer.count >= 9 else {
                        return messages
                    }
                    let seq = readUInt64BE(at: 1)
                    consumeBytes(9)
                    messages.append(.ackClipboard(sequence: seq))

                case 2: // DEVICE_MSG_TYPE_UHID_OUTPUT
                    guard buffer.count >= 5 else {
                        return messages
                    }
                    let id = readUInt16BE(at: 1)
                    let size = Int(readUInt16BE(at: 3))
                    let totalFrameSize = 5 + size
                    guard buffer.count >= totalFrameSize else {
                        return messages
                    }
                    let start = buffer.startIndex + 5
                    let payload = Data(buffer[start ..< (start + size)])
                    consumeBytes(totalFrameSize)
                    messages.append(.uhidOutput(id: id, data: payload))

                default:
                    throw ScrcpyDeviceMessageError.unknownMessageType(typeByte)
                }
            }
            return messages
        } catch {
            self.failed = true
            throw error
        }
    }

    public mutating func finish() throws {
        guard !failed else {
            throw ScrcpyDeviceMessageError.parserAlreadyFailed
        }
        guard buffer.isEmpty else {
            failed = true
            throw ScrcpyDeviceMessageError.truncatedMessage(remainingBytes: buffer.count)
        }
    }

    private func readUInt16BE(at offset: Int) -> UInt16 {
        let base = buffer.startIndex + offset
        return (UInt16(buffer[base]) << 8) | UInt16(buffer[base + 1])
    }

    private func readUInt32BE(at offset: Int) -> UInt32 {
        let base = buffer.startIndex + offset
        return (UInt32(buffer[base]) << 24)
             | (UInt32(buffer[base + 1]) << 16)
             | (UInt32(buffer[base + 2]) << 8)
             | UInt32(buffer[base + 3])
    }

    private func readUInt64BE(at offset: Int) -> UInt64 {
        let high = UInt64(readUInt32BE(at: offset))
        let low = UInt64(readUInt32BE(at: offset + 4))
        return (high << 32) | low
    }

    private mutating func consumeBytes(_ count: Int) {
        if count == buffer.count {
            buffer.removeAll(keepingCapacity: true)
        } else {
            buffer.removeFirst(count)
        }
    }
}

// MARK: - Private Data Serialization Extensions

private extension Data {
    mutating func appendUInt16BE(_ value: UInt16) {
        append(UInt8((value >> 8) & 0xff))
        append(UInt8(value & 0xff))
    }

    mutating func appendUInt32BE(_ value: UInt32) {
        append(UInt8((value >> 24) & 0xff))
        append(UInt8((value >> 16) & 0xff))
        append(UInt8((value >> 8) & 0xff))
        append(UInt8(value & 0xff))
    }

    mutating func appendUInt64BE(_ value: UInt64) {
        appendUInt32BE(UInt32((value >> 32) & 0xffff_ffff))
        appendUInt32BE(UInt32(value & 0xffff_ffff))
    }

    mutating func appendPosition(_ position: ScrcpyPosition) {
        appendUInt32BE(UInt32(bitPattern: position.point.x))
        appendUInt32BE(UInt32(bitPattern: position.point.y))
        appendUInt16BE(position.screenSize.width)
        appendUInt16BE(position.screenSize.height)
    }

    mutating func appendLengthPrefixedUTF8(_ string: String, maxBytes: Int) {
        let bytes = ScrcpyControlMessage.utf8TruncatedBytes(string, maxBytes: maxBytes)
        appendUInt32BE(UInt32(bytes.count))
        append(contentsOf: bytes)
    }

    mutating func appendTinyLengthPrefixedUTF8(_ string: String, maxBytes: Int) {
        let cappedMax = Swift.min(maxBytes, 0xff)
        let bytes = ScrcpyControlMessage.utf8TruncatedBytes(string, maxBytes: cappedMax)
        append(UInt8(bytes.count))
        append(contentsOf: bytes)
    }
}
