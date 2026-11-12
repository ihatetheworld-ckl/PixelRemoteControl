import CoreGraphics
import Foundation
import PixelMirrorCore

public enum MirrorGesturePhase { case began, changed, ended, cancelled }

/// Translates trackpad gestures to real Android fingers, using encoded video coordinates.
/// scrcpy turns DOWN/UP for a second pointer into Android POINTER_DOWN/POINTER_UP itself.
public struct MirrorGestures {
    private enum Kind { case pan, transform }
    private var kind: Kind?
    private var size = ScrcpyScreenSize(width: 0, height: 0)
    private var center = CGPoint.zero
    private var panPoint = CGPoint.zero
    private var radius: CGFloat = 0
    private var scale: CGFloat = 1
    private var angle: CGFloat = 0
    private var points: [CGPoint] = []
    private let ids: [UInt64] = [0, 1]
    public var isActive: Bool { kind != nil }
    public init() {}

    public mutating func pan(at position: ScrcpyPosition, delta: CGPoint, phase: MirrorGesturePhase) -> [ScrcpyControlMessage] {
        guard delta.x.isFinite, delta.y.isFinite else { return cancel() }
        if phase == .cancelled { return cancel() }
        if phase == .ended { return kind == .pan ? cancel() : [] }
        guard position.screenSize.width > 1, position.screenSize.height > 1 else { return cancel() }
        var messages: [ScrcpyControlMessage] = []
        if kind != .pan || size != position.screenSize {
            messages += cancel()
            size = position.screenSize; kind = .pan
            panPoint = CGPoint(x: Int(position.point.x), y: Int(position.point.y))
            points = [clamped(panPoint)]
            messages.append(touch(.down, index: 0))
        }
        panPoint = clamped(CGPoint(x: panPoint.x + delta.x, y: panPoint.y + delta.y))
        if points[0] != panPoint {
            points[0] = panPoint
            messages.append(touch(.move, index: 0))
        }
        return messages
    }

    public mutating func transform(at position: ScrcpyPosition, magnification: CGFloat = 0,
                                  rotation: CGFloat = 0, phase: MirrorGesturePhase) -> [ScrcpyControlMessage] {
        guard magnification.isFinite, rotation.isFinite else { return cancel() }
        if phase == .cancelled || phase == .ended { return kind == .transform ? cancel() : [] }
        guard position.screenSize.width > 4, position.screenSize.height > 4 else { return cancel() }
        var messages: [ScrcpyControlMessage] = []
        if kind != .transform || size != position.screenSize {
            messages += cancel()
            size = position.screenSize; kind = .transform
            radius = CGFloat(min(size.width, size.height)) * 0.12
            center = CGPoint(x: min(CGFloat(size.width) - radius - 1, max(radius, CGFloat(position.point.x))),
                             y: min(CGFloat(size.height) - radius - 1, max(radius, CGFloat(position.point.y))))
            scale = 1; angle = 0
            updateTransformPoints()
            messages += [touch(.down, index: 0), touch(.down, index: 1)]
        }
        scale = min(4, max(0.25, scale * max(0.05, 1 + magnification)))
        // AppKit rotation is counterclockwise; encoded Android coordinates have a downward Y axis.
        angle -= rotation * .pi / 180
        updateTransformPoints()
        messages += [touch(.move, index: 0), touch(.move, index: 1)]
        return messages
    }

    public mutating func cancel() -> [ScrcpyControlMessage] {
        guard kind != nil else { return [] }
        let messages = points.indices.reversed().map { touch(.up, index: $0) }
        kind = nil; points = []
        return messages
    }

    private func clamped(_ point: CGPoint) -> CGPoint {
        CGPoint(x: min(CGFloat(size.width - 1), max(0, point.x)),
                y: min(CGFloat(size.height - 1), max(0, point.y)))
    }

    private mutating func updateTransformPoints() {
        let x = cos(angle), y = sin(angle)
        let maxX = CGFloat(size.width - 1) / 2 / max(0.0001, abs(x))
        let maxY = CGFloat(size.height - 1) / 2 / max(0.0001, abs(y))
        let distance = min(radius * scale, min(maxX, maxY))
        // Keep expanding near an edge by shifting the pair inward; clipping just one
        // finger to the edge would otherwise stop a pinch from zooming at all.
        let insetX = abs(x) * distance, insetY = abs(y) * distance
        center.x = min(CGFloat(size.width - 1) - insetX, max(insetX, center.x))
        center.y = min(CGFloat(size.height - 1) - insetY, max(insetY, center.y))
        points = [clamped(CGPoint(x: center.x - x * distance, y: center.y - y * distance)),
                  clamped(CGPoint(x: center.x + x * distance, y: center.y + y * distance))]
    }

    private func touch(_ action: AndroidMotionEventAction, index: Int) -> ScrcpyControlMessage {
        .injectTouchEvent(action: action, pointerId: ids[index],
            position: ScrcpyPosition(x: Int32(points[index].x.rounded()), y: Int32(points[index].y.rounded()),
                                    width: size.width, height: size.height),
            pressure: action == .up ? 0 : 1, actionButton: 0, buttons: 0)
    }
}
