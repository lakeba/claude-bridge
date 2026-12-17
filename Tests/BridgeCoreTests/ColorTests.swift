import Foundation
import AppKit
import Testing
@testable import BridgeCore

@Suite struct ColorTests {
    @Test func sameColoursAsClaudeMultiprofile() {
        #expect(ProfileColors.hues.map(\.name) == ["orange", "red", "yellow", "green", "teal", "blue", "purple", "pink"])
        #expect(ProfileColors.degrees(for: "blue") == 210)
        #expect(ProfileColors.degrees(for: "beige") == nil)
    }

    /// Tints an app's icon and attaches it as a custom icon, then removes it again,
    /// on a throwaway app bundle (no profile, Claude or registry involved).
    @Test func appliesAndRemovesCustomIcon() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("color-\(UUID().uuidString)")
        let app = dir.appendingPathComponent("Test.app").path
        try FileManager.default.createDirectory(atPath: "\(app)/Contents/Resources", withIntermediateDirectories: true)
        let img = NSImage(size: NSSize(width: 64, height: 64))
        img.lockFocus(); NSColor.orange.setFill(); NSRect(x: 0, y: 0, width: 64, height: 64).fill(); img.unlockFocus()
        try img.tiffRepresentation!.write(to: URL(fileURLWithPath: "\(app)/Contents/Resources/AppIcon.icns"))
        defer { try? FileManager.default.removeItem(at: dir) }

        let base = try #require(ProfileColors.icon(of: app))
        #expect(ProfileColors.tinted(base, degrees: 210) != nil)

        let p = ClaudeProfile(name: "color-test-\(UUID().uuidString.prefix(6))",
                              desktop: .init(dataDir: dir.path, appPath: app, claudeAppPath: app, color: nil))
        try ProfileColors.apply("blue", to: p)
        #expect(ProfileColors.hasCustomIcon(app))
        try ProfileColors.apply(nil, to: p)
        #expect(!ProfileColors.hasCustomIcon(app))
    }
}
