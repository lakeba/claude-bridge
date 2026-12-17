import Foundation
import AppKit
import UserNotifications
import SwiftUI
import BridgeCore

/// Claude Bridge's own "finished" and "needs your answer" notifications. Unlike Claude's own,
/// they say which profile, and a click opens the session in that profile's Claude, not in
/// whichever copy of Claude macOS picks (they all share one app id).
enum NotifyPrefs {
    static var d: UserDefaults { .standard }
    static var enabled: Bool { get { d.object(forKey: "notify.enabled") as? Bool ?? true } set { d.set(newValue, forKey: "notify.enabled") } }
    static var finished: Bool { get { d.object(forKey: "notify.finished") as? Bool ?? true } set { d.set(newValue, forKey: "notify.finished") } }
    static var waiting: Bool { get { d.object(forKey: "notify.waiting") as? Bool ?? true } set { d.set(newValue, forKey: "notify.waiting") } }
    static var skipFront: Bool { get { d.object(forKey: "notify.skipFront") as? Bool ?? true } set { d.set(newValue, forKey: "notify.skipFront") } }
    static var muted: Set<String> { get { Set(d.stringArray(forKey: "notify.muted") ?? []) } set { d.set(Array(newValue), forKey: "notify.muted") } }
}

extension AppModel {
    /// Called every few seconds: reads the registries and notifies about real changes.
    func watchSessions() {
        guard NotifyPrefs.enabled else { _ = sessionWatcher.update([]); return }
        let scheduled = Set(sidebarSessions.values.joined().filter(\.isScheduledRun).map(\.cliSessionId))
        let all = config.accounts.filter(\.enabled).flatMap { Registry.scan($0, excludingPID: getpid()) }
            .filter { !(($0.name == config.bridgeName) && Registry.isBridgeProcess($0.pid)) && !scheduled.contains($0.sessionId ?? "") }
        for e in sessionWatcher.update(all) { notify(about: e) }
    }

    /// One sample per profile, on a running session of it, routed like a real one.
    func sendTestNotifications() {
        for a in config.accounts.filter(\.enabled) {
            guard let s = Registry.scan(a, excludingPID: getpid())
                .filter({ !(($0.name == config.bridgeName) && Registry.isBridgeProcess($0.pid)) })
                .sorted(by: { ($0.entrypoint == "cli" ? 0 : 1) < ($1.entrypoint == "cli" ? 0 : 1) }).first else { continue }
            notify(about: SessionWatcher.Event(kind: .finished, session: s, workedFor: 240), test: true)
        }
    }

    private func notify(about e: SessionWatcher.Event, test: Bool = false) {
        let s = e.session
        guard let a = config.account(s.accountID), let p = profile(forAccount: a), !NotifyPrefs.muted.contains(p.id) else { return }
        if e.kind == .finished, !NotifyPrefs.finished { return }
        if e.kind == .needsAnswer, !NotifyPrefs.waiting { return }
        // Not for a session whose Claude you're looking at.
        if !test, NotifyPrefs.skipFront, s.entrypoint == "claude-desktop",
           let front = NSWorkspace.shared.frontmostApplication?.processIdentifier,
           instances.contains(where: { $0.profileID == p.id && $0.pid == front }) { return }

        let c = UNMutableNotificationContent()
        c.title = (test ? "Test: " : "") + (e.kind == .finished ? "\(s.name) finished" : "\(s.name) needs your answer")
        var parts = [p.displayName]
        if let cwd = s.cwd { parts.append((cwd as NSString).lastPathComponent) }
        if e.kind == .finished, e.workedFor >= 60 { parts.append("worked \(Int(e.workedFor / 60)) min") }
        c.body = parts.joined(separator: " · ")
        c.sound = .default
        c.threadIdentifier = p.id
        c.userInfo = ["profile": p.id, "session": s.sessionId ?? "", "entrypoint": s.entrypoint ?? "", "pid": Int(s.pid)]
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: c, trigger: nil))
    }

    /// Brings the Terminal or iTerm tab using `tty` to the front (macOS asks once to allow it).
    static func selectTab(tty: String, in bundleID: String) -> Bool {
        let script: String
        switch bundleID {
        case "com.apple.Terminal":
            script = """
            tell application "Terminal"
              repeat with w in windows
                repeat with t in tabs of w
                  if tty of t is "\(tty)" then
                    set selected of t to true
                    set index of w to 1
                    activate
                    return true
                  end if
                end repeat
              end repeat
            end tell
            return false
            """
        case "com.googlecode.iterm2":
            script = """
            tell application "iTerm2"
              repeat with w in windows
                repeat with t in tabs of w
                  repeat with s in sessions of t
                    if tty of s is "\(tty)" then
                      select w
                      tell t to select
                      tell s to select
                      activate
                      return true
                    end if
                  end repeat
                end repeat
              end repeat
            end tell
            return false
            """
        default:
            return false
        }
        var error: NSDictionary?
        return NSAppleScript(source: script)?.executeAndReturnError(&error).booleanValue ?? false
    }

    /// A click on one of our notifications: open that session in its own Claude.
    func openFromNotification(_ info: [AnyHashable: Any]) {
        guard let pid = info["profile"] as? String, let p = profiles.first(where: { $0.id == pid }) else { return }
        let session = info["session"] as? String ?? ""
        if info["entrypoint"] as? String != "claude-desktop" {
            // A terminal or editor session: bring forward the app it runs in.
            // Ask Terminal and iTerm, if open, for the tab on the session's terminal device.
            if let sp = info["pid"] as? Int, let tty = Registry.tty(of: Int32(sp)) {
                for id in ["com.apple.Terminal", "com.googlecode.iterm2"]
                where !NSRunningApplication.runningApplications(withBundleIdentifier: id).isEmpty {
                    if Self.selectTab(tty: tty, in: id) { return }
                }
            }
            if let sp = info["pid"] as? Int, let host = Registry.hostApp(of: Int32(sp)),
               let app = NSRunningApplication(processIdentifier: host.pid) {
                app.activate(options: [.activateAllWindows])
            } else {
                NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/Utilities/Terminal.app"))
            }
            return
        }
        if let inst = instances.first(where: { $0.profileID == pid }) {
            if !session.isEmpty { SessionMover.addToRunningApp(at: inst.appPath, cliSessionId: session) }
            NSRunningApplication(processIdentifier: inst.pid)?.activate()
        } else {
            openDesktop(p)
        }
    }
}

/// Routes notification clicks, and shows banners even while Claude Bridge is the active app.
final class NotificationRouter: NSObject, UNUserNotificationCenterDelegate {
    weak var model: AppModel?

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                withCompletionHandler done: @escaping () -> Void) {
        let info = response.notification.request.content.userInfo
        Task { @MainActor in self.model?.openFromNotification(info); done() }
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler done: @escaping (UNNotificationPresentationOptions) -> Void) {
        done([.banner, .sound, .list])
    }
}

struct NotificationsTab: View {
    @Bindable var model: AppModel
    @AppStorage("notify.enabled") private var enabled = true
    @AppStorage("notify.finished") private var finished = true
    @AppStorage("notify.waiting") private var waiting = true
    @AppStorage("notify.skipFront") private var skipFront = true
    @State private var muted = NotifyPrefs.muted

    var body: some View {
        Form {
            Section {
                Toggle(isOn: $enabled) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Session notifications")
                        Text("Claude Bridge tells you when a Claude Code session finishes or waits for you, with its profile's name, and a click opens it in the right Claude.")
                            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            if enabled {
                Section {
                    Toggle(isOn: $finished) { label("When a session finishes", "After it's worked at least 30 seconds, so quick replies stay quiet.") }
                    Toggle(isOn: $waiting) { label("When a session needs your answer", "When Claude Code reports it's waiting on you, such as for a permission.") }
                    Toggle(isOn: $skipFront) { label("Not while that Claude is in front", "You're already looking at it.") }
                    HStack { Spacer(); Button("Send Test Notifications") { model.sendTestNotifications() } }
                }
                Section("Profiles") {
                    ForEach(model.profiles.filter { $0.code != nil }) { p in
                        Toggle(isOn: Binding(get: { !muted.contains(p.id) }, set: { on in
                            if on { muted.remove(p.id) } else { muted.insert(p.id) }
                            NotifyPrefs.muted = muted
                        })) {
                            HStack(spacing: 6) { Circle().fill(ProfileColor.color(for: p)).frame(width: 8, height: 8); Text(p.displayName) }
                        }
                    }
                }
                Section {
                    HStack(alignment: .top) {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                        Text("Turn off Claude's own notifications, or you'll get two of each. All your Claudes share that one setting.")
                            .font(.callout).fixedSize(horizontal: false, vertical: true)
                        Spacer()
                        Button("Open Notification Settings…") {
                            NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension?id=com.anthropic.claudefordesktop")!)
                        }
                    }
                }
            }
        }
        .formStyle(.grouped)
    }

    private func label(_ t: String, _ d: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(t)
            Text(d).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }
}
