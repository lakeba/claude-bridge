// Renders docs/orchestra.gif: one lead (you + a lead Claude session) sending work to Claude
// sessions in several accounts and apps through Claude Bridge, and getting results back.
//   swift scripts/make-readme-gif.swift
import AppKit
import ImageIO
import UniformTypeIdentifiers

let W = 880, H = 460, FRAMES = 96, FPS = 16.0
let root = URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent().deletingLastPathComponent()
let out = root.appendingPathComponent("docs/orchestra.gif")

func rgb(_ r: Int, _ g: Int, _ b: Int, _ a: CGFloat = 1) -> CGColor {
    CGColor(red: CGFloat(r) / 255, green: CGFloat(g) / 255, blue: CGFloat(b) / 255, alpha: a)
}
let bg = rgb(250, 246, 241), ink = rgb(38, 33, 30), muted = rgb(120, 110, 104)
let clay = rgb(201, 100, 60)

struct Node { let title: String; let sub: String; let x: CGFloat; let y: CGFloat; let color: CGColor; let icon: String }
let lead = Node(title: "You + lead session", sub: "one mind, one plan", x: 140, y: 230, color: clay, icon: "brain.head.profile")
let hub = CGPoint(x: 380, y: 230)
let workers: [Node] = [
    Node(title: "Work · Claude Desktop", sub: "research & docs", x: 720, y: 70, color: rgb(66, 133, 244), icon: "macwindow"),
    Node(title: "Personal · Claude Code", sub: "builds the feature", x: 760, y: 180, color: rgb(52, 168, 83), icon: "terminal"),
    Node(title: "Client · Claude Code", sub: "runs the tests", x: 760, y: 290, color: rgb(156, 39, 176), icon: "terminal"),
    Node(title: "Team · Claude Desktop", sub: "reviews & ships", x: 720, y: 400, color: rgb(255, 152, 0), icon: "macwindow"),
]

func text(_ ctx: CGContext, _ s: String, at p: CGPoint, size: CGFloat, weight: NSFont.Weight = .regular,
          color: CGColor, center: Bool = false) {
    let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: size, weight: weight),
                                                .foregroundColor: NSColor(cgColor: color)!]
    let str = NSAttributedString(string: s, attributes: attrs)
    let line = CTLineCreateWithAttributedString(str)
    let w = CTLineGetTypographicBounds(line, nil, nil, nil)
    ctx.textPosition = CGPoint(x: center ? p.x - CGFloat(w) / 2 : p.x, y: p.y)
    CTLineDraw(line, ctx)
}

func symbol(_ ctx: CGContext, _ name: String, center: CGPoint, size: CGFloat, color: CGColor) {
    guard let img = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: size, weight: .semibold)),
          let cg = img.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return }
    let r = CGRect(x: center.x - img.size.width / 2, y: center.y - img.size.height / 2, width: img.size.width, height: img.size.height)
    ctx.saveGState()
    ctx.clip(to: r, mask: cg)
    ctx.setFillColor(color)
    ctx.fill(r)
    ctx.restoreGState()
}

func bezier(_ a: CGPoint, _ b: CGPoint, _ t: CGFloat) -> CGPoint {
    let c1 = CGPoint(x: a.x + (b.x - a.x) * 0.5, y: a.y), c2 = CGPoint(x: a.x + (b.x - a.x) * 0.5, y: b.y)
    let u = 1 - t
    return CGPoint(x: u*u*u*a.x + 3*u*u*t*c1.x + 3*u*t*t*c2.x + t*t*t*b.x,
                   y: u*u*u*a.y + 3*u*u*t*c1.y + 3*u*t*t*c2.y + t*t*t*b.y)
}

func curve(_ ctx: CGContext, _ a: CGPoint, _ b: CGPoint, color: CGColor, width: CGFloat) {
    ctx.beginPath()
    ctx.move(to: a)
    ctx.addCurve(to: b, control1: CGPoint(x: a.x + (b.x - a.x) * 0.5, y: a.y), control2: CGPoint(x: a.x + (b.x - a.x) * 0.5, y: b.y))
    ctx.setStrokeColor(color)
    ctx.setLineWidth(width)
    ctx.strokePath()
}

func pill(_ ctx: CGContext, _ rect: CGRect, fill: CGColor, stroke: CGColor? = nil, radius: CGFloat = 14) {
    let path = CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
    ctx.addPath(path); ctx.setFillColor(fill); ctx.fillPath()
    if let stroke { ctx.addPath(path); ctx.setStrokeColor(stroke); ctx.setLineWidth(1.5); ctx.strokePath() }
}

func ease(_ t: CGFloat) -> CGFloat { t < 0.5 ? 2 * t * t : 1 - pow(-2 * t + 2, 2) / 2 }

func frame(_ f: Int) -> CGImage {
    let ctx = CGContext(data: nil, width: W * 2, height: H * 2, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.scaleBy(x: 2, y: 2)
    ctx.setFillColor(bg); ctx.fill(CGRect(x: 0, y: 0, width: W, height: H))
    // y grows upwards in CoreGraphics: flip node coordinates (given from the top).
    func P(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x, y: CGFloat(H) - y) }

    let phase = CGFloat(f) / CGFloat(FRAMES)          // 0…1 over the loop
    // Timeline: 0–0.45 tasks fan out (staggered), 0.45–0.9 results come back, then a short rest.
    let leadP = P(lead.x + 70, lead.y), hubP = P(hub.x, hub.y)

    // Links.
    curve(ctx, leadP, hubP, color: rgb(201, 100, 60, 0.35), width: 3)
    for w in workers { curve(ctx, hubP, P(w.x - 120, w.y), color: rgb(120, 110, 104, 0.22), width: 2.5) }

    // Hub: Claude Bridge.
    let pulse = 1 + 0.06 * sin(phase * .pi * 8)
    let hr: CGFloat = 46 * pulse
    pill(ctx, CGRect(x: hubP.x - hr, y: hubP.y - hr, width: hr * 2, height: hr * 2), fill: rgb(201, 100, 60), radius: hr)
    symbol(ctx, "point.3.connected.trianglepath.dotted", center: hubP, size: 30, color: rgb(255, 255, 255))
    text(ctx, "Claude Bridge", at: CGPoint(x: hubP.x, y: hubP.y - 70), size: 15, weight: .semibold, color: ink, center: true)
    text(ctx, "routes across accounts", at: CGPoint(x: hubP.x, y: hubP.y - 88), size: 12, color: muted, center: true)

    // Lead card.
    pill(ctx, CGRect(x: leadP.x - 200, y: leadP.y - 42, width: 200, height: 84), fill: rgb(255, 255, 255), stroke: rgb(201, 100, 60, 0.6))
    symbol(ctx, lead.icon, center: CGPoint(x: leadP.x - 165, y: leadP.y), size: 26, color: clay)
    text(ctx, lead.title, at: CGPoint(x: leadP.x - 140, y: leadP.y + 4), size: 14, weight: .semibold, color: ink)
    text(ctx, lead.sub, at: CGPoint(x: leadP.x - 140, y: leadP.y - 16), size: 12, color: muted)

    // Workers and their messages.
    var done = 0
    for (i, w) in workers.enumerated() {
        let start = 0.04 + CGFloat(i) * 0.08                   // staggered sends
        let outT = (phase - start) / 0.22                      // lead → hub → worker
        let backStart = 0.5 + CGFloat(i) * 0.07
        let backT = (phase - backStart) / 0.22                 // worker → hub → lead
        let wp = P(w.x - 120, w.y)
        let working = outT >= 1 && backT < 0
        let finished = backT >= 1
        if finished { done += 1 }

        // Card.
        let glow = working ? (0.55 + 0.45 * sin(phase * .pi * 20 + CGFloat(i))) : (finished ? 1 : 0.35)
        pill(ctx, CGRect(x: wp.x, y: wp.y - 34, width: 230, height: 68), fill: rgb(255, 255, 255),
             stroke: w.color.copy(alpha: glow))
        symbol(ctx, w.icon, center: CGPoint(x: wp.x + 26, y: wp.y), size: 20, color: w.color)
        text(ctx, w.title, at: CGPoint(x: wp.x + 48, y: wp.y + 4), size: 13, weight: .semibold, color: ink)
        text(ctx, finished ? "✓ done" : (working ? "working…" : w.sub), at: CGPoint(x: wp.x + 48, y: wp.y - 15),
             size: 12, color: finished ? rgb(52, 168, 83) : muted)

        // Outgoing task dot.
        if outT > 0 && outT < 1 {
            let t = ease(outT)
            let p = t < 0.45 ? bezier(leadP, hubP, t / 0.45) : bezier(hubP, wp, (t - 0.45) / 0.55)
            ctx.setFillColor(w.color); ctx.fillEllipse(in: CGRect(x: p.x - 7, y: p.y - 7, width: 14, height: 14))
        }
        // Returning result dot.
        if backT > 0 && backT < 1 {
            let t = ease(backT)
            let p = t < 0.55 ? bezier(wp, hubP, t / 0.55) : bezier(hubP, leadP, (t - 0.55) / 0.45)
            ctx.setFillColor(rgb(52, 168, 83)); ctx.fillEllipse(in: CGRect(x: p.x - 7, y: p.y - 7, width: 14, height: 14))
            ctx.setStrokeColor(rgb(255, 255, 255)); ctx.setLineWidth(2)
            ctx.strokeEllipse(in: CGRect(x: p.x - 7, y: p.y - 7, width: 14, height: 14))
        }
    }

    // Caption.
    let caption = done == workers.count ? "4 accounts · 4 apps · 1 plan — all done"
        : phase < 0.45 ? "One plan, fanned out to every account…" : "…results flow back to one mind"
    text(ctx, caption, at: CGPoint(x: 40, y: 28), size: 16, weight: .semibold, color: ink)
    text(ctx, "claude-bridge", at: CGPoint(x: 40, y: CGFloat(H) - 30), size: 12, weight: .medium, color: muted)
    return ctx.makeImage()!
}

let dest = CGImageDestinationCreateWithURL(out as CFURL, UTType.gif.identifier as CFString, FRAMES, nil)!
CGImageDestinationSetProperties(dest, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0]] as CFDictionary)
for f in 0..<FRAMES {
    // Hold the last frame a little longer, so "all done" can be read.
    let delay = f == FRAMES - 1 ? 1.6 : 1 / FPS
    CGImageDestinationAddImage(dest, frame(f), [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: delay]] as CFDictionary)
}
CGImageDestinationFinalize(dest)
// A still of the busiest moment, for places that don't animate.
let still = NSBitmapImageRep(cgImage: frame(Int(Double(FRAMES) * 0.4)))
try! still.representation(using: .png, properties: [:])!.write(to: root.appendingPathComponent("docs/orchestra.png"))
print("wrote \(out.path)")
