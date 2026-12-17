import Foundation
import AppKit
import BridgeCore

@MainActor
@Observable
final class Updater {
    enum State: Equatable {
        case idle, checking, upToDate, available(Updates.Release), downloading, failed(String)
    }

    var state: State = .idle
    var lastCheck: Date?
    var autoCheck: Bool { didSet { UserDefaults.standard.set(autoCheck, forKey: "autoCheckUpdates") } }
    var autoInstall: Bool { didSet { UserDefaults.standard.set(autoInstall, forKey: "autoInstallUpdates") } }

    /// `--pretend-version 0.0.1` makes this build act as an older one (to test updating).
    let currentVersion: String = {
        let args = CommandLine.arguments
        if let i = args.firstIndex(of: "--pretend-version"), i + 1 < args.count { return args[i + 1] }
        return Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.0.0"
    }()

    @ObservationIgnored private var timer: Timer?
    /// Called before the app quits to install, so the bridge leaves the registries clean.
    @ObservationIgnored var beforeInstall: () -> Void = {}

    init() {
        autoCheck = UserDefaults.standard.object(forKey: "autoCheckUpdates") as? Bool ?? true
        autoInstall = UserDefaults.standard.object(forKey: "autoInstallUpdates") as? Bool ?? false
    }

    func start() {
        guard Bundle.main.bundleURL.pathExtension == "app" else { return }   // not from `swift run`
        Task { try? await Task.sleep(for: .seconds(20)); if autoCheck { check(userInitiated: false) } }
        timer = Timer.scheduledTimer(withTimeInterval: 6 * 3600, repeats: true) { [weak self] _ in
            Task { @MainActor in if self?.autoCheck == true { self?.check(userInitiated: false) } }
        }
        if CommandLine.arguments.contains("--update-now") { check(userInitiated: true, installIfFound: true) }
    }

    func check(userInitiated: Bool, installIfFound: Bool = false) {
        if case .checking = state { return }
        if case .downloading = state { return }
        state = .checking
        let current = currentVersion
        Task.detached {
            let result = Result { try Updates.latest() }
            await MainActor.run {
                self.lastCheck = Date()
                switch result {
                case .failure(let e):
                    self.state = userInitiated ? .failed("\(e)") : .idle
                case .success(let release):
                    if Updates.isNewer(release.version, than: current) {
                        self.state = .available(release)
                        if installIfFound || self.autoInstall { self.install(release) }
                    } else {
                        self.state = .upToDate
                    }
                }
            }
        }
    }

    func install(_ release: Updates.Release) {
        state = .downloading
        let current = Bundle.main.bundleURL
        Task.detached {
            let result = Result { try Updates.download(release, publicKey: ReleaseKey.publicKey) }
            await MainActor.run {
                switch result {
                case .failure(let e):
                    self.state = .failed("\(e)")
                case .success(let app):
                    do {
                        try Updates.installAndRelaunch(app, replacing: current, waitingFor: getpid())
                        self.beforeInstall()
                        NSApp.terminate(nil)
                    } catch {
                        self.state = .failed("\(error)")
                    }
                }
            }
        }
    }
}
