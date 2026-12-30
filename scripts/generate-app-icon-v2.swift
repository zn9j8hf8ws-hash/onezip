import AppKit
import Foundation

let outputDir = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
let fm = FileManager.default
let iconset = outputDir.appendingPathComponent("AppIcon.iconset", isDirectory: true)
try? fm.removeItem(at: iconset)
try fm.createDirectory(at: iconset, withIntermediateDirectories: true)
let sizes: [(String, Int)] = [
    ("icon_16x16.png", 16), ("icon_16x16@2x.png", 32),
    ("icon_32x32.png", 32), ("icon_32x32@2x.png", 64),
    ("icon_128x128.png", 128), ("icon_128x128@2x.png", 256),
    ("icon_256x256.png", 256), ("icon_256x256@2x.png", 512),
    ("icon_512x512.png", 512), ("icon_512x512@2x.png", 1024)
]

func draw(size: CGFloat) -> NSImage {
    let image = NSImage(size: NSSize(width: size, height: size))
    image.lockFocus()
    NSGraphicsContext.current?.imageInterpolation = .high
    let bounds = NSRect(x: 0, y: 0, width: size, height: size)
    let tile = NSBezierPath(roundedRect: bounds.insetBy(dx: size * 0.045, dy: size * 0.045), xRadius: size * 0.22, yRadius: size * 0.22)
    let gradient = NSGradient(colors: [
        NSColor(calibratedRed: 0.12, green: 0.62, blue: 0.66, alpha: 1),
        NSColor(calibratedRed: 0.14, green: 0.42, blue: 0.82, alpha: 1)
    ])!
    gradient.draw(in: tile, angle: -55)
    // 顶部高光
    let shine = NSBezierPath(roundedRect: NSRect(x: size * 0.16, y: size * 0.68, width: size * 0.68, height: size * 0.17), xRadius: size * 0.09, yRadius: size * 0.09)
    NSColor.white.withAlphaComponent(0.10).setFill()
    shine.fill()
    // 盒子主体
    let box = NSRect(x: size * 0.20, y: size * 0.16, width: size * 0.60, height: size * 0.50)
    let boxPath = NSBezierPath(roundedRect: box, xRadius: size * 0.09, yRadius: size * 0.09)
    NSColor.white.withAlphaComponent(0.96).setFill()
    boxPath.fill()
    // 盒盖
    let lid = NSRect(x: size * 0.14, y: size * 0.58, width: size * 0.72, height: size * 0.17)
    let lidPath = NSBezierPath(roundedRect: lid, xRadius: size * 0.08, yRadius: size * 0.08)
    NSColor(calibratedRed: 0.92, green: 0.98, blue: 0.99, alpha: 1).setFill()
    lidPath.fill()
    // 拉链
    for i in 0..<5 {
        let y = size * (0.23 + CGFloat(i) * 0.07)
        let tooth = NSRect(x: size * 0.465, y: y, width: size * 0.07, height: size * 0.045)
        NSColor(calibratedRed: 0.15, green: 0.44, blue: 0.72, alpha: 0.85).setFill()
        NSBezierPath(roundedRect: tooth, xRadius: size * 0.015, yRadius: size * 0.015).fill()
    }
    // 中央拉链头
    let pull = NSBezierPath(roundedRect: NSRect(x: size * 0.445, y: size * 0.47, width: size * 0.11, height: size * 0.16), xRadius: size * 0.035, yRadius: size * 0.035)
    NSColor(calibratedRed: 0.10, green: 0.32, blue: 0.60, alpha: 1).setFill()
    pull.fill()
    image.unlockFocus()
    return image
}

for (file, pixels) in sizes {
    let image = draw(size: CGFloat(pixels))
    guard let tiff = image.tiffRepresentation,
          let rep = NSBitmapImageRep(data: tiff),
          let png = rep.representation(using: .png, properties: [:]) else { continue }
    try png.write(to: iconset.appendingPathComponent(file))
}
let proc = Process()
proc.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
proc.arguments = ["-c", "icns", iconset.path, "-o", outputDir.appendingPathComponent("AppIcon.icns").path]
try proc.run()
proc.waitUntilExit()
try? fm.removeItem(at: iconset)
