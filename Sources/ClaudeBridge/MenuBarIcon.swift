import AppKit
import SwiftUI
import BridgeCore

/// The menu bar icon: the bridge symbol, plus a small dot for each profile whose Claude window is
/// open, in that profile's colour. Claude's own menu bar icons are monochrome templates (macOS draws
/// them black or white), so this is where the profile colours can show in the menu bar.
enum MenuBarIcon {
    static func image(symbol: String, dots: [NSColor]) -> NSImage {
        let symbolSize: CGFloat = 16, dot: CGFloat = 6, gap: CGFloat = 3, height: CGFloat = 18
        let width = symbolSize + (dots.isEmpty ? 0 : gap + CGFloat(dots.count) * dot + CGFloat(dots.count - 1) * 2)
        let config = NSImage.SymbolConfiguration(pointSize: 14, weight: .regular)
        let glyph = NSImage(systemSymbolName: symbol, accessibilityDescription: "Claude Bridge")?
            .withSymbolConfiguration(config)
        // Drawn at display time, so labelColor matches a light or dark menu bar.
        let image = NSImage(size: NSSize(width: width, height: height), flipped: false) { _ in
            if let glyph {
                let s = glyph.size
                let r = NSRect(x: (symbolSize - s.width) / 2, y: (height - s.height) / 2, width: s.width, height: s.height)
                glyph.draw(in: r)
                NSColor.labelColor.set()
                r.fill(using: .sourceAtop)
            }
            var x = symbolSize + gap
            for color in dots {
                let circle = NSBezierPath(ovalIn: NSRect(x: x, y: (height - dot) / 2, width: dot, height: dot))
                color.setFill()
                circle.fill()
                NSColor.black.withAlphaComponent(0.25).setStroke()
                circle.lineWidth = 0.5
                circle.stroke()
                x += dot + 2
            }
            return true
        }
        image.isTemplate = false
        image.accessibilityDescription = "Claude Bridge"
        return image
    }
}

extension AppModel {
    /// Colours of the profiles whose Claude Desktop is open, in menu order.
    var openProfileColors: [NSColor] {
        profiles.filter { statuses[$0.id]?.desktopRunning == true }.map { NSColor(ProfileColor.color(for: $0)) }
    }

    var menuBarImage: NSImage { MenuBarIcon.image(symbol: statusSymbol, dots: openProfileColors) }
}
