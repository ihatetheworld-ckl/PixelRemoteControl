import AppKit
import AVFoundation
import PixelMirrorCore

@MainActor
public final class MirrorCanvas: NSView {
    private let video = AVSampleBufferDisplayLayer()
    /// Set only by display(_:) from the actual pixel buffer, not an independently observed UI model.
    public private(set) var screenSize = ScrcpyScreenSize(width: 0, height: 0)
    public var send: ((ScrcpyControlMessage) -> Void)?
    public var onVideoSizeChanged: ((ScrcpyScreenSize) -> Void)?
    private var dragging = false
    public override var acceptsFirstResponder: Bool { true }
    public override var mouseDownCanMoveWindow: Bool { false }
    public override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    public override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.cgColor
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true
        video.videoGravity = .resizeAspect
        layer?.addSublayer(video)
    }
    public required init?(coder: NSCoder) { nil }
    public override func layout() { super.layout(); video.frame = bounds }
    public func clear() {
        cancelPointer()
        screenSize = ScrcpyScreenSize(width: 0, height: 0)
        video.sampleBufferRenderer.flush(removingDisplayedImage: true)
    }
    public func display(_ frame: DecodedVideoFrame) {
        let actual = ScrcpyScreenSize(width: UInt16(clamping: CVPixelBufferGetWidth(frame.pixelBuffer)),
                                     height: UInt16(clamping: CVPixelBufferGetHeight(frame.pixelBuffer)))
        if actual != screenSize {
            cancelPointer()
            screenSize = actual
            MirrorInputTrace.record("VIDEO_SIZE \(actual.width)x\(actual.height)")
            onVideoSizeChanged?(actual)
        }
        var format: CMVideoFormatDescription?
        guard CMVideoFormatDescriptionCreateForImageBuffer(allocator: kCFAllocatorDefault, imageBuffer: frame.pixelBuffer,
                formatDescriptionOut: &format) == noErr, let format else { return }
        var timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: frame.presentationTime, decodeTimeStamp: .invalid)
        var sample: CMSampleBuffer?
        guard CMSampleBufferCreateReadyWithImageBuffer(allocator: kCFAllocatorDefault, imageBuffer: frame.pixelBuffer,
                formatDescription: format, sampleTiming: &timing, sampleBufferOut: &sample) == noErr, let sample else { return }
        if let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: true) as? [NSMutableDictionary] {
            attachments.first?[kCMSampleAttachmentKey_DisplayImmediately] = true
        }
        let renderer = video.sampleBufferRenderer
        if renderer.status == .failed { renderer.flush() }
        if renderer.isReadyForMoreMediaData { renderer.enqueue(sample) }
    }

    public func position(_ event: NSEvent, clamp: Bool = false) -> ScrcpyPosition? {
        VideoCoordinateMapper.position(at: convert(event.locationInWindow, from: nil), in: bounds, size: screenSize, clamp: clamp)
    }
    private var lastPosition: ScrcpyPosition?
    private func touch(_ event: NSEvent, action: AndroidMotionEventAction) {
        guard let position = position(event, clamp: dragging) else { return }
        lastPosition = position
        if action != .move {
            MirrorInputTrace.record("TOUCH action=\(action.rawValue) point=\(position.point.x),\(position.point.y) source=\(position.screenSize.width)x\(position.screenSize.height)")
        }
        send?(.injectTouchEvent(action: action, pointerId: ScrcpyPointerID.genericFinger, position: position,
                               pressure: action == .up ? 0 : 1, actionButton: 0, buttons: 0))
    }
    public func cancelPointer() {
        if dragging, let position = lastPosition {
            send?(.injectTouchEvent(action: .up, pointerId: ScrcpyPointerID.genericFinger, position: position,
                                   pressure: 0, actionButton: 0, buttons: 0))
        }
        dragging = false; lastPosition = nil
    }
    public override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        guard position(event) != nil else { return }
        dragging = true; touch(event, action: .down)
    }
    public override func mouseDragged(with event: NSEvent) { if dragging { touch(event, action: .move) } }
    public override func mouseUp(with event: NSEvent) { if dragging { touch(event, action: .up); dragging = false } }
    public override func rightMouseDown(with event: NSEvent) { key(4) }
    public override func scrollWheel(with event: NSEvent) {
        guard let position = position(event) else { return }
        let scale: Float = event.hasPreciseScrollingDeltas ? 0.05 : 1
        MirrorInputTrace.record("SCROLL source=\(screenSize.width)x\(screenSize.height)")
        send?(.injectScrollEvent(position: position, hScroll: Float(event.scrollingDeltaX) * scale,
                                 vScroll: Float(event.scrollingDeltaY) * scale, buttons: 0))
    }
    private func key(_ code: UInt32) {
        send?(.injectKeycode(action: .down, keycode: code, repeatCount: 0, metaState: 0))
        send?(.injectKeycode(action: .up, keycode: code, repeatCount: 0, metaState: 0))
    }
    public override func keyDown(with event: NSEvent) {
        let special: [UInt16: UInt32] = [36: 66, 51: 67, 48: 61, 53: 4, 123: 21, 124: 22, 125: 20, 126: 19, 117: 112]
        if let code = special[event.keyCode] { key(code) }
        else if !event.modifierFlags.intersection([.command, .control, .option]).isEmpty { super.keyDown(with: event) }
        else if let text = event.characters, text.unicodeScalars.allSatisfy({ $0.value >= 32 && $0.value < 127 }) { send?(.injectText(text)) }
        else { NSSound.beep() }
    }
}
