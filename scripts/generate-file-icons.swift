import AppKit
import Foundation

struct Spec {
    let name: String
    let label: String
    let color: NSColor
}

let outputDir = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
let fm = FileManager.default
try fm.createDirectory(at: outputDir, withIntermediateDirectories: true)

let specs: [Spec] = [
    Spec(name: "OneZipZIP", label: "ZIP", color: NSColor(calibratedRed: 0.22, green: 0.52, blue: 0.95, alpha: 1)),
    Spec(name: "OneZip7Z", label: "7Z", color: NSColor(calibratedRed: 0.20, green: 0.66, blue: 0.52, alpha: 1)),
    Spec(name: "OneZipRAR", label: "RAR", color: NSColor(calibratedRed: 0.72, green: 0.34, blue: 0.80, alpha: 1)),
    Spec(name: "OneZipTAR", label: "TAR", color: NSColor(calibratedRed: 0.78, green: 0.52, blue: 0.22, alpha: 1)),
    Spec(name: "OneZipGZ", label: "GZ", color: NSColor(calibratedRed: 0.84, green: 0.40, blue: 0.28, alpha: 1)),
    Spec(name: "OneZipXZ", label: "XZ", color: NSColor(calibratedRed: 0.28, green: 0.42, blue: 0.78, alpha: 1)),
    Spec(name: "OneZipBZ2", label: "BZ2", color: NSColor(calibratedRed: 0.62, green: 0.46, blue: 0.26, alpha: 1)),
    Spec(name: "OneZipISO", label: "ISO", color: NSColor(calibratedRed: 0.22, green: 0.28, blue: 0.40, alpha: 1)),
    Spec(name: "OneZip001", label: "001", color: NSColor(calibratedRed: 0.40, green: 0.42, blue: 0.48, alpha: 1)),
    Spec(name: "OneZipARC", label: "ARC", color: NSColor(calibratedRed: 0.12, green: 0.56, blue: 0.58, alpha: 1))
]

let sizes: [(String, Int)] = [
    ("icon_16x16.png", 16), ("icon_16x16@2x.png", 32),
    ("icon_32x32.png", 32), ("icon_32x32@2x.png", 64),
    ("icon_128x128.png", 128), ("icon_128x128@2x.png", 256),
    ("icon_256x256.png", 256), ("icon_256x256@2x.png", 512),
    ("icon_512x512.png", 512), ("icon_512x512@2x.png", 1024)
]

func drawIcon(size: CGFloat, spec: Spec) -> NSImage {
    let image = NSImage(size: NSSize(width: size, height: size))
    image.lockFocus()
    NSGraphicsContext.current?.imageInterpolation = .high
    let rect = NSRect(x: 0, y: 0, width: size, height: size)
    // 文档底
    let doc = NSRect(x: size * 0.16, y: size * 0.08, width: size * 0.68, height: size * 0.84)
    let path = NSBezierPath(roundedRect: doc, xRadius: size * 0.11, yRadius: size * 0.11)
    NSColor.white.withAlphaComponent(0.96).setFill()
    path.fill()
    NSColor.black.withAlphaComponent(0.14).setStroke()
    path.lineWidth = max(1, size * 0.015)
    path.stroke()
    // 顶部色带
    let band = NSRect(x: doc.minX, y: doc.maxY - size * 0.34, width: doc.width, height: size * 0.34)
    let bandPath = NSBezierPath(roundedRect: band, xRadius: size * 0.11, yRadius: size * 0.11)
    spec.color.setFill()
    bandPath.fill()
    let cover = NSRect(x: doc.minX, y: doc.maxY - size * 0.34, width: doc.width, height: size * 0.18)
    spec.color.setFill()
    cover.fill()
    // 拉链齿
    for i in 0..<5 {
        let y = doc.minY + size * (0.16 + Double(i) * 0.095)
        let tooth = NSRect(x: size * 0.47, y: y, width: size * 0.06, height: size * 0.045)
        NSColor(calibratedWhite: 0.72, alpha: 1).setFill()
        NSBezierPath(roundedRect: tooth, xRadius: size * 0.012, yRadius: size * 0.012).fill()
    }
    // 标签文字
    let para = NSMutableParagraphStyle()
    para.alignment = .center
    let fontSize = size * (spec.label.count >= 3 ? 0.18 : 0.22)
    let attrs: [NSAttributedString.Key: Any] = [
        .font: NSFont.systemFont(ofSize: fontSize, weight: .heavy),
        .foregroundColor: NSColor.white,
        .paragraphStyle: para
    ]
    let textRect = NSRect(x: doc.minX, y: doc.maxY - size * 0.30, width: doc.width, height: size * 0.24)
    (spec.label as NSString).draw(in: textRect, withAttributes: attrs)
    image.unlockFocus()
    return image
}

for spec in specs {
    let iconset = outputDir.appendingPathComponent("\(spec.name).iconset", isDirectory: true)
    try? fm.removeItem(at: iconset)
    try fm.createDirectory(at: iconset, withIntermediateDirectories: true)
    for (file, pixels) in sizes {
        let image = drawIcon(size: CGFloat(pixels), spec: spec)
        guard let tiff = image.tiffRepresentation,
              let rep = NSBitmapImageRep(data: tiff),
              let png = rep.representation(using: .png, properties: [:]) else { continue }
        try png.write(to: iconset.appendingPathComponent(file))
    }
    let icns = outputDir.appendingPathComponent("\(spec.name).icns")
    let proc = Process()
    proc.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
    proc.arguments = ["-c", "icns", iconset.path, "-o", icns.path]
    try proc.run()
    proc.waitUntilExit()
    try? fm.removeItem(at: iconset)
}
