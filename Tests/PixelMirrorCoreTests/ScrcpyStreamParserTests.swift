import XCTest
@testable import PixelMirrorCore

final class ScrcpyStreamParserTests: XCTestCase {

    // MARK: - Hex Helper

    private func dataFromHex(_ hex: String) -> Data {
        let clean = hex.filter { !$0.isWhitespace && $0 != "_" }
        precondition(clean.count % 2 == 0, "Hex string must have an even number of digits")
        var data = Data(capacity: clean.count / 2)
        var index = clean.startIndex
        while index < clean.endIndex {
            let next = clean.index(index, offsetBy: 2)
            let byte = UInt8(clean[index..<next], radix: 16)!
            data.append(byte)
            index = next
        }
        return data
    }

    // MARK: - Fixed Independent Binary Vector for scrcpy v5.0.1 Video Stream

    /// Independent hand-assembled hex vector matching `Streamer.java` and `demuxer.c` in `scrcpy v5.0.1`:
    /// 1. 4B Codec Header: `68 32 36 34` ("h264")
    /// 2. 12B Initial Session Packet: `80 00 00 00` (MSB=1, clientResized=0), width=1080 (`00 00 04 38`), height=2400 (`00 00 09 60`)
    /// 3. 12B Config Packet #1 (stale): `40 00 00 00 00 00 00 00` (Bit 62=1), size=4 (`00 00 00 04`), payload=`00 00 00 01`
    /// 4. 12B Config Packet #2 (replaces #1): `40 00 00 00 00 00 00 00` (Bit 62=1), size=5 (`00 00 00 05`), payload=`00 00 00 01 67`
    /// 5. 12B Key Media Packet #1: `20 00 00 00 00 00 03 E8` (Bit 61=1, PTS=1000us), size=3 (`00 00 00 03`), payload=`65 88 84`
    ///    -> Merged payload must be `[00 00 00 01 67] + [65 88 84]` (8 bytes), and pendingConfig cleared!
    /// 6. 12B Non-Key Media Packet #2: `00 00 00 00 00 00 41 1A` (Bit 62=0, Bit 61=0, PTS=16666us), size=2 (`00 00 00 02`), payload=`41 9A`
    ///    -> Merged payload must be `[41 9A]` (2 bytes, no config prepended).
    private var canonicalVideoStreamHex: String {
        """
        68323634
        80000000 00000438 00000960
        40000000 00000000 00000004 00000001
        40000000 00000000 00000005 0000000167
        20000000 000003E8 00000003 658884
        00000000 0000411A 00000002 419A
        """
    }

    private var expectedCanonicalEvents: [ScrcpyStreamEvent] {
        [
            .codec(.h264),
            .session(ScrcpySessionPacket(width: 1080, height: 2400, clientResized: false)),
            .media(ScrcpyMediaPacket(isConfig: true, isKeyFrame: false, ptsMicroseconds: nil, payload: dataFromHex("00000001"))),
            .media(ScrcpyMediaPacket(isConfig: true, isKeyFrame: false, ptsMicroseconds: nil, payload: dataFromHex("0000000167"))),
            .media(ScrcpyMediaPacket(isConfig: false, isKeyFrame: true, ptsMicroseconds: 1000, payload: dataFromHex("658884"))),
            .mergedMedia(ScrcpyMediaPacket(isConfig: false, isKeyFrame: true, ptsMicroseconds: 1000, payload: dataFromHex("0000000167658884"))),
            .media(ScrcpyMediaPacket(isConfig: false, isKeyFrame: false, ptsMicroseconds: 16666, payload: dataFromHex("419A"))),
            .mergedMedia(ScrcpyMediaPacket(isConfig: false, isKeyFrame: false, ptsMicroseconds: 16666, payload: dataFromHex("419A")))
        ]
    }

    func testCanonicalVideoVectorSinglePushAndConsecutiveConfigReplacement() throws {
        let stream = dataFromHex(canonicalVideoStreamHex)
        var parser = ScrcpyStreamParser(streamKind: .video)
        let events = try parser.push(stream)
        try parser.finish()

        XCTAssertEqual(events, expectedCanonicalEvents)
        XCTAssertNil(parser.configMerger.pendingConfig)
    }

    func testEverySingleSplitPointAndByteByByteStreaming() throws {
        let stream = dataFromHex(canonicalVideoStreamHex)

        // 1. Test every 2-way split point (0 ..< stream.count)
        for splitIndex in 0...stream.count {
            var parser = ScrcpyStreamParser(streamKind: .video)
            let part1 = Data(stream.prefix(splitIndex))
            let part2 = Data(stream.suffix(stream.count - splitIndex))

            var collected: [ScrcpyStreamEvent] = []
            collected.append(contentsOf: try parser.push(part1))
            collected.append(contentsOf: try parser.push(part2))
            try parser.finish()

            XCTAssertEqual(collected, expectedCanonicalEvents, "Mismatch at split index \(splitIndex)")
        }

        // 2. Test 1-byte-at-a-time streaming across the entire vector
        var byteParser = ScrcpyStreamParser(streamKind: .video)
        var byteEvents: [ScrcpyStreamEvent] = []
        for i in 0..<stream.count {
            let oneByte = Data([stream[stream.startIndex + i]])
            byteEvents.append(contentsOf: try byteParser.push(oneByte))
        }
        try byteParser.finish()
        XCTAssertEqual(byteEvents, expectedCanonicalEvents)
    }

    func testSessionSwitchClearsStalePendingConfigAndParsesClientResizedFlag() throws {
        // Session 1 (1080x2400, clientResized=false) emits a config packet, then immediately rotates
        // to Session 2 (2400x1080, clientResized=true, flags = 0x80000001) BEFORE any media packet arrives.
        // The stale config from Session 1 must be cleared on Session 2 arrival!
        let hex = """
        68323635
        80000000 00000438 00000960
        40000000 00000000 00000003 AA BB CC
        80000001 00000960 00000438
        20000000 00000001 00000002 DD EE
        """
        var parser = ScrcpyStreamParser(streamKind: .video)
        let events = try parser.push(dataFromHex(hex))
        try parser.finish()

        XCTAssertEqual(events, [
            .codec(.h265),
            .session(ScrcpySessionPacket(width: 1080, height: 2400, clientResized: false)),
            .media(ScrcpyMediaPacket(isConfig: true, isKeyFrame: false, ptsMicroseconds: nil, payload: dataFromHex("AABBCC"))),
            .session(ScrcpySessionPacket(width: 2400, height: 1080, clientResized: true)),
            .media(ScrcpyMediaPacket(isConfig: false, isKeyFrame: true, ptsMicroseconds: 1, payload: dataFromHex("DDEE"))),
            // Must NOT prepend AABBCC from Session 1 because Session 2 cleared pendingConfig!
            .mergedMedia(ScrcpyMediaPacket(isConfig: false, isKeyFrame: true, ptsMicroseconds: 1, payload: dataFromHex("DDEE")))
        ])
    }

    func testMax61BitPTSMasking() throws {
        // PTS = (1 << 61) - 1 = 0x1FFF_FFFF_FFFF_FFFF, with KEY_FRAME (1 << 61) set -> top byte 0x3F
        let hex = """
        68323634
        80000000 00000780 00000438
        3FFFFFFF FFFFFFFF 00000001 FF
        """
        var parser = ScrcpyStreamParser(streamKind: .video)
        let events = try parser.push(dataFromHex(hex))
        try parser.finish()

        guard case .media(let mediaPacket) = events[2] else {
            return XCTFail("Expected media packet at index 2")
        }
        XCTAssertFalse(mediaPacket.isConfig)
        XCTAssertTrue(mediaPacket.isKeyFrame)
        XCTAssertEqual(mediaPacket.ptsMicroseconds, 0x1FFF_FFFF_FFFF_FFFF)
    }

    func testRejectsZeroLengthExceeding16MiBAndZeroSessionDimensions() {
        // 1. Zero media packet length
        let zeroPacketHex = """
        68323634
        80000000 00000438 00000960
        00000000 00000001 00000000
        """
        var p1 = ScrcpyStreamParser(streamKind: .video)
        XCTAssertThrowsError(try p1.push(dataFromHex(zeroPacketHex))) { err in
            XCTAssertEqual(err as? ScrcpyStreamError, .zeroPacketLength)
        }

        // 2. Payload length > 16 MiB (0x01000001 = 16,777,217 bytes)
        let oversizedHex = """
        68323634
        80000000 00000438 00000960
        00000000 00000001 01000001
        """
        var p2 = ScrcpyStreamParser(streamKind: .video)
        XCTAssertThrowsError(try p2.push(dataFromHex(oversizedHex))) { err in
            XCTAssertEqual(
                err as? ScrcpyStreamError,
                .payloadTooLarge(size: 0x0100_0001, maxAllowed: ScrcpyStreamParser.defaultMaxPayloadSize)
            )
        }

        // 3. Zero session width/height
        let zeroDimHex = """
        68323634
        80000000 00000000 00000960
        """
        var p3 = ScrcpyStreamParser(streamKind: .video)
        XCTAssertThrowsError(try p3.push(dataFromHex(zeroDimHex))) { err in
            XCTAssertEqual(err as? ScrcpyStreamError, .invalidSessionDimensions(width: 0, height: 2400))
        }
    }

    func testRejectsMissingInitialSessionOnVideoAndSessionOnAudio() {
        // Video stream receiving Media Packet (MSB=0) instead of initial Session Packet (MSB=1)
        let videoWithoutSessionHex = """
        68323634
        20000000 00000001 00000001 AA
        """
        var videoParser = ScrcpyStreamParser(streamKind: .video)
        XCTAssertThrowsError(try videoParser.push(dataFromHex(videoWithoutSessionHex))) { err in
            XCTAssertEqual(err as? ScrcpyStreamError, .missingInitialSessionPacket)
        }

        // Audio stream receiving a Session Packet (MSB=1)
        let audioWithSessionHex = """
        6F707573
        80000000 00000438 00000960
        """
        var audioParser = ScrcpyStreamParser(streamKind: .audio)
        XCTAssertThrowsError(try audioParser.push(dataFromHex(audioWithSessionHex))) { err in
            XCTAssertEqual(err as? ScrcpyStreamError, .sessionPacketNotAllowedForAudio)
        }
    }

    func testStreamDisabledAndDeviceConfigurationErrorAndUnknownCodec() throws {
        // raw_codec_id == 0 -> streamDisabled
        var disabledParser = ScrcpyStreamParser(streamKind: .audio)
        let disabledEvents = try disabledParser.push(dataFromHex("00000000"))
        try disabledParser.finish()
        XCTAssertEqual(disabledEvents, [.streamDisabled])

        // raw_codec_id == 1 -> streamConfigurationErrorOnDevice
        var errorParser = ScrcpyStreamParser(streamKind: .video)
        XCTAssertThrowsError(try errorParser.push(dataFromHex("00000001"))) { err in
            XCTAssertEqual(err as? ScrcpyStreamError, .streamConfigurationErrorOnDevice)
        }

        // Unknown codec id 0xDEADBEEF
        var unknownParser = ScrcpyStreamParser(streamKind: .video)
        XCTAssertThrowsError(try unknownParser.push(dataFromHex("DEADBEEF"))) { err in
            XCTAssertEqual(err as? ScrcpyStreamError, .unsupportedCodec(0xDEADBEEF))
        }
    }

    func testTruncatedStreamErrorsAtEveryIncompleteBoundary() throws {
        let full = dataFromHex(canonicalVideoStreamHex)
        // Any prefix strictly shorter than the complete stream (except right after session header or complete packet) must fail finish()
        let validCompleteOffsets: Set<Int> = [
            4 + 12,                     // after initial session packet
            4 + 12 + 16,                // after config #1
            4 + 12 + 16 + 17,           // after config #2
            4 + 12 + 16 + 17 + 15,      // after media #1
            full.count                  // after media #2
        ]

        for prefixLen in 0..<full.count {
            var parser = ScrcpyStreamParser(streamKind: .video)
            _ = try parser.push(Data(full.prefix(prefixLen)))
            if validCompleteOffsets.contains(prefixLen) {
                XCTAssertNoThrow(try parser.finish(), "Expected clean finish at offset \(prefixLen)")
            } else {
                XCTAssertThrowsError(try parser.finish(), "Expected truncation error at offset \(prefixLen)")
            }
        }
    }
}
