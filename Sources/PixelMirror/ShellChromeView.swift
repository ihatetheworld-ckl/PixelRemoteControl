import AppKit
import QuartzCore

/// A single glass surface and hairline rim, including the extending title bar.
/// The lower corners stay attached to the phone; only the upper corners relax on reveal.
@MainActor
final class ShellChromeView: NSView {
    private let glass = NSVisualEffectView()
    private let rim = NSView()
    private let clip = CAShapeLayer()
    private let edge = CAShapeLayer()
    private let edgeLight = CAGradientLayer()
    var bodyRadius: CGFloat = 44
    var reveal: CGFloat = 0

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = NSColor(calibratedWhite: 0.035, alpha: 1).cgColor
        layer?.mask = clip
        glass.material = .underWindowBackground
        glass.blendingMode = .behindWindow
        glass.state = .active
        glass.appearance = NSAppearance(named: .darkAqua)
        addSubview(glass)
        rim.wantsLayer = true
        rim.layer?.addSublayer(edgeLight)
        addSubview(rim)
        edge.fillColor = nil
        edge.strokeColor = NSColor.white.cgColor
        edge.lineWidth = 0.75
        edgeLight.colors = [
            NSColor.white.withAlphaComponent(0.34).cgColor,
            NSColor.white.withAlphaComponent(0.08).cgColor,
            NSColor.white.withAlphaComponent(0.17).cgColor
        ]
        edgeLight.locations = [0, 0.48, 1]
        edgeLight.startPoint = CGPoint(x: 0.25, y: 1)
        edgeLight.endPoint = CGPoint(x: 0.75, y: 0)
        edgeLight.mask = edge
    }
    required init?(coder: NSCoder) { nil }

    override func layout() {
        super.layout()
        updateOutline()
    }

    func updateOutline() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        glass.frame = bounds
        rim.frame = bounds
        clip.frame = bounds
        edgeLight.frame = bounds
        edge.frame = bounds
        let top = bodyRadius + (22 - bodyRadius) * reveal
        clip.path = Self.outline(bounds, top: top, bottom: bodyRadius)
        edge.path = Self.outline(bounds.insetBy(dx: 0.5, dy: 0.5), top: top - 0.5, bottom: bodyRadius - 0.5)
        CATransaction.commit()
    }

    static func radius(for size: NSSize) -> CGFloat {
        min(62, max(28, min(size.width, size.height) * 0.13))
    }

    static func outline(_ rect: CGRect, top: CGFloat, bottom: CGFloat) -> CGPath {
        let path = CGMutablePath()
        let limit = min(rect.width, rect.height) / 2
        // Continuous corners ease into the straight edge over a longer span than a circle.
        let t = max(0, min(top * 1.5, limit)), b = max(0, min(bottom * 1.5, limit))
        // Two tangential cubic segments approximate a continuous (superellipse) corner.
        func corner(_ radius: CGFloat, _ transform: (CGFloat, CGFloat) -> CGPoint) {
            path.addCurve(to: transform(0.1591 * radius, 0.1591 * radius),
                control1: transform(0.55 * radius, 0), control2: transform(0.30 * radius, 0.0182 * radius))
            path.addCurve(to: transform(0, radius),
                control1: transform(0.0182 * radius, 0.30 * radius), control2: transform(0, 0.55 * radius))
        }
        path.move(to: CGPoint(x: rect.minX + t, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.maxX - t, y: rect.maxY))
        corner(t) { CGPoint(x: rect.maxX - $0, y: rect.maxY - $1) }
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY + b))
        corner(b) { CGPoint(x: rect.maxX - $1, y: rect.minY + $0) }
        path.addLine(to: CGPoint(x: rect.minX + b, y: rect.minY))
        corner(b) { CGPoint(x: rect.minX + $0, y: rect.minY + $1) }
        path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY - t))
        corner(t) { CGPoint(x: rect.minX + $1, y: rect.maxY - $0) }
        path.closeSubpath()
        return path
    }
}
