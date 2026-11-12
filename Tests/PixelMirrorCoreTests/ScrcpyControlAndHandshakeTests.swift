import XCTest
@testable import PixelMirrorCore

final class ScrcpyControlAndHandshakeTests: XCTestCase {

    // MARK: - Handshake Parser Tests (Dummy Byte + 64B Device Meta)

    func testReverseAndForwardHandshakeWithEverySplitPoint() throws {
        // Construct a 64-byte device metadata block for "Pixel 9 Pro"
        var meta = [UInt8](repeating: 0, count: 64)
        let nameBytes = Array("Pixel 9 Pro".utf8)
        meta.replaceSubrange(0..<nameBytes.count, with: nameBytes)
        // Put non-zero garbage after the first null byte to ensure termination at first '\0'
        meta[20] = 0x41
        meta[63] = 0xFF // server.c forces byte 63 to '\0'

        let trailing = Data([0x68, 0x32, 0x36, 0x34]) // "h264"

        // 1. Reverse mode (no dummy byte, 64B meta + 4B trailing)
        let reverseStream = Data(meta) + trailing
        for split in 0...reverseStream.count {
            var parser = ScrcpyHandshakeParser(tunnelForward: false)
            let p1 = Data(reverseStream.prefix(split))
            let p2 = Data(reverseStream.suffix(reverseStream.count - split))

            let r1 = try parser.push(p1)
            let r2 = try parser.push(p2)
            try parser.finish()

            let finalResult = r1.result ?? r2.result
            let combinedTrailing = r1.trailingBytes + r2.trailingBytes
            XCTAssertEqual(finalResult, ScrcpyHandshakeResult(consumedDummyByte: false, dummyByte: nil, deviceName: "Pixel 9 Pro"))
            XCTAssertEqual(combinedTrailing, trailing, "Trailing mismatch at split \(split)")
        }

        // 2. Forward mode (1B dummy 0x00 + 64B meta + 4B trailing)
        let forwardStream = Data([0x00]) + Data(meta) + trailing
        for split in 0...forwardStream.count {
            var parser = ScrcpyHandshakeParser(tunnelForward: true)
            let p1 = Data(forwardStream.prefix(split))
            let p2 = Data(forwardStream.suffix(forwardStream.count - split))

            let r1 = try parser.push(p1)
            let r2 = try parser.push(p2)
            try parser.finish()

            let finalResult = r1.result ?? r2.result
            let combinedTrailing = r1.trailingBytes + r2.trailingBytes
            XCTAssertEqual(finalResult, ScrcpyHandshakeResult(consumedDummyByte: true, dummyByte: 0x00, deviceName: "Pixel 9 Pro"))
            XCTAssertEqual(combinedTrailing, trailing, "Forward trailing mismatch at split \(split)")
        }
    }

    func testHandshakeForcesByte63NullAndRejectsTruncationAndBadDummyByte() throws {
        // 64 bytes of 'A' without any null terminator -> byte 63 must be forced to '\0', yielding 63 'A's
        let allAs = Data(repeating: 0x41, count: 64)
        var p1 = ScrcpyHandshakeParser(tunnelForward: false)
        let out = try p1.push(allAs)
        try p1.finish()
        XCTAssertEqual(out.result?.deviceName, String(repeating: "A", count: 63))

        // Non-zero dummy byte rejected when requireZeroDummyByte == true
        var p2 = ScrcpyHandshakeParser(tunnelForward: true, requireZeroDummyByte: true)
        XCTAssertThrowsError(try p2.push(Data([0x01]) + allAs)) { err in
            XCTAssertEqual(err as? ScrcpyHandshakeError, .unexpectedDummyByte(0x01))
        }

        // Truncated handshake (63 bytes in reverse mode)
        var p3 = ScrcpyHandshakeParser(tunnelForward: false)
        _ = try p3.push(Data(repeating: 0x41, count: 63))
        XCTAssertThrowsError(try p3.finish()) { err in
            XCTAssertEqual(err as? ScrcpyHandshakeError, .truncatedHandshake(receivedBytes: 63, expectedBytes: 64))
        }
    }

    // MARK: - Official scrcpy v5.0.1 Control Message Serialization Vectors (test_control_msg_serialize.c)

    func testOfficialControlMessageByteVectors() throws {
        // 1. INJECT_KEYCODE (test_control_msg_serialize.c:17)
        let keyMsg = ScrcpyControlMessage.injectKeycode(
            action: .up,
            keycode: 0x42, // AKEYCODE_ENTER (66)
            repeatCount: 5,
            metaState: 0x41 // AMETA_SHIFT_ON | AMETA_SHIFT_LEFT_ON
        )
        XCTAssertEqual(try keyMsg.serialize(), Data([
            0x00,
            0x01,
            0x00, 0x00, 0x00, 0x42,
            0x00, 0x00, 0x00, 0x05,
            0x00, 0x00, 0x00, 0x41
        ]))

        // 2. INJECT_TEXT (test_control_msg_serialize.c:42)
        let textMsg = ScrcpyControlMessage.injectText("hello, world!")
        XCTAssertEqual(try textMsg.serialize(), Data([
            0x01,
            0x00, 0x00, 0x00, 0x0d,
            0x68, 0x65, 0x6c, 0x6c, 0x6f, 0x2c, 0x20, 0x77, 0x6f, 0x72, 0x6c, 0x64, 0x21
        ]))

        // 3. INJECT_TOUCH_EVENT (test_control_msg_serialize.c:85)
        let touchMsg = ScrcpyControlMessage.injectTouchEvent(
            action: .down,
            pointerId: 0x1234567887654321,
            position: ScrcpyPosition(x: 100, y: 200, width: 1080, height: 1920),
            pressure: 1.0,
            actionButton: 1,
            buttons: 1
        )
        XCTAssertEqual(try touchMsg.serialize(), Data([
            0x02,
            0x00,
            0x12, 0x34, 0x56, 0x78, 0x87, 0x65, 0x43, 0x21,
            0x00, 0x00, 0x00, 0x64, 0x00, 0x00, 0x00, 0xc8,
            0x04, 0x38, 0x07, 0x80,
            0xff, 0xff,
            0x00, 0x00, 0x00, 0x01,
            0x00, 0x00, 0x00, 0x01
        ]))

        // 4. INJECT_SCROLL_EVENT (test_control_msg_serialize.c:124)
        let scrollMsg = ScrcpyControlMessage.injectScrollEvent(
            position: ScrcpyPosition(x: 260, y: 1026, width: 1080, height: 1920),
            hScroll: 16.0,
            vScroll: -16.0,
            buttons: 1
        )
        XCTAssertEqual(try scrollMsg.serialize(), Data([
            0x03,
            0x00, 0x00, 0x01, 0x04, 0x00, 0x00, 0x04, 0x02,
            0x04, 0x38, 0x07, 0x80,
            0x7f, 0xff,
            0x80, 0x00,
            0x00, 0x00, 0x00, 0x01
        ]))

        // 5. SET_CLIPBOARD (test_control_msg_serialize.c:242)
        let clipMsg = ScrcpyControlMessage.setClipboard(
            sequence: 0x0102030405060708,
            text: "hello, world!",
            paste: true
        )
        XCTAssertEqual(try clipMsg.serialize(), Data([
            0x09,
            0x01, 0x02, 0x03, 0x04, 0x05, 0x06, 0x07, 0x08,
            0x01,
            0x00, 0x00, 0x00, 0x0d,
            0x68, 0x65, 0x6c, 0x6c, 0x6f, 0x2c, 0x20, 0x77, 0x6f, 0x72, 0x6c, 0x64, 0x21
        ]))

        // 6. SET_DISPLAY_POWER, BACK_OR_SCREEN_ON, GET_CLIPBOARD, UHID, RESIZE_DISPLAY, SCAN_FILE
        XCTAssertEqual(try ScrcpyControlMessage.backOrScreenOn(action: .up).serialize(), Data([0x04, 0x01]))
        XCTAssertEqual(try ScrcpyControlMessage.getClipboard(copyKey: .copy).serialize(), Data([0x08, 0x01]))
        XCTAssertEqual(try ScrcpyControlMessage.setDisplayPower(on: true).serialize(), Data([0x0a, 0x01]))
        XCTAssertEqual(try ScrcpyControlMessage.setDisplayPower(on: false).serialize(), Data([0x0a, 0x00]))
        XCTAssertEqual(try ScrcpyControlMessage.rotateDevice.serialize(), Data([0x0b]))
        XCTAssertEqual(
            try ScrcpyControlMessage.uhidCreate(
                id: 42,
                vendorId: 0x1234,
                productId: 0x5678,
                name: "ABC",
                reportDescriptor: Data([1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11])
            ).serialize(),
            Data([
                0x0c,
                0x00, 42,
                0x12, 0x34,
                0x56, 0x78,
                3, 65, 66, 67,
                0x00, 11,
                1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11
            ])
        )
        XCTAssertEqual(
            try ScrcpyControlMessage.uhidInput(id: 42, data: Data([1, 2, 3, 4, 5])).serialize(),
            Data([0x0d, 0x00, 42, 0x00, 5, 1, 2, 3, 4, 5])
        )
        XCTAssertEqual(try ScrcpyControlMessage.uhidDestroy(id: 42).serialize(), Data([0x0e, 0x00, 42]))
        XCTAssertEqual(try ScrcpyControlMessage.resizeDisplay(width: 1920, height: 1080).serialize(), Data([0x15, 0x07, 0x80, 0x04, 0x38]))
    }

    func testUTF8SafeTruncationNeverSplitsMultiByteCodepointsAndRespectsLimits() throws {
        // 1. 101 three-byte Chinese characters ("中" = E4 B8 AD, 303 bytes total).
        // INJECT_TEXT max is 300 bytes -> must truncate cleanly to exactly 100 characters (300 bytes).
        let chinese101 = String(repeating: "中", count: 101)
        let serialized1 = try ScrcpyControlMessage.injectText(chinese101).serialize()
        XCTAssertEqual(serialized1.count, 1 + 4 + 300)

        // 2. 1 byte ASCII ('a') + 100 three-byte Chinese characters ("中", 301 bytes total).
        // Byte 300 falls after 'a' + 99 * 3 = 298 bytes (2 bytes into the 100th '中').
        // Must NOT split the 100th '中'; truncated length must be 298 bytes, and payload must be valid UTF-8!
        let mixed = "a" + String(repeating: "中", count: 100)
        let serialized2 = try ScrcpyControlMessage.injectText(mixed).serialize()
        let lenField = (UInt32(serialized2[1]) << 24)
                     | (UInt32(serialized2[2]) << 16)
                     | (UInt32(serialized2[3]) << 8)
                     | UInt32(serialized2[4])
        XCTAssertEqual(lenField, 298)
        XCTAssertEqual(serialized2.count, 5 + 298)
        let payloadString = String(data: serialized2.subdata(in: 5..<serialized2.count), encoding: .utf8)
        XCTAssertEqual(payloadString, "a" + String(repeating: "中", count: 99))

        // 3. SET_CLIPBOARD max length: (1 << 18) - 14 = 262,130 bytes
        let overMaxClip = String(repeating: "x", count: ScrcpyControlMessage.clipboardTextMaxBytes + 50)
        let clipData = try ScrcpyControlMessage.setClipboard(sequence: 99, text: overMaxClip, paste: false).serialize()
        XCTAssertEqual(clipData.count, ScrcpyControlMessage.maxMessageSize) // 10 + 4 + 262,130 == 262,144
    }

    // MARK: - Device Message Deserialization Tests (test_device_msg_deserialize.c)

    func testDeviceMessageIncrementalParsingAcrossAllSplitPoints() throws {
        // Concatenate all 3 official DeviceMessage types:
        // 1. CLIPBOARD ("ABC"): 00 00000003 414243 (8 bytes)
        // 2. ACK_CLIPBOARD (0x0102030405060708): 01 0102030405060708 (9 bytes)
        // 3. UHID_OUTPUT (id=42, size=5, [1,2,3,4,5]): 02 002A 0005 0102030405 (10 bytes)
        let stream = Data([
            0x00, 0x00, 0x00, 0x00, 0x03, 0x41, 0x42, 0x43,
            0x01, 0x01, 0x02, 0x03, 0x04, 0x05, 0x06, 0x07, 0x08,
            0x02, 0x00, 42, 0x00, 5, 1, 2, 3, 4, 5
        ])
        let expected: [ScrcpyDeviceMessage] = [
            .clipboard("ABC"),
            .ackClipboard(sequence: 0x0102030405060708),
            .uhidOutput(id: 42, data: Data([1, 2, 3, 4, 5]))
        ]

        // Test every 2-way split point
        for split in 0...stream.count {
            var parser = ScrcpyDeviceMessageParser()
            var out: [ScrcpyDeviceMessage] = []
            out.append(contentsOf: try parser.push(Data(stream.prefix(split))))
            out.append(contentsOf: try parser.push(Data(stream.suffix(stream.count - split))))
            try parser.finish()
            XCTAssertEqual(out, expected, "Mismatch at split \(split)")
        }

        // Test 1-byte-at-a-time streaming
        var byteParser = ScrcpyDeviceMessageParser()
        var byteOut: [ScrcpyDeviceMessage] = []
        for b in stream {
            byteOut.append(contentsOf: try byteParser.push(Data([b])))
        }
        try byteParser.finish()
        XCTAssertEqual(byteOut, expected)
    }

    func testDeviceMessageRejectsUnknownTypeOversizedClipboardAndTruncation() {
        // Unknown type 0x03
        var p1 = ScrcpyDeviceMessageParser()
        XCTAssertThrowsError(try p1.push(Data([0x03, 0x00]))) { err in
            XCTAssertEqual(err as? ScrcpyDeviceMessageError, .unknownMessageType(0x03))
        }

        // Malicious clipboard length > 262,139 (e.g. 0x00040000 = 262,144)
        var p2 = ScrcpyDeviceMessageParser()
        XCTAssertThrowsError(try p2.push(Data([0x00, 0x00, 0x04, 0x00, 0x00]))) { err in
            XCTAssertEqual(
                err as? ScrcpyDeviceMessageError,
                .clipboardPayloadTooLarge(size: 0x0004_0000, maxAllowed: ScrcpyDeviceMessageParser.defaultMaxClipboardBytes)
            )
        }

        // Truncated ACK_CLIPBOARD (only 8 bytes instead of 9)
        var p3 = ScrcpyDeviceMessageParser()
        _ = try? p3.push(Data([0x01, 0x01, 0x02, 0x03, 0x04, 0x05, 0x06, 0x07]))
        XCTAssertThrowsError(try p3.finish()) { err in
            XCTAssertEqual(err as? ScrcpyDeviceMessageError, .truncatedMessage(remainingBytes: 8))
        }
    }
}
