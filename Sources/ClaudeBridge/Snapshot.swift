import AppKit
import SwiftUI
import BridgeCore

/// Developer aid: `ClaudeBridge --snapshot <folder>` draws the menu and every Settings tab
/// into PNG files and quits. The bridge is not started, so nothing is registered anywhere.
@MainActor
enum Snapshot {
    static var folder: String? {
        let args = CommandLine.arguments
        guard let i = args.firstIndex(of: "--snapshot"), i + 1 < args.count else { return nil }
        return args[i + 1]
    }

    static func run(model: AppModel, into folder: String) {
        model.previewScan()
        model.claudeCLIInstalled = ProfileManager.claudeCLI() != nil
        model.refreshProfiles(save: false)
        var facts = Doctor.Facts()
        facts.profiles = model.profiles
        facts.statuses = model.statuses
        facts.bridgeEnabled = model.config.enabled
        facts.socketDir = model.config.socketDir
        Doctor.gatherLocalFacts(into: &facts)
        model.doctorChecks = Doctor.run(facts)
        model.doctorCheckedAt = Date()
        model.plugins.previewLoad()
        let t0 = Date()
        let dirs = model.usageProfiles.compactMap { p in p.code.map { (p.id, $0.configDir) } }
        let byDir = model.usageScanner.scan(configDirs: dirs.map(\.1))
        for (id, dir) in dirs { model.usage[id] = byDir[dir] ?? [] }
        model.usageUpdatedAt = Date()
        model.lastUsageScan = Date()
        print("usage scan: \(String(format: "%.1f", Date().timeIntervalSince(t0))) s, \(model.usage.values.map(\.count).reduce(0, +)) replies")
        // What the Plugins window asks when the first profile's plugins go everywhere.
        let board = model.plugins
        let pluginAsk = board.profiles.first.flatMap { first in
            board.question(board.jobs((board.plugins[first.id] ?? []).map { .init(profile: first.id, plugin: $0.id) }, on: board.profiles.map(\.id)))
        }
        let views: [(String, AnyView)] = [
            ("menu", AnyView(MenuView(model: model))),
            ("settings-general", AnyView(GeneralTab(model: model).frame(width: 620, height: 440))),
            ("settings-profiles", AnyView(ProfilesTab(model: model).frame(width: 620, height: 440))),
            ("settings-bridge", AnyView(BridgeTab(model: model).frame(width: 620, height: 440))),
            ("settings-account", AnyView(AccountTab(model: model).frame(width: 620, height: 440))),
            ("settings-about", AnyView(AboutTab(model: model).frame(width: 620, height: 440))),
            ("new-profile", AnyView(NewProfileView(model: model))),
            ("welcome", AnyView(WelcomeView(model: model))),
            ("messages", AnyView(MessagesView(model: model))),
            ("doctor", AnyView(DoctorView(model: model))),
            ("usage", AnyView(UsageView(model: model).frame(width: 640, height: 900))),
            ("move-session", AnyView(MoveSessionView(model: model).frame(height: 760))),
            ("plugins", AnyView(PluginsView(model: model).frame(width: 940, height: 640))),
            ("plugins-table", AnyView(PluginTable(board: model.plugins) { _ in true }.frame(width: 760, height: 460))),
            ("plugins-ask", AnyView(Group { if let ask = pluginAsk { AskSheet(model: model, ask: ask) } })),
            ("cleanup", AnyView(CleanupView(model: model).frame(height: 700))),
        ]
        try? FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        // The menu bar icon, on a light and a dark strip.
        for (name, appearance) in [("menubar-light", NSAppearance.Name.aqua), ("menubar-dark", .darkAqua)] {
            let icon = model.menuBarImage
            let strip = NSImage(size: NSSize(width: icon.size.width + 16, height: 24), flipped: false) { r in
                NSAppearance(named: appearance)!.performAsCurrentDrawingAppearance {
                    (appearance == .aqua ? NSColor(white: 0.93, alpha: 1) : NSColor(white: 0.16, alpha: 1)).setFill()
                    r.fill()
                    icon.draw(in: NSRect(x: 8, y: 3, width: icon.size.width, height: icon.size.height))
                }
                return true
            }
            if let tiff = strip.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff) {
                try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: (folder as NSString).appendingPathComponent("\(name).png")))
            }
        }
        for (name, view) in views {
            let host = NSHostingView(rootView: view.background(Color(nsColor: .windowBackgroundColor)))
            host.frame = NSRect(origin: .zero, size: host.fittingSize)
            let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
            window.contentView = host
            host.layoutSubtreeIfNeeded()
            host.display()
            guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { continue }
            host.cacheDisplay(in: host.bounds, to: rep)
            let path = (folder as NSString).appendingPathComponent("\(name).png")
            try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
            print("wrote \(path)")
        }
        exit(0)
    }
}
