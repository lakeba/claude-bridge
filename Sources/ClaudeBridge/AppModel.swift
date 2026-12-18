import Foundation
import SwiftUI
import ServiceManagement
import UserNotifications
import AppKit
import BridgeCore

@MainActor
@Observable
final class AppModel {
    var config: BridgeConfig
    var snapshot = BridgeSnapshot()
    var profiles: [ClaudeProfile] = []
    var statuses: [String: ProfileStatus] = [:]
    var cliPath: String?
    var lastError: String?
    var lastNotes: [String] = []
    var launchAtLogin: Bool = SMAppService.mainApp.status == .enabled
    /// The tab the Settings window shows (set before opening it to jump to one).
    var settingsTab: SettingsTab = .general
    var instances: [DesktopInstance] = []
    var accounts: [String: AccountInfo] = [:]
    var photos: [String: NSImage] = [:]
    /// What of Claude is installed on this Mac (checked at launch and when the menu opens).
    var claudeAppInstalled = true
    var claudeCLIInstalled = true
    var claudeInstalled: Bool { claudeAppInstalled || claudeCLIInstalled }
    let updater = Updater()
    let relay = RelayService()
    /// Plugins of every profile and who follows whom (see PluginBoard.swift).
    let plugins = PluginBoard()
    @ObservationIgnored var sessionWatcher = SessionWatcher()
    @ObservationIgnored let notificationRouter = NotificationRouter()
    @ObservationIgnored private var watchTimer: Timer?
    let account = AccountService()
    /// Replies already seen in the Messages window.
    var readInboxCount = 0
    /// The last Doctor run (see DoctorView.swift).
    var doctorChecks: [Doctor.Check] = []
    var doctorRunning = false
    var doctorCheckedAt: Date?
    /// Claude Code usage per profile id (see UsageView.swift).
    var usage: [String: [UsageRecord]] = [:]
    var usageLoading = false
    /// Code sessions each profile's Claude for Mac lists, running or not (profile id → newest first).
    var sidebarSessions: [String: [SessionMover.AppSession]] = [:]
    /// Set before opening the Clean Up Sessions window, to preselect a profile.
    var cleanupProfile: String?
    /// Set before opening the Move Session window, to preselect a session.
    var moveRequest: MoveRequest?
    var usageUpdatedAt: Date?
    @ObservationIgnored let usageScanner = UsageScanner()
    @ObservationIgnored var lastUsageScan = Date.distantPast

    @ObservationIgnored private var service: BridgeService!
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var lastCopyCheck = Date.distantPast
    @ObservationIgnored private var notifiedInboxCount = 0

    init(startBridge: Bool = true) {
        config = ConfigStore.load()
        refreshProfiles(save: false)
        service = BridgeService(config: config) { [weak self] snap in
            Task { @MainActor in self?.receive(snap) }
        }
        relay.model = self
        plugins.model = self
        guard startBridge else { return }
        notificationRouter.model = self
        UNUserNotificationCenter.current().delegate = notificationRouter
        watchTimer = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.watchSessions() }
        }
        service.start()
        if relay.isConfigured && !relay.paired.isEmpty { relay.start() }
        updater.beforeInstall = { [weak self] in self?.shutdown() }
        updater.start()
        account.start()
        // React right away when an app starts, so a profile opened from the wrong Dock tile is
        // caught before it is used (the 10-second refresh is the fallback).
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didLaunchApplicationNotification,
                                                          object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(800))
                self?.refreshProfiles()
            }
        }
        // A first Doctor run once things have settled, so the menu can flag problems.
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(20))
            self?.runDoctor()
        }
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(5))
            self?.refreshUsage()
        }
        timer = Timer.scheduledTimer(withTimeInterval: 10, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.refreshProfiles()
                self?.plugins.followTick()
                if let self, Date().timeIntervalSince(self.lastUsageScan) > 300 { self.refreshUsage() }
            }
        }
        Task { [weak self] in
            let cli = await Task.detached { ProfileManager.multiprofileCLI() }.value
            self?.cliPath = cli
            let claude = await Task.detached { ProfileManager.claudeCLI() }.value
            self?.claudeCLIInstalled = claude != nil
        }
    }

    func shutdown() { service.shutdown() }

    private func receive(_ snap: BridgeSnapshot) {
        snapshot = snap
        // Versions the compatibility check trusted: keep them.
        let newlyTrusted = snap.autoTrusted.filter { !config.trustedVersions.contains($0) }
        if !newlyTrusted.isEmpty {
            config.trustedVersions += newlyTrusted
            try? ConfigStore.save(config)
        }
        if snap.inbox.count > notifiedInboxCount, let latest = snap.inbox.first {
            notify(title: "Reply from \(latest.from)", body: latest.text)
        }
        notifiedInboxCount = snap.inbox.count
    }

    var unreadReplies: Int { max(0, snapshot.inbox.count - readInboxCount) }
    func markInboxRead() { readInboxCount = snapshot.inbox.count }

    /// Fills the session list without starting the bridge (used by `--snapshot`).
    func previewScan() {
        snapshot.sessions = config.accounts.filter(\.enabled).flatMap { Registry.scan($0, excludingPID: getpid()) }
            .filter { $0.name != config.bridgeName || !Registry.isBridgeProcess($0.pid) }
        snapshot.status = .running
    }

    var logFileURL: URL { service.logFileURL }

    // MARK: - Profiles

    func refreshProfiles(save: Bool = true) {
        claudeAppInstalled = ProfileManager.findClaudeApp() != nil
        profiles = ProfileManager.allProfiles()
        let ps = ProfileManager.runningCommands()
        instances = DesktopInstances.find(in: ps, profiles: profiles)
        accounts = Dictionary(uniqueKeysWithValues: profiles.compactMap { p in AccountInfo.read(for: p).map { (p.id, $0) } })
        if photos.isEmpty { photos = ProfilePhotos.load(profiles.map(\.id)) }
        let shared = DesktopInstances.sharedAccounts(profiles)
        var st: [String: ProfileStatus] = [:]
        for p in profiles {
            var s = ProfileManager.status(of: p, processList: ps)
            let mine = instances.filter { $0.profileID == p.id }
            s.desktopPIDs = mine.map(\.pid)
            s.desktopRunning = !mine.isEmpty
            s.openOnWrongAccount = instances.contains { $0.wrongAccountCopyOf == p.id }
            s.sharesAccountWith = shared[p.id] ?? []
            s.copy = ProfileManager.copyState(p)
            st[p.id] = s
        }
        statuses = st
        fixWrongAccountCopies()
        applyPendingArchives()
        let listed = Dictionary(uniqueKeysWithValues: profiles.map { p in
            (p.id, SessionMover.appSessions(of: p).filter { s in
                p.code.map { SessionMover.historyFile(cliSessionId: s.cliSessionId, in: $0.configDir) != nil } ?? false
            })
        })
        if listed != sidebarSessions { sidebarSessions = listed }
        // Keep each profile's own copy of Claude current (not while it runs).
        if Date().timeIntervalSince(lastCopyCheck) > 600 {
            lastCopyCheck = Date()
            let snapshotProfiles = profiles
            Task.detached {
                let refreshed = ProfileManager.refreshStaleCopies(snapshotProfiles)
                if !refreshed.isEmpty { await MainActor.run { self.lastNotes = ["Updated Claude for: \(refreshed.joined(separator: ", "))."] } }
            }
        }
        let discovered = profiles.compactMap { p in p.sessionsDir.map { (sessionsDir: $0, label: p.isDefault ? "Default" : p.name) } }
        var c = config
        if c.merge(discovered: discovered) {
            config = c
            if save { persist() } else { try? ConfigStore.save(config) }
        }
    }

    func createProfile(_ req: NewProfileRequest) -> Bool {
        do {
            lastNotes = try ProfileManager.create(req)
            lastError = nil
            refreshProfiles()
            return true
        } catch {
            lastError = "\(error)"
            return false
        }
    }

    func removeProfile(_ p: ClaudeProfile, options: ProfileManager.RemoveOptions) {
        do {
            lastNotes = try ProfileManager.remove(p, options: options)
            lastError = nil
        } catch {
            lastError = "\(error)"
        }
        refreshProfiles()
    }

    /// Brings the profile's Claude window forward when it is open; opens it otherwise.
    func openDesktop(_ p: ClaudeProfile) {
        if let pid = statuses[p.id]?.desktopPIDs.first, let app = NSRunningApplication(processIdentifier: pid) {
            app.activate()
            return
        }
        attempt {
            if !p.isDefault, !ProfileManager.launcherUsesCLIHelper(p) { try ProfileManager.ensureCopy(p) }
            try ProfileManager.openDesktop(p)
        }
    }

    func setPhoto(_ image: NSImage, for p: ClaudeProfile) {
        do { photos[p.id] = try ProfilePhotos.save(image, for: p.id); lastError = nil }
        catch { lastError = error.localizedDescription }
    }

    func setPhoto(from url: URL, for p: ClaudeProfile) {
        guard let image = NSImage(contentsOf: url) else { lastError = "\(url.lastPathComponent) is not an image."; return }
        setPhoto(image, for: p)
    }

    func removePhoto(for p: ClaudeProfile) {
        ProfilePhotos.remove(p.id)
        photos[p.id] = nil
    }

    func setColor(_ color: String?, for p: ClaudeProfile) {
        do {
            try ProfileManager.setColor(color, for: p)
            lastError = nil
            lastNotes = statuses[p.id]?.desktopRunning == true
                ? ["Colour set. Quit and reopen Claude \(p.displayName) to see it in the Dock."] : ["Colour set."]
        } catch { lastError = "\(error)" }
        refreshProfiles()
    }

    // MARK: - Wrong-account copies

    /// Quit and reopen, through its launcher, a profile's copy of Claude that started without its
    /// profile (from the running window's Dock tile, Spotlight or a self-relaunch), so it opens on
    /// the right account. Only within a minute of its start, so a window in use is never closed.
    var autoFixWrongAccount: Bool = UserDefaults.standard.object(forKey: "autoFixWrongAccount") as? Bool ?? true {
        didSet { UserDefaults.standard.set(autoFixWrongAccount, forKey: "autoFixWrongAccount") }
    }
    @ObservationIgnored private var fixing: Set<Int32> = []

    private func fixWrongAccountCopies() {
        guard autoFixWrongAccount else { return }
        for inst in instances where inst.wrongAccountCopyOf != nil && !fixing.contains(inst.pid) {
            guard let p = profiles.first(where: { $0.id == inst.wrongAccountCopyOf }),
                  let app = NSRunningApplication(processIdentifier: inst.pid),
                  let launched = app.launchDate, Date().timeIntervalSince(launched) < 60 else { continue }
            fixing.insert(inst.pid)
            lastNotes = ["Claude \(p.displayName) was opened without its profile. Reopening it on the right account…"]
            app.terminate()   // a normal quit, as ⌘Q
            Task { @MainActor in
                for _ in 0..<40 where !app.isTerminated { try? await Task.sleep(for: .milliseconds(250)) }
                self.fixing.remove(inst.pid)
                guard app.isTerminated else {
                    self.lastError = "Claude \(p.displayName) is open on the Default account and did not quit. Quit it, then open the profile from Claude Bridge."
                    return
                }
                do { try ProfileManager.openDesktop(p) } catch { self.lastError = "\(error)" }
                self.lastNotes = ["Reopened Claude \(p.displayName) on its own account."]
                self.refreshProfiles()
            }
        }
    }

    func adoptCopy(_ p: ClaudeProfile) {
        do { lastNotes = try ProfileManager.adoptCopy(p); lastError = nil } catch { lastError = "\(error)" }
        refreshProfiles()
    }

    /// Problems worth showing in the menu.
    var warnings: [String] {
        var out: [String] = []
        for p in profiles {
            guard let s = statuses[p.id] else { continue }
            if s.openOnWrongAccount {
                out.append("\(p.displayName)'s copy of Claude is open without its profile, so it is on the Default account. Quit it and open the profile from here.")
            }
            if !s.sharesAccountWith.isEmpty, let other = profiles.first(where: { $0.id == s.sharesAccountWith[0] }),
               p.id < other.id {
                out.append("\(p.displayName) and \(other.displayName) are signed in to the same Claude account. Sign out of one and sign in again with nothing else open.")
            }
        }
        return out
    }

    func profile(for instance: DesktopInstance) -> ClaudeProfile? {
        profiles.first { $0.id == (instance.profileID ?? instance.wrongAccountCopyOf) }
    }
    func openTerminal(_ p: ClaudeProfile) { attempt { try ProfileManager.openTerminal(p) } }
    func runCLI(_ args: [String]) { attempt { try ProfileManager.runCLIInTerminal(args) } }

    private func attempt(_ f: () throws -> Void) {
        do { try f(); lastError = nil } catch { lastError = "\(error)" }
    }

    // MARK: - Bridge

    func label(for accountID: String) -> String { config.account(accountID)?.label ?? "?" }

    /// Allowed sessions first, then the rest, each alphabetically.
    func sessions(in account: AccountConfig) -> [SessionRecord] {
        // Scheduled-task runs are left out: each run is a session of its own and they can't move.
        let scheduled = Set(sidebarSessions.values.joined().filter(\.isScheduledRun).map(\.cliSessionId))
        let list = snapshot.sessions.filter { $0.accountID == account.id && !scheduled.contains($0.sessionId ?? "") }
        return list.filter { isAllowed($0) } + list.filter { !isAllowed($0) }
    }

    func isAllowed(_ s: SessionRecord) -> Bool {
        config.account(s.accountID)?.allowedSessions.contains(s.name) ?? false
    }

    func setAllowed(_ s: SessionRecord, _ allowed: Bool) {
        guard let a = config.account(s.accountID) else { return }
        setAllowed(name: s.name, in: a, allowed)
    }

    /// Allow lists hold names, so a session that isn't running yet can be allowed too.
    func setAllowed(name: String, in a: AccountConfig, _ allowed: Bool) {
        guard let i = config.accounts.firstIndex(where: { $0.id == a.id }) else { return }
        var list = config.accounts[i].allowedSessions.filter { $0 != name }
        if allowed { list.append(name) }
        config.accounts[i].allowedSessions = list.sorted()
        persist()
    }

    func setEnabled(_ on: Bool) { config.enabled = on; persist() }

    // MARK: - Messages

    func send(to session: SessionRecord, text: String, done: @escaping @MainActor (String?) -> Void) {
        requestNotificationPermission()
        service.sendFromUser(to: session, text: text) { error in
            Task { @MainActor in done(error) }
        }
    }

    private func requestNotificationPermission() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    func notify(title: String, body: String) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = String(body.prefix(300))
        content.sound = .default
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
    }

    func trustCurrentVersions() {
        for v in snapshot.untrustedVersions where !v.hasPrefix("peer protocol") && !config.trustedVersions.contains(v) {
            config.trustedVersions.append(v)
        }
        persist()
    }

    func persist() {
        do { try ConfigStore.save(config) } catch { lastError = "Could not save settings: \(error.localizedDescription)" }
        service.update(config: config)
    }



    // MARK: - First launch

    /// True until the welcome window has been shown once on this Mac.
    var shouldShowWelcome: Bool {
        Snapshot.folder == nil && !UserDefaults.standard.bool(forKey: "welcomeShown")
    }

    /// Records that the welcome was shown, and turns on Open at Login the first time (the
    /// welcome window has the switch to turn it off).
    func welcomeShown() {
        UserDefaults.standard.set(true, forKey: "welcomeShown")
        if SMAppService.mainApp.status != .enabled, Bundle.main.bundleURL.path.hasPrefix("/Applications") {
            setLaunchAtLogin(true)
        }
    }

    // MARK: - Login item

    func setLaunchAtLogin(_ on: Bool) {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch {
            lastError = "Launch at login: \(error.localizedDescription)"
        }
        launchAtLogin = SMAppService.mainApp.status == .enabled
    }

    // MARK: - Menu bar icon

    var statusSymbol: String {
        switch snapshot.status {
        case .running: return "point.3.connected.trianglepath.dotted"
        case .paused, .failed: return "exclamationmark.triangle"
        default: return "point.3.filled.connected.trianglepath.dotted"
        }
    }
}

struct MoveRequest: Equatable {
    var from: String
    var session: String?
}

extension AppModel {
    func profile(forAccount a: AccountConfig) -> ClaudeProfile? { profiles.first { $0.sessionsDir == a.id } }

    /// Sessions in that account's Claude for Mac sidebar that aren't running now.
    func idleSidebarSessions(in a: AccountConfig) -> [SessionMover.AppSession] {
        guard let p = profile(forAccount: a) else { return [] }
        let running = Set(sessions(in: a).compactMap(\.sessionId))
        return (sidebarSessions[p.id] ?? []).filter { !running.contains($0.cliSessionId) && !$0.isScheduledRun }
    }

    /// Opens a session in its profile's Claude for Mac (starting that Claude if needed).
    func openInClaude(_ s: SessionMover.AppSession, account a: AccountConfig) {
        guard let p = profile(forAccount: a) else { return }
        if let app = instances.first(where: { $0.profileID == p.id })?.appPath {
            SessionMover.addToRunningApp(at: app, cliSessionId: s.cliSessionId)
            NSRunningApplication.runningApplications(withBundleIdentifier: "com.anthropic.claudefordesktop")
                .first { $0.bundleURL?.path == app }?.activate()
        } else {
            openDesktop(p)
            Task { [weak self] in
                for _ in 0..<30 {
                    try? await Task.sleep(for: .seconds(1))
                    self?.refreshProfiles()
                    if let app = self?.instances.first(where: { $0.profileID == p.id })?.appPath {
                        try? await Task.sleep(for: .seconds(3))
                        SessionMover.addToRunningApp(at: app, cliSessionId: s.cliSessionId)
                        return
                    }
                }
            }
        }
    }
}
