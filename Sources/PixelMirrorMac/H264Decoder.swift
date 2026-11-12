import AVFoundation
import Foundation
import os
import PixelMirrorCore
import VideoToolbox

public struct DecodedVideoFrame: @unchecked Sendable {
    public let pixelBuffer: CVPixelBuffer
    public let presentationTime: CMTime
}

/// Call decode/reset/finish on one serial queue. VideoToolbox may call output on its own queue.
public final class H264Decoder: @unchecked Sendable {
    private var session: VTDecompressionSession?
    private var format: CMVideoFormatDescription?
    private var sps: Data?
    private var pps: Data?
    private let output: @Sendable (DecodedVideoFrame) -> Void
    private let lock = NSLock()
    private var failure: OSStatus?
    private let log = OSLog(subsystem: "me.ihtw.PixelMirror", category: "Decode")

    public init(output: @escaping @Sendable (DecodedVideoFrame) -> Void) { self.output = output }
    deinit { reset() }

    public func reset() {
        if let session { VTDecompressionSessionWaitForAsynchronousFrames(session); VTDecompressionSessionInvalidate(session) }
        session = nil; format = nil; sps = nil; pps = nil
        lock.withLock { failure = nil }
    }
    public func finish() throws {
        if let session { VTDecompressionSessionWaitForAsynchronousFrames(session) }
        if let error = lock.withLock({ failure }) { throw MirrorError.message("VideoToolbox 解码失败（\(error)）") }
    }

    public static func nalUnits(_ data: Data) -> [Data] {
        let b = Array(data)
        var marks: [(start: Int, payload: Int)] = []
        var i = 0
        while i + 2 < b.count {
            if b[i] == 0 && b[i + 1] == 0 {
                if b[i + 2] == 1 { marks.append((i, i + 3)); i += 3; continue }
                if i + 3 < b.count && b[i + 2] == 0 && b[i + 3] == 1 { marks.append((i, i + 4)); i += 4; continue }
            }
            i += 1
        }
        return marks.enumerated().compactMap { index, mark in
            let end = index + 1 < marks.count ? marks[index + 1].start : b.count
            guard end > mark.payload else { return nil }
            return Data(b[mark.payload..<end])
        }
    }

    public func decode(_ packet: ScrcpyMediaPacket) throws {
        let nals = Self.nalUnits(packet.payload)
        guard !nals.isEmpty else { throw MirrorError.message("视频帧不是 Annex-B H.264") }
        var newSPS = sps, newPPS = pps
        var slices: [Data] = []
        var hasPicture = false
        for nal in nals {
            let type = nal[nal.startIndex] & 0x1f
            switch type {
            case 7: newSPS = nal
            case 8: newPPS = nal
            default:
                slices.append(nal)
                if type == 1 || type == 5 { hasPicture = true }
            }
        }
        if newSPS != sps || newPPS != pps {
            if let session { VTDecompressionSessionWaitForAsynchronousFrames(session); VTDecompressionSessionInvalidate(session) }
            session = nil; format = nil; sps = newSPS; pps = newPPS
        }
        guard hasPicture else { return }
        if session == nil { try createSession() }
        guard let session, let format else { throw MirrorError.message("H.264 尚未提供 SPS/PPS") }
        var bytes = Data()
        for nal in slices {
            var count = UInt32(nal.count).bigEndian
            withUnsafeBytes(of: &count) { bytes.append(contentsOf: $0) }
            bytes.append(nal)
        }
        var block: CMBlockBuffer?
        try checked(CMBlockBufferCreateWithMemoryBlock(allocator: kCFAllocatorDefault, memoryBlock: nil,
                    blockLength: bytes.count, blockAllocator: kCFAllocatorDefault, customBlockSource: nil,
                    offsetToData: 0, dataLength: bytes.count, flags: 0, blockBufferOut: &block))
        guard let block else { throw MirrorError.message("无法分配视频数据") }
        try bytes.withUnsafeBytes { raw in
            try checked(CMBlockBufferReplaceDataBytes(with: raw.baseAddress!, blockBuffer: block, offsetIntoDestination: 0, dataLength: raw.count))
        }
        var timing = CMSampleTimingInfo(duration: .invalid,
            presentationTimeStamp: CMTime(value: Int64(packet.ptsMicroseconds ?? 0), timescale: 1_000_000), decodeTimeStamp: .invalid)
        var sample: CMSampleBuffer?
        var size = bytes.count
        try checked(CMSampleBufferCreateReady(allocator: kCFAllocatorDefault, dataBuffer: block,
                    formatDescription: format, sampleCount: 1, sampleTimingEntryCount: 1, sampleTimingArray: &timing,
                    sampleSizeEntryCount: 1, sampleSizeArray: &size, sampleBufferOut: &sample))
        guard let sample else { throw MirrorError.message("无法创建视频样本") }
        os_signpost(.begin, log: log, name: "DecodeSubmit")
        let status = VTDecompressionSessionDecodeFrame(session, sampleBuffer: sample, flags: [._EnableAsynchronousDecompression], frameRefcon: nil, infoFlagsOut: nil)
        os_signpost(.end, log: log, name: "DecodeSubmit")
        try checked(status)
        if let error = lock.withLock({ failure }) { throw MirrorError.message("VideoToolbox 回调失败（\(error)）") }
    }

    private func createSession() throws {
        guard let sps, let pps else { throw MirrorError.message("视频流缺少 SPS/PPS") }
        var description: CMFormatDescription?
        let result = sps.withUnsafeBytes { s in pps.withUnsafeBytes { p in
            let pointers = [s.baseAddress!.assumingMemoryBound(to: UInt8.self), p.baseAddress!.assumingMemoryBound(to: UInt8.self)]
            let sizes = [s.count, p.count]
            return pointers.withUnsafeBufferPointer { ptr in sizes.withUnsafeBufferPointer { lengths in
                CMVideoFormatDescriptionCreateFromH264ParameterSets(allocator: kCFAllocatorDefault, parameterSetCount: 2,
                    parameterSetPointers: ptr.baseAddress!, parameterSetSizes: lengths.baseAddress!, nalUnitHeaderLength: 4, formatDescriptionOut: &description)
            }}
        }}
        try checked(result)
        guard let description else { throw MirrorError.message("无法创建 H.264 格式") }
        format = description
        var callback = VTDecompressionOutputCallbackRecord(decompressionOutputCallback: { ref, _, status, _, image, pts, _ in
            guard let ref else { return }
            let decoder = Unmanaged<H264Decoder>.fromOpaque(ref).takeUnretainedValue()
            guard status == noErr else { decoder.lock.withLock { decoder.failure = status }; return }
            // VideoToolbox may deliberately drop a frame in real-time mode without a decoding error.
            guard let image else { return }
            decoder.output(DecodedVideoFrame(pixelBuffer: image, presentationTime: pts))
        }, decompressionOutputRefCon: Unmanaged.passUnretained(self).toOpaque())
        let attributes: [CFString: Any] = [kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
                                         kCVPixelBufferIOSurfacePropertiesKey: [:]]
        let specification: [CFString: Any] = [kVTVideoDecoderSpecification_EnableHardwareAcceleratedVideoDecoder: true]
        try checked(VTDecompressionSessionCreate(allocator: kCFAllocatorDefault, formatDescription: description,
                    decoderSpecification: specification as CFDictionary, imageBufferAttributes: attributes as CFDictionary,
                    outputCallback: &callback, decompressionSessionOut: &session))
        if let session { VTSessionSetProperty(session, key: kVTDecompressionPropertyKey_RealTime, value: kCFBooleanTrue) }
    }
    private func checked(_ status: OSStatus) throws {
        guard status == noErr else { throw MirrorError.message("VideoToolbox/CoreMedia 错误（\(status)）") }
    }
}

public final class DecodeStatistics: @unchecked Sendable {
    private let lock = NSLock()
    private var frames = 0
    private var width = 0
    private var height = 0
    public init() {}
    public func record(_ frame: DecodedVideoFrame) {
        lock.withLock { frames += 1; width = CVPixelBufferGetWidth(frame.pixelBuffer); height = CVPixelBufferGetHeight(frame.pixelBuffer) }
    }
    public var result: (frames: Int, width: Int, height: Int) { lock.withLock { (frames, width, height) } }
}
