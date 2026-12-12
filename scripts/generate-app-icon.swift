import AppKit
import Foundation

let outputDirectory = URL(
    fileURLWithPath: CommandLine.arguments[1],
    isDirectory: true
)
try FileManager.default.createDirectory(
    at: outputDirectory,
    withIntermediateDirectories: true
)

let variants: [(name: String, pixels: Int)] = [
    ("icon_16x16.png", 16),
    ("icon_16x16@2x.png", 32),
    ("icon_32x32.png", 32),
    ("icon_32x32@2x.png", 64),
    ("icon_128x128.png", 128),
    ("icon_128x128@2x.png", 256),
    ("icon_256x256.png", 256),
    ("icon_256x256@2x.png", 512),
    ("icon_512x512.png", 512),
    ("icon_512x512@2x.png", 1024)
]

for variant in variants {
    let size = CGFloat(variant.pixels)
    guard let bitmap = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: variant.pixels,
        pixelsHigh: variant.pixels,
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .deviceRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
    ), let context = NSGraphicsContext(bitmapImageRep: bitmap) else {
        fatalError("Unable to create bitmap for \(variant.name)")
    }

    let bounds = NSRect(x: 0, y: 0, width: size, height: size)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = context
    NSColor.clear.setFill()
    bounds.fill()
    let radius = size * 0.22
    let background = NSBezierPath(
        roundedRect: bounds.insetBy(dx: size * 0.04, dy: size * 0.04),
        xRadius: radius,
        yRadius: radius
    )
    NSGradient(
        starting: NSColor(calibratedRed: 0.16, green: 0.2, blue: 0.34, alpha: 1),
        ending: NSColor(calibratedRed: 0.08, green: 0.55, blue: 0.45, alpha: 1)
    )?.draw(in: background, angle: -45)

    let boxRect = bounds.insetBy(dx: size * 0.2, dy: size * 0.24)
    let box = NSBezierPath(
        roundedRect: boxRect,
        xRadius: size * 0.07,
        yRadius: size * 0.07
    )
    NSColor.white.withAlphaComponent(0.94).setFill()
    box.fill()

    let lidHeight = size * 0.15
    let lidRect = NSRect(
        x: boxRect.minX,
        y: boxRect.maxY - lidHeight,
        width: boxRect.width,
        height: lidHeight
    )
    let lid = NSBezierPath(
        roundedRect: lidRect,
        xRadius: size * 0.06,
        yRadius: size * 0.06
    )
    NSColor(calibratedWhite: 0.94, alpha: 1).setFill()
    lid.fill()

    let lockWidth = size * 0.16
    let lockHeight = size * 0.22
    let lockRect = NSRect(
        x: bounds.midX - lockWidth / 2,
        y: boxRect.midY - lockHeight * 0.36,
        width: lockWidth,
        height: lockHeight
    )
    let lock = NSBezierPath(
        roundedRect: lockRect,
        xRadius: size * 0.035,
        yRadius: size * 0.035
    )
    NSColor(calibratedRed: 0.08, green: 0.55, blue: 0.45, alpha: 1).setFill()
    lock.fill()
    context.flushGraphics()
    NSGraphicsContext.restoreGraphicsState()

    guard let png = bitmap.representation(using: .png, properties: [:]) else {
        fatalError("Unable to render \(variant.name)")
    }
    try png.write(to: outputDirectory.appendingPathComponent(variant.name))
}
