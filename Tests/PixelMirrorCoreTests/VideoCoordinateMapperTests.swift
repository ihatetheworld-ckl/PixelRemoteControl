import CoreGraphics
import Foundation
import XCTest
@testable import PixelMirrorCore

final class VideoCoordinateMapperTests: XCTestCase {
    func testLetterboxIsExcludedAndCenterUsesEncodedDimensions() throws {
        let size = ScrcpyScreenSize(width: 856, height: 1920)
        let bounds = CGRect(x: 0, y: 0, width: 480, height: 700)
        XCTAssertNil(VideoCoordinateMapper.position(at: CGPoint(x: 10, y: 350), in: bounds, size: size))
        let center = try XCTUnwrap(VideoCoordinateMapper.position(at: CGPoint(x: 240, y: 350), in: bounds, size: size))
        XCTAssertEqual(center, ScrcpyPosition(x: 428, y: 960, width: 856, height: 1920))
    }
    func testTopLeftOriginRetinaIndependentAndDragReleaseClamped() throws {
        let size = ScrcpyScreenSize(width: 856, height: 1920)
        for scale: CGFloat in [1, 2, 3] {
            let bounds = CGRect(x: 0, y: 0, width: 428 * scale, height: 960 * scale)
            let top = try XCTUnwrap(VideoCoordinateMapper.position(at: CGPoint(x: 0.01, y: bounds.height - 0.01), in: bounds, size: size))
            XCTAssertEqual(top.point, ScrcpyPoint(x: 0, y: 0))
            let outside = try XCTUnwrap(VideoCoordinateMapper.position(at: CGPoint(x: 1e100, y: -1e100), in: bounds, size: size, clamp: true))
            XCTAssertEqual(outside.point, ScrcpyPoint(x: 855, y: 1919))
        }
        XCTAssertNil(VideoCoordinateMapper.position(at: CGPoint(x: CGFloat.nan, y: 1), in: CGRect(x: 0, y: 0, width: 20, height: 40), size: size))
    }
    func testLandscapeAndEmptyVideo() throws {
        let size = ScrcpyScreenSize(width: 1920, height: 856)
        let point = try XCTUnwrap(VideoCoordinateMapper.position(at: CGPoint(x: 480, y: 214), in: CGRect(x: 0, y: 0, width: 960, height: 428), size: size))
        XCTAssertEqual(point.point, ScrcpyPoint(x: 960, y: 428))
        XCTAssertNil(VideoCoordinateMapper.position(at: .zero, in: .zero, size: size))
    }
}
