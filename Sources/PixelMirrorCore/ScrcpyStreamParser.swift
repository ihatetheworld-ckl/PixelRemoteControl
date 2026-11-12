import Foundation

// MARK: - MirrorSessionBackend Boundary

/// Architectural boundary separating native stream decoding from subprocess fallback.
public enum MirrorBackendKind: String, Sendable, Equatable {
    case nativeStream = "native-stream"
    case subprocessFallback = "subprocess-fallback"
}

public protocol MirrorSessionBackend: Sendable {
    var kind: MirrorBackendKind { get }
}

// MARK: - scrcpy v5.0.1 Stream Protocol Types

public enum ScrcpyStreamKind: String, Sendable, Equatable {
    case video
    case audio
}

public enum ScrcpyCodec: UInt32, Sendable, Equatable, CustomStringConvertible {
    case h264 = 0x68323634 // "h264"
    case h265 = 0x68323635 // "h265"
    case av1  = 0x00617631 // "\0av1"
    case vp8  = 0x00767038 // "\0vp8"
    case vp9  = 0x00767039 // "\0vp9"
    case opus = 0x6f707573 // "opus"
    case aac  = 0x00616163 // "\0aac"
    case flac = 0x666c6163 // "flac"
    case raw  = 0x00726177 // "\0raw"

    public var isVideo: Bool {
        switch self {
        case .h264, .h265, .av1, .vp8, .vp9:
            return true
        case .opus, .aac, .flac, .raw:
            return false
        }
    }

    public var isAudio: Bool {
        !isVideo
    }

    public var usesConfigMerger: Bool {
        self == .h264 || self == .h265
    }

    public var description: String {
        switch self {
        case .h264: return "h264"
        case .h265: return "h265"
        case .av1:  return "av1"
        case .vp8:  return "vp8"
        case .vp9:  return "vp9"
        case .opus: return "opus"
        case .aac:  return "aac"
        case .flac: return "flac"
        case .raw:  return "raw"
        }
    }
}

public struct ScrcpySessionPacket: Sendable, Equatable {
    public let width: UInt32
    public let height: UInt32
    public let clientResized: Bool

    public init(width: UInt32, height: UInt32, clientResized: Bool) {
        self.width = width
        self.height = height
        self.clientResized = clientResized
    }
}

public struct ScrcpyMediaPacket: Sendable, Equatable {
    public let isConfig: Bool
    public let isKeyFrame: Bool
    /// Presentation timestamp in microseconds (`nil` when `isConfig == true`, matching `AV_NOPTS_VALUE`).
    public let ptsMicroseconds: UInt64?
    /// Raw payload bytes (or merged `[config + media]` bytes when processed through `ScrcpyConfigMerger`).
    public let payload: Data

    public init(isConfig: Bool, isKeyFrame: Bool, ptsMicroseconds: UInt64?, payload: Data) {
        self.isConfig = isConfig
        self.isKeyFrame = isKeyFrame
        self.ptsMicroseconds = ptsMicroseconds
        self.payload = payload
    }
}

public enum ScrcpyStreamEvent: Sendable, Equatable {
    /// Sent once at the start of the stream (`raw_codec_id == 0` disables the stream).
    case streamDisabled
    /// Sent once at the start of the stream for a valid codec.
    case codec(ScrcpyCodec)
    /// Sent on video streams before the first frame and whenever rotation/fold/resize resets the encoder session.
    case session(ScrcpySessionPacket)
    /// Raw media or config packet demuxed from the stream.
    case media(ScrcpyMediaPacket)
    /// Emitted when H.264/H.265 `ScrcpyConfigMerger` merges the latest pending config packet into the next media frame.
    case mergedMedia(ScrcpyMediaPacket)
}

public enum ScrcpyStreamError: Error, Sendable, Equatable, CustomStringConvertible {
    case streamConfigurationErrorOnDevice
    case unsupportedCodec(UInt32)
    case codecKindMismatch(expected: ScrcpyStreamKind, actual: ScrcpyCodec)
    case missingInitialSessionPacket
    case sessionPacketNotAllowedForAudio
    case invalidSessionDimensions(width: UInt32, height: UInt32)
    case zeroPacketLength
    case payloadTooLarge(size: UInt32, maxAllowed: UInt32)
    case configPacketTooLarge(size: Int, maxAllowed: Int)
    case truncatedStream(remainingBytes: Int, stateDescription: String)
    case parserAlreadyFailed

    public var description: String {
        switch self {
        case .streamConfigurationErrorOnDevice:
            return "Device reported stream configuration error (codec_id == 1)"
        case .unsupportedCodec(let raw):
            return String(format: "Unsupported codec id: 0x%08x", raw)
        case .codecKindMismatch(let expected, let actual):
            return "Codec \(actual) is not valid for \(expected.rawValue) stream"
        case .missingInitialSessionPacket:
            return "Video stream must begin with a 12-byte session packet after the 4-byte codec header"
        case .sessionPacketNotAllowedForAudio:
            return "Session packet (MSB=1) is not valid on an audio stream"
        case .invalidSessionDimensions(let width, let height):
            return "Invalid video session dimensions: \(width)x\(height)"
        case .zeroPacketLength:
            return "Invalid media packet length: 0"
        case .payloadTooLarge(let size, let maxAllowed):
            return "Media packet length \(size) exceeds maximum allowed \(maxAllowed) bytes"
        case .configPacketTooLarge(let size, let maxAllowed):
            return "Config packet length \(size) exceeds maximum allowed \(maxAllowed) bytes"
        case .truncatedStream(let remainingBytes, let state):
            return "Truncated stream at EOF with \(remainingBytes) unconsumed byte(s) in state \(state)"
        case .parserAlreadyFailed:
            return "Stream parser is in a terminal error state"
        }
    }
}

// MARK: - ConfigMerger (Exact scrcpy v5.0.1 packet_merger.c semantics)

/// Implements `sc_packet_merger` from `app/src/packet_merger.c` in `scrcpy v5.0.1`:
/// - Only active for H.264 and H.265.
/// - When a config packet (`isConfig == true`) arrives, its bytes **replace** any previously stored config packet.
/// - When a non-config media packet arrives and a pending config exists, the pending config bytes are prepended
///   to the media packet payload, and the stored config is immediately cleared (`free(merger->config); merger->config = NULL;`).
/// - On a new video `SessionPacket`, any stale pending config from the prior session is cleared.
public struct ScrcpyConfigMerger: Sendable, Equatable {
    public static let defaultMaxConfigBytes = 1 * 1024 * 1024 // 1 MiB defensive cap

    public let maxConfigBytes: Int
    public private(set) var pendingConfig: Data?

    public init(maxConfigBytes: Int = ScrcpyConfigMerger.defaultMaxConfigBytes) {
        self.maxConfigBytes = maxConfigBytes
        self.pendingConfig = nil
    }

    public mutating func reset() {
        self.pendingConfig = nil
    }

    /// Processes an incoming `ScrcpyMediaPacket` according to `sc_packet_merger_merge`:
    /// - For a config packet: replaces `pendingConfig` with `packet.payload` and returns the unmodified config packet.
    /// - For a media packet: if `pendingConfig` is present, prepends `pendingConfig` to `packet.payload`, clears `pendingConfig`,
    ///   and returns the merged media packet.
    public mutating func process(_ packet: ScrcpyMediaPacket) throws -> ScrcpyMediaPacket {
        if packet.isConfig {
            guard packet.payload.count <= maxConfigBytes else {
                throw ScrcpyStreamError.configPacketTooLarge(size: packet.payload.count, maxAllowed: maxConfigBytes)
            }
            // Official packet_merger.c replaces merger->config with the latest config packet
            self.pendingConfig = packet.payload
            return packet
        }

        guard let config = self.pendingConfig else {
            return packet
        }

        var merged = Data()
        merged.reserveCapacity(config.count + packet.payload.count)
        merged.append(config)
        merged.append(packet.payload)
        // Clear after prepending to the very next media packet
        self.pendingConfig = nil

        return ScrcpyMediaPacket(
            isConfig: false,
            isKeyFrame: packet.isKeyFrame,
            ptsMicroseconds: packet.ptsMicroseconds,
            payload: merged
        )
    }
}

// MARK: - Incremental scrcpy v5.0.1 Stream Parser

/// Incremental, memory-bounded parser for `scrcpy v5.0.1` video/audio stream sockets.
/// Verified against `Streamer.java` and `demuxer.c` in `Genymobile/scrcpy` tag `v5.0.1`.
public struct ScrcpyStreamParser: Sendable {
    public static let headerSize = 12
    public static let codecHeaderSize = 4
    public static let defaultMaxPayloadSize: UInt32 = 16 * 1024 * 1024 // 16 MiB client defense cap

    public static let packetFlagSession: UInt64  = 1 << 63
    public static let packetFlagConfig: UInt64   = 1 << 62
    public static let packetFlagKeyFrame: UInt64 = 1 << 61
    public static let packetPtsMask: UInt64      = (1 << 61) - 1

    private enum Phase: Sendable, Equatable {
        case awaitingCodecID
        case awaitingInitialVideoSession
        case awaitingPacketHeader
        case awaitingMediaPayload(isConfig: Bool, isKeyFrame: Bool, pts: UInt64?, length: Int)
        case streamDisabled
        case failed
    }

    public let streamKind: ScrcpyStreamKind
    public let maxPayloadSize: UInt32
    public private(set) var codec: ScrcpyCodec?
    public private(set) var currentSession: ScrcpySessionPacket?
    public private(set) var configMerger: ScrcpyConfigMerger

    private var phase: Phase = .awaitingCodecID
    private var buffer = Data()

    public init(
        streamKind: ScrcpyStreamKind = .video,
        maxPayloadSize: UInt32 = ScrcpyStreamParser.defaultMaxPayloadSize,
        maxConfigBytes: Int = ScrcpyConfigMerger.defaultMaxConfigBytes
    ) {
        self.streamKind = streamKind
        self.maxPayloadSize = maxPayloadSize
        self.configMerger = ScrcpyConfigMerger(maxConfigBytes: maxConfigBytes)
    }

    public var bufferedByteCount: Int {
        buffer.count
    }

    /// Feeds arbitrary chunk(s) of bytes into the parser and returns all complete events decoded so far.
    public mutating func push(_ chunk: Data) throws -> [ScrcpyStreamEvent] {
        guard phase != .failed else {
            throw ScrcpyStreamError.parserAlreadyFailed
        }
        if chunk.isEmpty {
            return []
        }
        if phase == .streamDisabled {
            return []
        }

        buffer.append(chunk)
        var events: [ScrcpyStreamEvent] = []

        do {
            while true {
                switch phase {
                case .awaitingCodecID:
                    guard buffer.count >= Self.codecHeaderSize else {
                        return events
                    }
                    let rawCodecID = readUInt32BE(at: 0)
                    consumeBytes(Self.codecHeaderSize)

                    if rawCodecID == 0 {
                        phase = .streamDisabled
                        buffer.removeAll(keepingCapacity: false)
                        events.append(.streamDisabled)
                        return events
                    }
                    if rawCodecID == 1 {
                        throw ScrcpyStreamError.streamConfigurationErrorOnDevice
                    }
                    guard let resolvedCodec = ScrcpyCodec(rawValue: rawCodecID) else {
                        throw ScrcpyStreamError.unsupportedCodec(rawCodecID)
                    }
                    if streamKind == .video && !resolvedCodec.isVideo {
                        throw ScrcpyStreamError.codecKindMismatch(expected: .video, actual: resolvedCodec)
                    }
                    if streamKind == .audio && !resolvedCodec.isAudio {
                        throw ScrcpyStreamError.codecKindMismatch(expected: .audio, actual: resolvedCodec)
                    }

                    self.codec = resolvedCodec
                    events.append(.codec(resolvedCodec))
                    phase = (streamKind == .video) ? .awaitingInitialVideoSession : .awaitingPacketHeader

                case .awaitingInitialVideoSession:
                    guard buffer.count >= Self.headerSize else {
                        return events
                    }
                    let firstByte = buffer[buffer.startIndex]
                    guard (firstByte & 0x80) != 0 else {
                        throw ScrcpyStreamError.missingInitialSessionPacket
                    }
                    let session = try parseSessionHeader()
                    consumeBytes(Self.headerSize)
                    self.currentSession = session
                    self.configMerger.reset()
                    events.append(.session(session))
                    phase = .awaitingPacketHeader

                case .awaitingPacketHeader:
                    guard buffer.count >= Self.headerSize else {
                        return events
                    }
                    let firstByte = buffer[buffer.startIndex]
                    let isSession = (firstByte & 0x80) != 0

                    if isSession {
                        guard streamKind == .video else {
                            throw ScrcpyStreamError.sessionPacketNotAllowedForAudio
                        }
                        let session = try parseSessionHeader()
                        consumeBytes(Self.headerSize)
                        self.currentSession = session
                        // Clear any pending config from the previous video session on rotation/resize
                        self.configMerger.reset()
                        events.append(.session(session))
                    } else {
                        let ptsAndFlags = readUInt64BE(at: 0)
                        let packetLength = readUInt32BE(at: 8)
                        consumeBytes(Self.headerSize)

                        guard packetLength > 0 else {
                            throw ScrcpyStreamError.zeroPacketLength
                        }
                        guard packetLength <= maxPayloadSize else {
                            throw ScrcpyStreamError.payloadTooLarge(size: packetLength, maxAllowed: maxPayloadSize)
                        }

                        let isConfig = (ptsAndFlags & Self.packetFlagConfig) != 0
                        let isKeyFrame = (ptsAndFlags & Self.packetFlagKeyFrame) != 0
                        let pts: UInt64? = isConfig ? nil : (ptsAndFlags & Self.packetPtsMask)

                        phase = .awaitingMediaPayload(
                            isConfig: isConfig,
                            isKeyFrame: isKeyFrame,
                            pts: pts,
                            length: Int(packetLength)
                        )
                    }

                case .awaitingMediaPayload(let isConfig, let isKeyFrame, let pts, let length):
                    guard buffer.count >= length else {
                        return events
                    }
                    let start = buffer.startIndex
                    let payload = Data(buffer[start ..< start + length])
                    consumeBytes(length)

                    let rawPacket = ScrcpyMediaPacket(
                        isConfig: isConfig,
                        isKeyFrame: isKeyFrame,
                        ptsMicroseconds: pts,
                        payload: payload
                    )
                    events.append(.media(rawPacket))

                    if let activeCodec = self.codec, activeCodec.usesConfigMerger {
                        let processed = try configMerger.process(rawPacket)
                        if !rawPacket.isConfig {
                            events.append(.mergedMedia(processed))
                        }
                    }

                    phase = .awaitingPacketHeader

                case .streamDisabled:
                    return events

                case .failed:
                    throw ScrcpyStreamError.parserAlreadyFailed
                }
            }
        } catch {
            phase = .failed
            throw error
        }
    }

    /// Validates that EOF occurred on a clean packet boundary after the initial stream header(s).
    public mutating func finish() throws {
        guard phase != .failed else {
            throw ScrcpyStreamError.parserAlreadyFailed
        }
        switch phase {
        case .streamDisabled:
            return
        case .awaitingPacketHeader where buffer.isEmpty:
            return
        case .awaitingCodecID:
            phase = .failed
            throw ScrcpyStreamError.truncatedStream(remainingBytes: buffer.count, stateDescription: "awaitingCodecID")
        case .awaitingInitialVideoSession:
            phase = .failed
            throw ScrcpyStreamError.truncatedStream(remainingBytes: buffer.count, stateDescription: "awaitingInitialVideoSession")
        case .awaitingPacketHeader:
            phase = .failed
            throw ScrcpyStreamError.truncatedStream(remainingBytes: buffer.count, stateDescription: "awaitingPacketHeader(partialHeader=\(buffer.count)B)")
        case .awaitingMediaPayload(_, _, _, let length):
            phase = .failed
            throw ScrcpyStreamError.truncatedStream(
                remainingBytes: buffer.count,
                stateDescription: "awaitingMediaPayload(received=\(buffer.count)B,expected=\(length)B)"
            )
        case .failed:
            throw ScrcpyStreamError.parserAlreadyFailed
        }
    }

    // MARK: - Private Helpers

    private func parseSessionHeader() throws -> ScrcpySessionPacket {
        let flags = readUInt32BE(at: 0)
        let width = readUInt32BE(at: 4)
        let height = readUInt32BE(at: 8)
        guard width > 0 && height > 0 else {
            throw ScrcpyStreamError.invalidSessionDimensions(width: width, height: height)
        }
        let clientResized = (flags & 1) != 0
        return ScrcpySessionPacket(width: width, height: height, clientResized: clientResized)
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
