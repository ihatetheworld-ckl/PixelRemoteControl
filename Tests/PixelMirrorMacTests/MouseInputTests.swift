import AppKit
import AVFoundation
import XCTest
import PixelMirrorCore
@testable import PixelMirrorMac

final class MouseInputTests: XCTestCase {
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
