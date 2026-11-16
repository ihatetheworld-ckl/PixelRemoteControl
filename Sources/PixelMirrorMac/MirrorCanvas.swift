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
    private var gestures = MirrorGestures()
    public override var acceptsFirstResponder: Bool { true }
    public override var mouseDownCanMoveWindow: Bool { false }
    public override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    public override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layerContentsRedrawPolicy = .duringViewResize
        layer?.backgroundColor = NSColor.black.cgColor
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true
        video.videoGravity = .resizeAspect
        video.actions = ["bounds": NSNull(), "position": NSNull(), "transform": NSNull()]
        layer?.addSublayer(video)
    }
    public required init?(coder: NSCoder) { nil }
    public override func layout() { super.layout(); updateVideoGeometry() }
    public override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        updateVideoGeometry()
    }
    private func updateVideoGeometry() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        video.frame = bounds
        video.contentsScale = window?.backingScaleFactor ?? 2
        CATransaction.commit()
    }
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
        cancelSmartTap()
        emit(gestures.cancel())
        if dragging, let position = lastPosition {
            send?(.injectTouchEvent(action: .up, pointerId: ScrcpyPointerID.genericFinger, position: position,
                                   pressure: 0, actionButton: 0, buttons: 0))
        }
        dragging = false; lastPosition = nil
    }
    public override func mouseDown(with event: NSEvent) {
        cancelPointer()
        window?.makeFirstResponder(self)
        guard position(event) != nil else { return }
        dragging = true; touch(event, action: .down)
    }
    public override func mouseDragged(with event: NSEvent) { if dragging { touch(event, action: .move) } }
    public override func mouseUp(with event: NSEvent) { if dragging { touch(event, action: .up); dragging = false } }
    public override func rightMouseDown(with event: NSEvent) { cancelPointer(); key(4) }
    public override func scrollWheel(with event: NSEvent) {
        // Android computes its own fling after UP; forwarding macOS momentum too would double it.
        if !event.momentumPhase.isEmpty { return }
        let phase = gesturePhase(event)
        if phase == .ended || phase == .cancelled { emit(gestures.cancel()); return }
        guard let position = position(event) else { return }
        if event.hasPreciseScrollingDeltas && !event.phase.isEmpty {
            guard event.scrollingDeltaX != 0 || event.scrollingDeltaY != 0 else { return }
            if dragging { cancelPointer() }
            cancelSmartTap()
            let rect = VideoCoordinateMapper.contentRect(in: bounds, size: screenSize)
            var x = event.scrollingDeltaX, y = event.scrollingDeltaY
            if event.modifierFlags.contains(.shift), abs(y) > abs(x) { x = y; y = 0 }
            emit(gestures.pan(at: position,
                delta: CGPoint(x: x * CGFloat(screenSize.width) / rect.width,
                               y: y * CGFloat(screenSize.height) / rect.height), phase: phase))
            return
        }
        let scale: Float = event.hasPreciseScrollingDeltas ? 0.05 : 1
        MirrorInputTrace.record("SCROLL source=\(screenSize.width)x\(screenSize.height)")
        send?(.injectScrollEvent(position: position, hScroll: Float(event.scrollingDeltaX) * scale,
                                 vScroll: Float(event.scrollingDeltaY) * scale, buttons: 0))
    }
    public override func magnify(with event: NSEvent) { transform(event, magnification: event.magnification) }
    public override func rotate(with event: NSEvent) { transform(event, rotation: CGFloat(event.rotation)) }
    public override func endGesture(with event: NSEvent) { emit(gestures.cancel()) }
    private func transform(_ event: NSEvent, magnification: CGFloat = 0, rotation: CGFloat = 0) {
        let phase = gesturePhase(event)
        if phase == .ended || phase == .cancelled { emit(gestures.cancel()); return }
        guard let position = position(event) else { return }
        if dragging { cancelPointer() }
        cancelSmartTap()
        emit(gestures.transform(at: position, magnification: magnification, rotation: rotation, phase: phase))
    }
    public override func smartMagnify(with event: NSEvent) {
        guard let position = position(event) else { return }
        cancelPointer()
        // Smart Zoom is a double tap in the phone app, not a resize of the Mac window.
        let id = UUID(); smartTapGeneration = id
        func tap(_ action: AndroidMotionEventAction) {
            send?(.injectTouchEvent(action: action, pointerId: ScrcpyPointerID.genericFinger, position: position,
                pressure: action == .up ? 0 : 1, actionButton: 0, buttons: 0))
        }
        tap(.down); tap(.up)
        pendingSmartTap = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(90)) } catch { return }
            guard let self, self.smartTapGeneration == id, self.screenSize == position.screenSize else { return }
            self.pendingSmartTap = nil
            self.send?(.injectTouchEvent(action: .down, pointerId: ScrcpyPointerID.genericFinger, position: position,
                pressure: 1, actionButton: 0, buttons: 0))
            self.send?(.injectTouchEvent(action: .up, pointerId: ScrcpyPointerID.genericFinger, position: position,
                pressure: 0, actionButton: 0, buttons: 0))
        }
    }
    private var smartTapGeneration = UUID()
    private(set) var pendingSmartTap: Task<Void, Never>?
    private func cancelSmartTap() {
        smartTapGeneration = UUID()
        pendingSmartTap?.cancel()
        pendingSmartTap = nil
    }
    private func gesturePhase(_ event: NSEvent) -> MirrorGesturePhase {
        if event.phase.contains(.cancelled) { return .cancelled }
        if event.phase.contains(.ended) { return .ended }
        if event.phase.contains(.began) { return .began }
        return .changed
    }
    private func emit(_ messages: [ScrcpyControlMessage]) { for message in messages { send?(message) } }
    private func key(_ code: UInt32) {
        cancelPointer()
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
