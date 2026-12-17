import AppKit
import CoreImage

/// Per-profile Dock colours, as claude-multiprofile does them: Claude's own icon, hue-rotated,
/// attached as a Finder custom icon to the profile's copy of Claude and to its launcher. The
/// app bundle itself is not edited, so its signature (and Anthropic's Team ID) stay intact.
public enum ProfileColors {
    /// Hue rotations in degrees: the same names and values as claude-multiprofile.
    public static let hues: [(name: String, degrees: Double)] = [
        ("orange", 25), ("red", 330), ("yellow", 55), ("green", 110),
        ("teal", 160), ("blue", 210), ("purple", 265), ("pink", 300),
    ]

    public static func degrees(for color: String) -> Double? { hues.first { $0.name == color }?.degrees }

    /// Claude's icon from an app bundle (the first .icns in Resources; its name has changed over releases).
    static func icon(of app: String) -> NSImage? {
        let res = "\(app)/Contents/Resources"
        guard let f = (try? FileManager.default.contentsOfDirectory(atPath: res))?
            .first(where: { $0.lowercased().hasSuffix(".icns") }) else { return nil }
        return NSImage(contentsOfFile: "\(res)/\(f)")
    }

    /// The icon with its hue rotated, rendered at 1024 px.
    public static func tinted(_ image: NSImage, degrees: Double) -> NSImage? {
        guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        let filter = CIFilter(name: "CIHueAdjust")!
        filter.setValue(CIImage(cgImage: cg), forKey: kCIInputImageKey)
        filter.setValue(degrees * .pi / 180, forKey: kCIInputAngleKey)
        guard let out = filter.outputImage,
              let result = CIContext().createCGImage(out, from: out.extent) else { return nil }
        return NSImage(cgImage: result, size: NSSize(width: result.width, height: result.height))
    }

    /// Applies `color` (nil: back to the standard icon) to the profile's copy and launcher.
    /// A running copy keeps its old Dock tile until it is quit and opened again.
    public static func apply(_ color: String?, to p: ClaudeProfile) throws {
        guard let d = p.desktop, !p.isDefault else { return }
        let targets = [ProfileManager.clonePath(for: p.name), d.appPath].filter { FileManager.default.fileExists(atPath: $0) }
        var image: NSImage?
        if let color {
            guard let deg = degrees(for: color) else { throw ProfileError.failed("Unknown colour \(color).") }
            let source = FileManager.default.fileExists(atPath: ProfileManager.clonePath(for: p.name))
                ? ProfileManager.clonePath(for: p.name) : d.claudeAppPath
            guard let base = icon(of: source), let t = tinted(base, degrees: deg) else {
                throw ProfileError.failed("Could not read Claude's icon to tint it.")
            }
            image = t
        }
        for target in targets {
            // A nil image removes the custom icon (both the Icon\r file and the FinderInfo flag).
            if !NSWorkspace.shared.setIcon(image, forFile: target, options: []) {
                throw ProfileError.failed("Could not set the icon of \(ProfileManager.tildify(target)).")
            }
            ProfileManager.refreshInLaunchServices(target)
        }
    }

    /// Whether a bundle carries a custom icon (an update replaces the bundle and drops it).
    public static func hasCustomIcon(_ path: String) -> Bool {
        FileManager.default.fileExists(atPath: "\(path)/Icon\r")
    }
}

extension ProfileManager {
    /// Finder and the Dock cache icons per bundle: nudge both after a change.
    static func refreshInLaunchServices(_ app: String) {
        _ = run("/usr/bin/touch", [app])
        _ = run("/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister", ["-f", app])
    }

    /// Sets a profile's Dock colour (nil removes it) and records it in the shared registry.
    public static func setColor(_ color: String?, for p: ClaudeProfile) throws {
        guard p.desktop != nil, !p.isDefault else { return }
        if color != nil, copyState(p) == .missing {
            throw ProfileError.failed("Give the profile its own copy of Claude first: the colour lives on that copy.")
        }
        try ProfileColors.apply(color, to: p)
        try ProfileRegistry.updateDesktopColor(p.name, color)
    }
}
