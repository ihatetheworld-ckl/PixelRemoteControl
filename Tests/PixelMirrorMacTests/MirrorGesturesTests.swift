import CoreGraphics
import XCTest
import PixelMirrorCore
@testable import PixelMirrorMac

final class MirrorGesturesTests: XCTestCase {
    private let center = ScrcpyPosition(x: 430, y: 960, width: 860, height: 1920)
    private func touches(_ messages: [ScrcpyControlMessage]) -> [(AndroidMotionEventAction, UInt64, ScrcpyPosition, Float)] {
        messages.compactMap {
            if case let .injectTouchEvent(action, id, position, pressure, _, _) = $0 { return (action, id, position, pressure) }
            return nil
        }
    }
    func testPanTracksBothAxesAndLiftsAtLastPosition() {
        var gesture = MirrorGestures()
        let start = touches(gesture.pan(at: center, delta: CGPoint(x: 30, y: -100), phase: .began))
        XCTAssertEqual(start.map(\.0), [.down, .move])
        XCTAssertEqual(start.last?.2.point, ScrcpyPoint(x: 460, y: 860))
        let moved = touches(gesture.pan(at: center, delta: CGPoint(x: -10, y: -50), phase: .changed))
        XCTAssertEqual(moved.last?.2.point, ScrcpyPoint(x: 450, y: 810))
        let end = touches(gesture.pan(at: center, delta: .zero, phase: .ended))
        XCTAssertEqual(end.map(\.0), [.up])
        XCTAssertEqual(end.first?.2.point, ScrcpyPoint(x: 450, y: 810))
        XCTAssertFalse(gesture.isActive)
    }
    func testPinchCreatesTwoStablePointersAndBalancedRelease() {
        var gesture = MirrorGestures()
        let messages = touches(gesture.transform(at: center, magnification: 0.5, phase: .began))
        XCTAssertEqual(messages.map(\.0), [.down, .down, .move, .move])
        XCTAssertEqual(messages.map(\.1), [0, 1, 0, 1])
        let initial = messages[1].2.point.x - messages[0].2.point.x
        let enlarged = messages[3].2.point.x - messages[2].2.point.x
        XCTAssertGreaterThan(enlarged, initial)
        let end = touches(gesture.cancel())
        XCTAssertEqual(end.map(\.1), [1, 0])
        XCTAssertTrue(end.allSatisfy { $0.0 == .up && $0.3 == 0 && $0.2.screenSize == center.screenSize })
        XCTAssertTrue(gesture.cancel().isEmpty)
    }
    func testRotationAfterPinchKeepsTheSameFingers() {
        var gesture = MirrorGestures()
        _ = gesture.transform(at: center, magnification: 0.2, phase: .began)
        let rotated = touches(gesture.transform(at: center, rotation: 45, phase: .changed))
        XCTAssertEqual(rotated.map(\.0), [.move, .move])
        XCTAssertEqual(rotated.map(\.1), [0, 1])
        XCTAssertGreaterThan(rotated[0].2.point.y, center.point.y)
        XCTAssertLessThan(rotated[1].2.point.y, center.point.y)
    }
    func testSwitchingGestureOrVideoSizeReleasesPreviousFingersFirst() {
        var gesture = MirrorGestures()
        _ = gesture.transform(at: center, phase: .began)
        let pan = touches(gesture.pan(at: center, delta: CGPoint(x: 20, y: 0), phase: .began))
        XCTAssertEqual(pan.prefix(3).map(\.0), [.up, .up, .down])
        let landscape = ScrcpyPosition(x: 960, y: 430, width: 1920, height: 860)
        let rotated = touches(gesture.pan(at: landscape, delta: CGPoint(x: 0, y: 20), phase: .changed))
        XCTAssertEqual(rotated.prefix(2).map(\.0), [.up, .down])
        XCTAssertEqual(rotated.last?.2.screenSize, landscape.screenSize)
    }
    func testGestureAtCornerAndExtremeMagnificationStayInsideVideo() {
        var gesture = MirrorGestures()
        let corner = ScrcpyPosition(x: 0, y: 0, width: 860, height: 1920)
        var messages = touches(gesture.transform(at: corner, magnification: 50, phase: .began))
        XCTAssertGreaterThan(messages[3].2.point.x - messages[2].2.point.x,
                             2 * (messages[1].2.point.x - messages[0].2.point.x), "Pinching near an edge must still zoom")
        messages += touches(gesture.transform(at: corner, rotation: 70, phase: .changed))
        for message in messages {
            XCTAssertTrue((0..<860).contains(message.2.point.x))
            XCTAssertTrue((0..<1920).contains(message.2.point.y))
        }
    }
    func testCancellationAndInvalidDeltaReleaseEveryFinger() {
        var gesture = MirrorGestures()
        _ = gesture.transform(at: center, phase: .began)
        let cancelled = touches(gesture.transform(at: center, magnification: .nan, phase: .changed))
        XCTAssertEqual(cancelled.map(\.0), [.up, .up])
        XCTAssertFalse(gesture.isActive)
        XCTAssertTrue(gesture.pan(at: center, delta: .zero, phase: .ended).isEmpty)
    }
    func testPanClampsAtPhoneEdgeInsteadOfWrappingCoordinates() {
        var gesture = MirrorGestures()
        let messages = touches(gesture.pan(at: center, delta: CGPoint(x: -10000, y: 10000), phase: .began))
        XCTAssertEqual(messages.last?.2.point, ScrcpyPoint(x: 0, y: 1919))
        XCTAssertEqual(messages.last?.2.screenSize, center.screenSize)
    }
}
