import AppKit
import AVFoundation
import XCTest
import PixelMirrorCore
@testable import PixelMirrorMac

final class LiveResizeTests: XCTestCase {
    func testCornerResizeDoesNotSwitchAxisWhenMouseDeltasAlternate() {
        var axis = LiveResizeAxis()
        var current = CGSize(width: 356, height: 750)
        var width = axis.width(proposed: CGSize(width: 360, height: 751), current: current, ratio: 0.5, toolbar: 44, bezel: 3)
        XCTAssertEqual(width, 360)
        current = CGSize(width: 360, height: 758)
        width = axis.width(proposed: CGSize(width: 361, height: 790), current: current, ratio: 0.5, toolbar: 44, bezel: 3)
        XCTAssertEqual(width, 361, "Keep the selected edge instead of jumping to a height-driven width")
    }
    func testVerticalResizeSelectsHeightAndResetsForNextDrag() {
        var axis = LiveResizeAxis()
        let current = CGSize(width: 356, height: 750)
        XCTAssertEqual(axis.width(proposed: CGSize(width: 356, height: 770), current: current,
                                  ratio: 0.5, toolbar: 44, bezel: 3), 366)
        axis.reset()
        XCTAssertEqual(axis.width(proposed: CGSize(width: 390, height: 750), current: current,
                                  ratio: 0.5, toolbar: 44, bezel: 3), 390)
    }
    func testVideoGeometryChangesSynchronouslyWithoutImplicitAnimations() async throws {
        try await MainActor.run {
            _ = NSApplication.shared
            let canvas = MirrorCanvas(frame: NSRect(x: 0, y: 0, width: 350, height: 700))
            let video = try XCTUnwrap(canvas.layer?.sublayers?.compactMap { $0 as? AVSampleBufferDisplayLayer }.first)
            for size in [NSSize(width: 280, height: 560), NSSize(width: 420, height: 840), NSSize(width: 320, height: 640)] {
                canvas.setFrameSize(size)
                XCTAssertEqual(video.frame, canvas.bounds, "No stale video bounds while the mask has already resized")
                XCTAssertTrue(video.animationKeys()?.isEmpty ?? true)
                XCTAssertNil(video.action(forKey: "bounds"))
                XCTAssertNil(video.action(forKey: "position"))
            }
        }
    }
}
