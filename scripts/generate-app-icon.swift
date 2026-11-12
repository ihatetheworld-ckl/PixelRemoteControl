import AppKit
import Foundation

// Original vector artwork, rendered at every native macOS icon size (no resampling).
// Usage: swift scripts/generate-app-icon.swift OUTPUT_DIRECTORY
let destination = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
let dark = CommandLine.arguments.contains("--dark")
let foregroundOnly = CommandLine.arguments.contains("--foreground-only")
let iconset = destination.appendingPathComponent("AppIcon.iconset", isDirectory: true)
try FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)

func color(_ hex: UInt32, _ alpha: CGFloat = 1) -> NSColor {
    NSColor(calibratedRed: CGFloat((hex >> 16) & 255) / 255,
        green: CGFloat((hex >> 8) & 255) / 255, blue: CGFloat(hex & 255) / 255, alpha: alpha)
}

func rounded(_ rect: NSRect, _ radius: CGFloat) -> NSBezierPath {
    NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius)
}

func gradient(_ path: NSBezierPath, _ colors: [NSColor], angle: CGFloat = -90) {
    NSGradient(colors: colors)!.draw(in: path, angle: angle)
}

func stroke(_ path: NSBezierPath, _ tint: NSColor, _ width: CGFloat) {
    tint.setStroke(); path.lineWidth = width; path.stroke()
}

func artwork() {
    if !foregroundOnly {
    let tile = rounded(NSRect(x: 80, y: 80, width: 864, height: 864), 194)
    NSGraphicsContext.saveGraphicsState()
    let tileShadow = NSShadow()
    tileShadow.shadowColor = color(0x102E66, 0.24)
    tileShadow.shadowBlurRadius = 22; tileShadow.shadowOffset = NSSize(width: 0, height: -7)
    tileShadow.set(); color(0x4086ED).setFill(); tile.fill()
    NSGraphicsContext.restoreGraphicsState()
    gradient(tile, dark ? [color(0x283B55), color(0x17253D), color(0x101725)] :
        [color(0x77DFE4), color(0x4D9EED), color(0x3463E8)])
    stroke(rounded(NSRect(x: 82, y: 82, width: 860, height: 860), 192), color(0xFFFFFF, dark ? 0.20 : 0.45), 3)
    }

    // Rear device: a dark blue reflection with the Pixel camera visor.
    let rear = rounded(NSRect(x: 282, y: 268, width: 294, height: 540), 62)
    NSGraphicsContext.saveGraphicsState()
    let rearShadow = NSShadow()
    rearShadow.shadowColor = color(0x102764, 0.25)
    rearShadow.shadowBlurRadius = 25; rearShadow.shadowOffset = NSSize(width: 0, height: -12)
    rearShadow.set(); color(0x2545A7).setFill(); rear.fill()
    NSGraphicsContext.restoreGraphicsState()
    gradient(rear, [color(0x3B60D8), color(0x183280)])
    stroke(rear, color(0x132C7B, 0.85), 6)
    stroke(rounded(NSRect(x: 291, y: 277, width: 276, height: 522), 54), color(0xBACFFF, 0.27), 3)
    let visor = rounded(NSRect(x: 316, y: 723, width: 226, height: 43), 21.5)
    gradient(visor, [color(0x10255C), color(0x263E8A)], angle: 0)
    stroke(visor, color(0xB3D4FF, 0.22), 2)
    for x: CGFloat in [340, 370] {
        color(0x758FCB).setFill()
        NSBezierPath(ovalIn: NSRect(x: x, y: 735, width: 19, height: 19)).fill()
        color(0x132956).setFill()
        NSBezierPath(ovalIn: NSRect(x: x + 4, y: 739, width: 11, height: 11)).fill()
    }

    // The front glass overlaps the reflection. A circular camera makes it a Pixel.
    let front = rounded(NSRect(x: 448, y: 180, width: 294, height: 540), 62)
    NSGraphicsContext.saveGraphicsState()
    let frontShadow = NSShadow()
    frontShadow.shadowColor = color(0x124C99, 0.22)
    frontShadow.shadowBlurRadius = 28; frontShadow.shadowOffset = NSSize(width: 0, height: -10)
    frontShadow.set(); color(0xA9F4F5, 0.55).setFill(); front.fill()
    NSGraphicsContext.restoreGraphicsState()
    gradient(front, [color(0xD8FFF8, 0.76), color(0x8FE9F9, 0.66), color(0xA5BEFF, 0.62)])
    stroke(front, color(0xECFFFF, 0.89), 7)
    stroke(rounded(NSRect(x: 455, y: 187, width: 280, height: 526), 55), color(0xFFFFFF, 0.26), 2)
    color(0x27558D, 0.62).setFill()
    NSBezierPath(ovalIn: NSRect(x: 588, y: 685, width: 14, height: 14)).fill()
    color(0xF1FFFF, 0.94).setFill()
    rounded(NSRect(x: 541, y: 201, width: 108, height: 7), 3.5).fill()
}

func render(_ pixels: Int, to url: URL) throws {
    let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
        colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    let context = NSGraphicsContext(bitmapImageRep: bitmap)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = context
    context.cgContext.scaleBy(x: CGFloat(pixels) / 1024, y: CGFloat(pixels) / 1024)
    artwork()
    NSGraphicsContext.restoreGraphicsState()
    try bitmap.representation(using: .png, properties: [:])!.write(to: url)
}

for points in [16, 32, 128, 256, 512] {
    try render(points, to: iconset.appendingPathComponent("icon_\(points)x\(points).png"))
    try render(points * 2, to: iconset.appendingPathComponent("icon_\(points)x\(points)@2x.png"))
}
try render(1024, to: destination.appendingPathComponent("AppIcon.png"))
print("Rendered original Pixel Mirror icon into \(destination.path)")
