// Draws the DMG window background: a drag arrow, and (for builds that are not notarized)
// the steps to get past macOS's first-open block.
//   swift scripts/make-dmg-background.swift <out.png> [notarized]
import AppKit

let out = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "background.png"
let notarized = CommandLine.arguments.contains("notarized")
let W: CGFloat = 640, H: CGFloat = notarized ? 360 : 460, scale: CGFloat = 2

let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(W * scale), pixelsHigh: Int(H * scale),
                           bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                           colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
rep.size = NSSize(width: W, height: H)
NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)

// Background: warm off-white.
NSColor(red: 0.985, green: 0.975, blue: 0.965, alpha: 1).setFill()
NSRect(x: 0, y: 0, width: W, height: H).fill()

func text(_ s: String, _ rect: NSRect, size: CGFloat, weight: NSFont.Weight = .regular,
          color: NSColor = .black, align: NSTextAlignment = .center) {
    let p = NSMutableParagraphStyle()
    p.alignment = align
    p.lineSpacing = 3
    (s as NSString).draw(in: rect, withAttributes: [
        .font: NSFont.systemFont(ofSize: size, weight: weight), .foregroundColor: color, .paragraphStyle: p,
    ])
}

// Icons sit at (160, 150) and (480, 150) from the top (set by make-dmg.sh); y is flipped here.
let iconY = H - 150
text("Drag Claude Bridge to Applications", NSRect(x: 0, y: H - 62, width: W, height: 30), size: 17, weight: .semibold,
     color: NSColor(white: 0.15, alpha: 1))

// Arrow between the two icons.
let accent = NSColor(red: 0.78, green: 0.39, blue: 0.24, alpha: 1)
let arrow = NSBezierPath()
arrow.lineWidth = 5
arrow.lineCapStyle = .round
arrow.move(to: NSPoint(x: 255, y: iconY))
arrow.line(to: NSPoint(x: 375, y: iconY))
accent.setStroke()
arrow.stroke()
let head = NSBezierPath()
head.move(to: NSPoint(x: 390, y: iconY))
head.line(to: NSPoint(x: 368, y: iconY + 13))
head.line(to: NSPoint(x: 368, y: iconY - 13))
head.close()
accent.setFill()
head.fill()

if !notarized {
    // A card with the first-open steps.
    let card = NSRect(x: 40, y: 24, width: W - 80, height: 172)
    NSColor.white.setFill()
    NSBezierPath(roundedRect: card, xRadius: 12, yRadius: 12).fill()
    NSColor(white: 0.85, alpha: 1).setStroke()
    let border = NSBezierPath(roundedRect: card.insetBy(dx: 0.5, dy: 0.5), xRadius: 12, yRadius: 12)
    border.lineWidth = 1
    border.stroke()
    text("Opening it the first time", NSRect(x: card.minX + 20, y: card.maxY - 36, width: card.width - 40, height: 22),
         size: 14, weight: .semibold, color: NSColor(white: 0.15, alpha: 1), align: .left)
    let steps = """
    1.  Open Claude Bridge from Applications. If macOS says it was \u{201C}Not Opened\u{201D}, click Done.
    2.  Open System Settings \u{2192} Privacy & Security.
    3.  Scroll to \u{201C}Claude Bridge was blocked\u{201D} and click Open Anyway, then confirm.
    4.  Claude Bridge appears in the menu bar at the top right of your screen.
    """
    text(steps, NSRect(x: card.minX + 20, y: card.minY + 14, width: card.width - 40, height: card.height - 56),
         size: 12.5, color: NSColor(white: 0.25, alpha: 1), align: .left)
}

NSGraphicsContext.restoreGraphicsState()
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: out))
print("wrote \(out) (\(Int(W))x\(Int(H)) pt)")
