// Draws website/assets/social.png, the picture shown when the site is shared. On a Retina Mac it
// comes out at twice the size: bring it back with  sips -z 630 1200 website/assets/social.png
import AppKit

// Windows and Linux: false while only the Mac app can be downloaded. Set to true once their
// packages are released, then run this script again (see docs/PLATFORMS.md).
let windowsAndLinuxOut = false

let W: CGFloat = 1200, H: CGFloat = 630
let img = NSImage(size: NSSize(width: W, height: H))
img.lockFocus()
NSGradient(colors: [NSColor(srgbRed: 0.91, green: 0.70, blue: 0.58, alpha: 1), NSColor(srgbRed: 0.79, green: 0.39, blue: 0.24, alpha: 1),
                    NSColor(srgbRed: 0.42, green: 0.18, blue: 0.09, alpha: 1)])!.draw(in: NSRect(x: 0, y: 0, width: W, height: H), angle: -35)
if let icon = NSImage(contentsOfFile: "docs/icon.png") { icon.draw(in: NSRect(x: 80, y: H - 80 - 120, width: 120, height: 120)) }
func text(_ s: String, _ size: CGFloat, _ weight: NSFont.Weight, _ y: CGFloat, alpha: CGFloat = 1) {
    let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: size, weight: weight), .foregroundColor: NSColor.white.withAlphaComponent(alpha)]
    NSAttributedString(string: s, attributes: attrs).draw(at: NSPoint(x: 80, y: y))
}
text("Claude Bridge", 34, .semibold, H - 270, alpha: 0.9)
text("Every Claude account.", 72, .bold, H - 370)
text("One team.", 72, .bold, H - 450)
// Platform pills: white when available, outlined when coming soon.
var x: CGFloat = 80
for (name, out) in [("Mac", true), ("Windows", windowsAndLinuxOut), ("Linux", windowsAndLinuxOut)] {
    let label = NSMutableAttributedString(string: name, attributes: [.font: NSFont.systemFont(ofSize: 24, weight: .semibold),
        .foregroundColor: out ? NSColor(srgbRed: 0.54, green: 0.23, blue: 0.09, alpha: 1) : NSColor.white])
    if !out { label.append(NSAttributedString(string: "  coming soon", attributes: [.font: NSFont.systemFont(ofSize: 19, weight: .regular), .foregroundColor: NSColor.white.withAlphaComponent(0.85)])) }
    let size = label.size(), dot: CGFloat = 12, pill = NSRect(x: x, y: 112, width: size.width + 56, height: 46)
    let path = NSBezierPath(roundedRect: pill, xRadius: 23, yRadius: 23)
    (out ? NSColor.white : NSColor(srgbRed: 0.08, green: 0.05, blue: 0.03, alpha: 0.35)).setFill(); path.fill()
    if !out { NSColor.white.withAlphaComponent(0.35).setStroke(); path.lineWidth = 1.5; path.stroke() }
    let circle = NSBezierPath(ovalIn: NSRect(x: x + 18, y: pill.midY - dot / 2, width: dot, height: dot))
    if out { NSColor(srgbRed: 0.18, green: 0.66, blue: 0.31, alpha: 1).setFill(); circle.fill() } else { NSColor.white.setStroke(); circle.lineWidth = 1.5; circle.stroke() }
    label.draw(at: NSPoint(x: x + 38, y: pill.midY - size.height / 2))
    x += pill.width + 12
}
text("Free and open source · github.com/lakeba/claude-bridge", 24, .regular, 56, alpha: 0.9)
img.unlockFocus()
let rep = NSBitmapImageRep(data: img.tiffRepresentation!)!
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: "website/assets/social.png"))
print("wrote website/assets/social.png")
