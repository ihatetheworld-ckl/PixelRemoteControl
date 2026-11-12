import Foundation
import XCTest
import PixelMirrorCore
@testable import PixelMirrorMac

final class H264DecoderTests: XCTestCase {
    private var fixtures: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Fixtures")
    }
    private func decode(_ file: String) throws -> (frames: Int, width: Int, height: Int) {
        let stats = DecodeStatistics()
        let decoder = H264Decoder { stats.record($0) }
        try StreamFile.read(fixtures.appendingPathComponent(file)) { event in
            switch event {
            case .session: decoder.reset()
            case .mergedMedia(let packet): try decoder.decode(packet)
            default: break
            }
        }
        try decoder.finish()
        return stats.result
    }
    func testRealH264CreatesSixtyPixelBuffers() throws {
        let result = try decode("real_h264_v5_0_1.bin")
        XCTAssertEqual(result.frames, 60)
        XCTAssertEqual(result.width, 320)
        XCTAssertEqual(result.height, 640)
    }
    func testRotationRebuildsDecoderWithDifferentActualResolution() throws {
        let result = try decode("real_h264_rotation_v5_0_1.bin")
        XCTAssertEqual(result.frames, 120)
        XCTAssertEqual(result.width, 640)
        XCTAssertEqual(result.height, 320)
    }
    func testProtocolOnlyFixtureIsNotMistakenForDecodableVideo() {
        XCTAssertThrowsError(try decode("sample_v5_0_1_video.bin"))
    }
}
