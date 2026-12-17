import Foundation
import SwiftUI
import ServiceManagement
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

    @ObservationIgnored private var service: BridgeService!
    @ObservationIgnored private var timer: Timer?

    init(startBridge: Bool = true) {
        config = ConfigStore.load()
        refreshProfiles(save: false)
        service = BridgeService(config: config) { [weak self] snap in
            Task { @MainActor in self?.snapshot = snap }
        }
        guard startBridge else { return }
        service.start()
        timer = Timer.scheduledTimer(withTimeInterval: 10, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refreshProfiles() }
        }
        Task { [weak self] in
            let cli = await Task.detached { ProfileManager.multiprofileCLI() }.value
            self?.cliPath = cli
        }
    }

    func shutdown() { service.shutdown() }

    /// Fills the session list without starting the bridge (used by `--snapshot`).
    func previewScan() {
        snapshot.sessions = config.accounts.filter(\.enabled).flatMap { Registry.scan($0, excludingPID: getpid()) }
            .filter { $0.name != config.bridgeName }
        snapshot.status = .running
    }

    var logFileURL: URL { service.logFileURL }

    // MARK: - Profiles

    func refreshProfiles(save: Bool = true) {
        profiles = ProfileManager.allProfiles()
        let ps = ProfileManager.runningCommands()
        statuses = Dictionary(uniqueKeysWithValues: profiles.map { ($0.id, ProfileManager.status(of: $0, processList: ps)) })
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

    func openDesktop(_ p: ClaudeProfile) { attempt { try ProfileManager.openDesktop(p) } }
    func openTerminal(_ p: ClaudeProfile) { attempt { try ProfileManager.openTerminal(p) } }
    func runCLI(_ args: [String]) { attempt { try ProfileManager.runCLIInTerminal(args) } }

    private func attempt(_ f: () throws -> Void) {
        do { try f(); lastError = nil } catch { lastError = "\(error)" }
    }

    // MARK: - Bridge

    func label(for accountID: String) -> String { config.account(accountID)?.label ?? "?" }

    /// Allowed sessions first, then the rest, each alphabetically.
    func sessions(in account: AccountConfig) -> [SessionRecord] {
        let list = snapshot.sessions.filter { $0.accountID == account.id }
        return list.filter { isAllowed($0) } + list.filter { !isAllowed($0) }
    }

    func isAllowed(_ s: SessionRecord) -> Bool {
        config.account(s.accountID)?.allowedSessions.contains(s.name) ?? false
    }

    func setAllowed(_ s: SessionRecord, _ allowed: Bool) {
        guard let i = config.accounts.firstIndex(where: { $0.id == s.accountID }) else { return }
        var list = config.accounts[i].allowedSessions.filter { $0 != s.name }
        if allowed { list.append(s.name) }
        config.accounts[i].allowedSessions = list.sorted()
        persist()
    }

    func setEnabled(_ on: Bool) { config.enabled = on; persist() }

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
