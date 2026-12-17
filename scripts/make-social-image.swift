// Draws website/assets/social.png (1200×630), the picture shown when the site is shared.
import AppKit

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
text("Claude Bridge", 34, .semibold, H - 290, alpha: 0.9)
text("Every Claude account.", 72, .bold, H - 390)
text("One team.", 72, .bold, H - 470)
text("Free and open source Mac menu bar app · github.com/lakeba/claude-bridge", 24, .regular, 70, alpha: 0.9)
img.unlockFocus()
let rep = NSBitmapImageRep(data: img.tiffRepresentation!)!
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: "website/assets/social.png"))
print("wrote website/assets/social.png")
