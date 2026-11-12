import XCTest
@testable import PixelMirrorMac

final class ToolbarMotionTests: XCTestCase {
    func testRevealAndRetractionSettleWithoutOvershoot() {
        var motion = ToolbarMotion()
        for expanded in [true, false] {
            motion.setExpanded(expanded)
            var previous = motion.position
            for _ in 0..<90 {
                motion.advance(by: 1.0 / 120)
                XCTAssertTrue((0...1).contains(motion.position))
                if expanded { XCTAssertGreaterThanOrEqual(motion.position, previous) }
                else { XCTAssertLessThanOrEqual(motion.position, previous) }
                previous = motion.position
            }
            XCTAssertTrue(motion.isSettled)
            XCTAssertEqual(motion.position, expanded ? 1 : 0)
            XCTAssertEqual(motion.velocity, 0)
        }
    }

    func testReversingMidFlightPreservesPositionAndVelocity() {
        var motion = ToolbarMotion()
        motion.setExpanded(true)
        motion.advance(by: 0.10)
        let position = motion.position, velocity = motion.velocity
        motion.setExpanded(false)
        XCTAssertEqual(motion.position, position)
        XCTAssertEqual(motion.velocity, velocity)
        motion.advance(by: 0.001)
        XCTAssertLessThan(abs(motion.position - position), 0.01)
        for _ in 0..<100 { motion.advance(by: 1.0 / 120) }
        XCTAssertEqual(motion.position, 0)
    }

    func testMotionIsIndependentOfRefreshRate() {
        var sixty = ToolbarMotion(), oneTwenty = ToolbarMotion()
        sixty.setExpanded(true); oneTwenty.setExpanded(true)
        for _ in 0..<12 { sixty.advance(by: 1.0 / 60) }
        for _ in 0..<24 { oneTwenty.advance(by: 1.0 / 120) }
        XCTAssertEqual(sixty.position, oneTwenty.position, accuracy: 1e-10)
        XCTAssertEqual(sixty.velocity, oneTwenty.velocity, accuracy: 1e-10)
    }

    func testInvalidTimeAndReduceMotionFinish() {
        var motion = ToolbarMotion()
        motion.setExpanded(true)
        for elapsed in [0, -1, Double.infinity, Double.nan] { motion.advance(by: elapsed) }
        XCTAssertEqual(motion.position, 0)
        motion.finish()
        XCTAssertEqual(motion.position, 1)
        XCTAssertTrue(motion.isSettled)
    }
}
