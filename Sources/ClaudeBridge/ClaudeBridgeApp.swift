import SwiftUI
import AppKit
import BridgeCore

@main
struct ClaudeBridgeApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    var body: some Scene {
        MenuBarExtra {
            MenuView(model: delegate.model)
        } label: {
            MenuBarLabel(model: delegate.model)
        }
        .menuBarExtraStyle(.window)

        Settings {
            SettingsView(model: delegate.model)
        }

        Window("Messages", id: "messages") {
            MessagesView(model: delegate.model)
        }
        .windowResizability(.contentSize)

        Window("Clean Up Sessions", id: "cleanup") {
            CleanupView(model: delegate.model)
        }
        .windowResizability(.contentSize)
        .defaultPosition(.center)

        Window("Move Session", id: "move-session") {
            MoveSessionView(model: delegate.model)
        }
        .windowResizability(.contentSize)
        .defaultPosition(.center)

        Window("Usage", id: "usage") {
            UsageView(model: delegate.model)
        }
        .defaultPosition(.center)

        Window("Plugins", id: "plugins") {
            PluginsView(model: delegate.model)
        }
        .defaultSize(width: 940, height: 640)
        .defaultPosition(.center)

        Window("Doctor", id: "doctor") {
            DoctorView(model: delegate.model)
        }
        .windowResizability(.contentSize)
        .defaultPosition(.center)

        Window("Welcome to Claude Bridge", id: "welcome") {
            WelcomeView(model: delegate.model)
        }
        .windowResizability(.contentSize)
        .defaultPosition(.center)

        Window("New Profile", id: "new-profile") {
            NewProfileView(model: delegate.model)
        }
        .windowResizability(.contentSize)
        .defaultPosition(.center)
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let model: AppModel
    private var sigterm: DispatchSourceSignal?

    override init() {
        // Started from a Claude Code session, the app would carry that session's account setting
        // and hand it to every Claude it opens. Drop it before anything starts.
        ProfileManager.clearClaudeSettings()
        model = AppModel(startBridge: Snapshot.folder == nil)
        super.init()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        if let folder = Snapshot.folder { Snapshot.run(model: model, into: folder) }
        signal(SIGPIPE, SIG_IGN)
        // `launchctl`/`kill` send SIGTERM: leave the registries clean before exiting.
        signal(SIGTERM, SIG_IGN)
        let src = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        src.setEventHandler { [weak self] in
            self?.model.shutdown()
            exit(0)
        }
        src.resume()
        sigterm = src
    }

    /// claudebridge://pair/… (and the https pairing page, once there is one) opens the pairing window.
    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls where model.relay.handle(url: url) { model.openJoin() }
    }

    func applicationWillTerminate(_ notification: Notification) {
        model.shutdown()
    }
}

/// Brings this accessory app forward so a window it opens is not hidden behind others.
@MainActor func activateApp() {
    NSApp.activate(ignoringOtherApps: true)
}
