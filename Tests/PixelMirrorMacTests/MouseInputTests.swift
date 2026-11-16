import AppKit
import AVFoundation
import XCTest
import PixelMirrorCore
@testable import PixelMirrorMac

final class MouseInputTests: XCTestCase {
    func testNativeTrackpadScrollPhasesShiftAndMomentum() async throws {
        try await MainActor.run {
            _ = NSApplication.shared
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 360, height: 800), styleMask: .borderless,
                                  backing: .buffered, defer: false)
            let canvas = MirrorCanvas(frame: NSRect(x: 0, y: 0, width: 360, height: 800))
            window.contentView = canvas
            var pixel: CVPixelBuffer?
            XCTAssertEqual(CVPixelBufferCreate(nil, 860, 1920, kCVPixelFormatType_32BGRA, nil, &pixel), kCVReturnSuccess)
            canvas.display(DecodedVideoFrame(pixelBuffer: try XCTUnwrap(pixel), presentationTime: .zero))
            var packets: [ScrcpyControlMessage] = []
            canvas.send = { packets.append($0) }
            func event(phase: Int64, shift: Bool = false, momentum: Int64 = 0) throws -> NSEvent {
                let cg = try XCTUnwrap(CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1,
                                               wheel1: -12, wheel2: 0, wheel3: 0))
                cg.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
                cg.setIntegerValueField(.scrollWheelEventScrollPhase, value: phase)
                cg.setIntegerValueField(.scrollWheelEventMomentumPhase, value: momentum)
                cg.flags = shift ? .maskShift : []
                cg.location = CGPoint(x: 180, y: (NSScreen.main?.frame.maxY ?? 1000) - 400)
                return try XCTUnwrap(NSEvent(cgEvent: cg))
            }
            let began = try event(phase: 1)
            XCTAssertTrue(began.hasPreciseScrollingDeltas)
            XCTAssertTrue(began.phase.contains(.began))
            canvas.scrollWheel(with: began)
            canvas.scrollWheel(with: try event(phase: 2, shift: true))
            canvas.scrollWheel(with: try event(phase: 4))
            let count = packets.count
            canvas.scrollWheel(with: try event(phase: 0, momentum: 1))
            XCTAssertEqual(packets.count, count, "Android owns the fling, so macOS momentum must not be sent twice")
            let positions = packets.compactMap { message -> (AndroidMotionEventAction, ScrcpyPoint)? in
                if case let .injectTouchEvent(action, _, position, _, _, _) = message { return (action, position.point) }
                return nil
            }
            XCTAssertEqual(positions.map(\.0), [.down, .move, .move, .up])
            if positions.count == 4 {
                XCTAssertLessThan(positions[1].1.y, positions[0].1.y)
                XCTAssertLessThan(positions[2].1.x, positions[1].1.x)
                XCTAssertEqual(positions[2].1.y, positions[1].1.y)
            }
            canvas.clear()
        }
    }
    @MainActor
    func testSmartZoomDoubleTapAndCancellationOfDelayedTap() async throws {
        _ = NSApplication.shared
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 360, height: 800), styleMask: .borderless,
                              backing: .buffered, defer: false)
        let canvas = MirrorCanvas(frame: NSRect(x: 0, y: 0, width: 360, height: 800))
        window.contentView = canvas
        var pixel: CVPixelBuffer?
        XCTAssertEqual(CVPixelBufferCreate(nil, 860, 1920, kCVPixelFormatType_32BGRA, nil, &pixel), kCVReturnSuccess)
        canvas.display(DecodedVideoFrame(pixelBuffer: try XCTUnwrap(pixel), presentationTime: .zero))
        var packets: [ScrcpyControlMessage] = []
        canvas.send = { packets.append($0) }
        let event = try XCTUnwrap(NSEvent.mouseEvent(with: .leftMouseDown, location: NSPoint(x: 180, y: 400), modifierFlags: [],
            timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
        canvas.smartMagnify(with: event)
        XCTAssertEqual(packets.count, 2)
        let cancelled = try XCTUnwrap(canvas.pendingSmartTap)
        canvas.cancelPointer()
        await cancelled.value
        XCTAssertEqual(packets.count, 2, "No delayed second tap after losing focus, resizing or disconnecting")
        canvas.smartMagnify(with: event)
        let completed = try XCTUnwrap(canvas.pendingSmartTap)
        await completed.value
        XCTAssertEqual(packets.count, 6)
        canvas.clear()
    }
    func testCanvasSendsClicksUsingActualDecodedSizeAndAcceptsFirstMouse() async throws {
        try await MainActor.run {
            _ = NSApplication.shared
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 360, height: 800), styleMask: .borderless, backing: .buffered, defer: false)
            let canvas = MirrorCanvas(frame: NSRect(x: 0, y: 0, width: 360, height: 800))
            window.contentView = canvas
            var packets: [Data] = []
            canvas.send = { message in if let data = try? message.serialize() { packets.append(data) } }
            let down = try XCTUnwrap(NSEvent.mouseEvent(with: .leftMouseDown, location: NSPoint(x: 180, y: 400), modifierFlags: [],
                timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
            let up = try XCTUnwrap(NSEvent.mouseEvent(with: .leftMouseUp, location: NSPoint(x: 180, y: 400), modifierFlags: [],
                timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 2, clickCount: 1, pressure: 0))
            canvas.mouseDown(with: down)
            XCTAssertTrue(packets.isEmpty, "No input before an actual frame")
            var pixel: CVPixelBuffer?
            XCTAssertEqual(CVPixelBufferCreate(nil, 856, 1920, kCVPixelFormatType_32BGRA, nil, &pixel), kCVReturnSuccess)
            canvas.display(DecodedVideoFrame(pixelBuffer: try XCTUnwrap(pixel), presentationTime: .zero))
            XCTAssertEqual(canvas.screenSize, ScrcpyScreenSize(width: 856, height: 1920))
            XCTAssertTrue(canvas.acceptsFirstMouse(for: down))
            XCTAssertFalse(canvas.mouseDownCanMoveWindow)
            XCTAssertTrue(canvas.hitTest(NSPoint(x: 180, y: 400)) === canvas)
            canvas.mouseDown(with: down); canvas.mouseUp(with: up)
            XCTAssertEqual(packets.count, 2)
            XCTAssertEqual(packets[0].count, 32)
            XCTAssertEqual(Array(packets[0][18..<22]), [0x03, 0x58, 0x07, 0x80], "Use 856x1920, not the initial 1080x2400 UI placeholder")
            XCTAssertEqual(packets[0][1], 0); XCTAssertEqual(packets[1][1], 1)
            canvas.clear()
        }
    }
}
