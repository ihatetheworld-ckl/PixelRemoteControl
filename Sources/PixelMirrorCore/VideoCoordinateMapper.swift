import CoreGraphics
import Foundation

/// Maps AppKit points (bottom-left origin) to the exact encoded frame dimensions.
public enum VideoCoordinateMapper {
    public static func contentRect(in bounds: CGRect, size: ScrcpyScreenSize) -> CGRect {
        guard size.width > 0, size.height > 0, bounds.width > 0, bounds.height > 0 else { return .zero }
        let scale = min(bounds.width / CGFloat(size.width), bounds.height / CGFloat(size.height))
        let width = CGFloat(size.width) * scale, height = CGFloat(size.height) * scale
        return CGRect(x: bounds.midX - width / 2, y: bounds.midY - height / 2, width: width, height: height)
    }

    public static func position(at point: CGPoint, in bounds: CGRect, size: ScrcpyScreenSize, clamp: Bool = false) -> ScrcpyPosition? {
        let rect = contentRect(in: bounds, size: size)
        guard rect.width > 0, rect.height > 0, point.x.isFinite, point.y.isFinite,
              clamp || rect.contains(point) else { return nil }
        let normalizedX = max(0, min(1, (point.x - rect.minX) / rect.width))
        let normalizedY = max(0, min(1, (rect.maxY - point.y) / rect.height))
        let x = min(Int(size.width) - 1, Int(normalizedX * CGFloat(size.width)))
        let y = min(Int(size.height) - 1, Int(normalizedY * CGFloat(size.height)))
        return ScrcpyPosition(x: Int32(x), y: Int32(y), width: size.width, height: size.height)
    }
}

/// Opt-in, local diagnostics contain only event type, geometry and packet size, never typed text.
public enum MirrorInputTrace {
    public static func record(_ text: String) {
        guard ProcessInfo.processInfo.environment["PIXELMIRROR_TRACE_INPUT"] == "1" else { return }
        FileHandle.standardError.write(Data((text + "\n").utf8))
    }
}
