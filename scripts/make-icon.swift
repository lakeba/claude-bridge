// Draws the app icon and writes Resources/AppIcon.icns.
//   swift scripts/make-icon.swift
import AppKit

let root = URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent().deletingLastPathComponent()
let iconset = FileManager.default.temporaryDirectory.appendingPathComponent("AppIcon.iconset")
try? FileManager.default.removeItem(at: iconset)
try FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)

func draw(_ px: Int) -> Data {
    let s = CGFloat(px)
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                               bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let ctx = NSGraphicsContext.current!.cgContext

    // Rounded-square tile with the macOS margin (824/1024 of the canvas).
    let inset = s * 100 / 1024
    let tile = CGRect(x: inset, y: inset, width: s - 2 * inset, height: s - 2 * inset)
    let path = CGPath(roundedRect: tile, cornerWidth: tile.width * 0.225, cornerHeight: tile.width * 0.225, transform: nil)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -s * 0.01), blur: s * 0.03, color: NSColor.black.withAlphaComponent(0.3).cgColor)
    ctx.addPath(path)
    ctx.setFillColor(NSColor.black.cgColor)
    ctx.fillPath()
    ctx.restoreGState()
    ctx.addPath(path)
    ctx.clip()
    let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                              colors: [NSColor(red: 0.93, green: 0.56, blue: 0.40, alpha: 1).cgColor,
                                       NSColor(red: 0.62, green: 0.27, blue: 0.16, alpha: 1).cgColor] as CFArray,
                              locations: [0, 1])!
    ctx.drawLinearGradient(gradient, start: CGPoint(x: tile.minX, y: tile.maxY), end: CGPoint(x: tile.maxX, y: tile.minY), options: [])

    // Two accounts (nodes) joined by a bridge arc, with a message travelling across.
    let white = NSColor.white.cgColor
    let left = CGPoint(x: s * 0.30, y: s * 0.40), right = CGPoint(x: s * 0.70, y: s * 0.40)
    ctx.setStrokeColor(white)
    ctx.setLineWidth(s * 0.045)
    ctx.setLineCap(.round)
    ctx.move(to: left)
    ctx.addCurve(to: right, control1: CGPoint(x: s * 0.36, y: s * 0.74), control2: CGPoint(x: s * 0.64, y: s * 0.74))
    ctx.strokePath()
    // Deck
    ctx.setLineWidth(s * 0.03)
    ctx.move(to: left); ctx.addLine(to: right)
    ctx.strokePath()
    for p in [left, right] {
        let r = s * 0.085
        ctx.setFillColor(white)
        ctx.fillEllipse(in: CGRect(x: p.x - r, y: p.y - r, width: 2 * r, height: 2 * r))
        let ir = s * 0.04
        ctx.setFillColor(NSColor(red: 0.78, green: 0.38, blue: 0.24, alpha: 1).cgColor)
        ctx.fillEllipse(in: CGRect(x: p.x - ir, y: p.y - ir, width: 2 * ir, height: 2 * ir))
    }
    let m = CGPoint(x: s * 0.5, y: s * 0.655), mr = s * 0.045
    ctx.setFillColor(white)
    ctx.fillEllipse(in: CGRect(x: m.x - mr, y: m.y - mr, width: 2 * mr, height: 2 * mr))

    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

for size in [16, 32, 128, 256, 512] {
    try draw(size).write(to: iconset.appendingPathComponent("icon_\(size)x\(size).png"))
    try draw(size * 2).write(to: iconset.appendingPathComponent("icon_\(size)x\(size)@2x.png"))
}
let out = root.appendingPathComponent("Resources/AppIcon.icns")
let p = Process()
p.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
p.arguments = ["-c", "icns", iconset.path, "-o", out.path]
try p.run(); p.waitUntilExit()
try draw(1024).write(to: root.appendingPathComponent("docs/icon.png"))
print(p.terminationStatus == 0 ? "wrote \(out.path)" : "iconutil failed")
