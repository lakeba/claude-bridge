import Foundation

/// A health check of the whole setup: Claude itself, every profile, the bridge and updates.
/// Every check reads only; a check that can be repaired names a `Fix` the app knows how to run.
public enum Doctor {
    public enum Level: Int, Comparable, Sendable {
        case ok, info, warning, problem
        public static func < (a: Level, b: Level) -> Bool { a.rawValue < b.rawValue }
    }

    /// Repairs the app can run for the user, one click each.
    public enum Fix: Hashable, Sendable {
        case updateCopy(profile: String)
        case reapplyColor(profile: String)
        case trustVersions
        case turnBridgeOn
        case installClaude
        case installGH
        case revealLog
        case restartDesktop(profile: String)
        case cleanUp(profile: String)
    }

    public struct Check: Identifiable, Hashable, Sendable {
        public var id: String
        public var area: String
        public var level: Level
        public var title: String
        public var detail: String
        public var fix: Fix?
        public var fixLabel: String?
        public init(id: String, area: String, level: Level, title: String, detail: String = "", fix: Fix? = nil, fixLabel: String? = nil) {
            self.id = id; self.area = area; self.level = level; self.title = title
            self.detail = detail; self.fix = fix; self.fixLabel = fixLabel
        }
    }

    /// Everything the checks look at, gathered up front so they can be tested without a real Mac setup.
    public struct Facts: Sendable {
        public var claudeAppPath: String?
        public var claudeCLIPath: String?
        public var registryCorrupt = false
        public var profiles: [ClaudeProfile] = []
        public var statuses: [String: ProfileStatus] = [:]
        public var hasCustomIcon: [String: Bool] = [:]
        public var aliasesInRC: [String: Set<String>] = [:]
        public var bridgeEnabled = true
        public var bridgeStatus: BridgeStatus = .running
        public var untrustedVersions: [String] = []
        public var socketDirWritable = true
        public var socketDir = "/tmp/cc-socks"
        public var bridgeName = "Claude Bridge"
        /// Live sessions (not the bridge) whose name is the bridge's name.
        public var sessionsNamedLikeBridge: [String] = []
        public var usesSparkle = false
        public var ghPath: String?
        public var ghSignedIn = false
        /// For each profile whose Claude for Mac runs: the Claude Code folder its process was given (nil: none).
        public var runningConfigDirs: [String: String?] = [:]
        /// How many Code sessions each profile's Claude for Mac lists, and how many could be tidied away.
        public var sidebarCounts: [String: (listed: Int, removable: Int)] = [:]
        public init() {}
    }

    public static func run(_ f: Facts) -> [Check] {
        var out: [Check] = []

        // Claude itself
        if f.claudeAppPath == nil && f.claudeCLIPath == nil {
            out.append(.init(id: "claude", area: "Claude", level: .problem, title: "Claude isn't installed",
                             detail: "Neither Claude for Mac nor Claude Code was found.", fix: .installClaude, fixLabel: "Get Claude…"))
        } else {
            out.append(.init(id: "claude-app", area: "Claude", level: f.claudeAppPath == nil ? .info : .ok,
                             title: f.claudeAppPath == nil ? "Claude for Mac isn't installed" : "Claude for Mac is installed",
                             detail: f.claudeAppPath.map(ProfileManager.tildify) ?? "Desktop profiles need it; Claude Code profiles don't.",
                             fix: f.claudeAppPath == nil ? .installClaude : nil, fixLabel: f.claudeAppPath == nil ? "Get Claude…" : nil))
            out.append(.init(id: "claude-cli", area: "Claude", level: f.claudeCLIPath == nil ? .info : .ok,
                             title: f.claudeCLIPath == nil ? "Claude Code isn't installed" : "Claude Code is installed",
                             detail: f.claudeCLIPath.map(ProfileManager.tildify) ?? "The bridge connects Claude Code sessions; without it there is nothing to bridge."))
        }

        // Profiles
        if f.registryCorrupt {
            out.append(.init(id: "registry", area: "Profiles", level: .problem, title: "The profile list can't be read",
                             detail: "\(ProfileManager.tildify(ProfileRegistry.path)) isn't valid JSON. Claude Bridge won't change it until it's fixed."))
        }
        if let d = f.profiles.first(where: \.isDefault), let c = f.sidebarCounts[d.id], c.listed >= 50, c.removable >= 10 {
            out.append(.init(id: "default-tidy", area: "Profile · Default", level: .info, title: "\(c.listed) Code sessions in its sidebar",
                             detail: "\(c.removable) are empty, broken, old scheduled-task runs or unused for a month.",
                             fix: .cleanUp(profile: d.id), fixLabel: "Clean Up…"))
        }
        if let d = f.profiles.first(where: \.isDefault), let observed = f.runningConfigDirs[d.id], observed != nil {
            out.append(.init(id: "default-env", area: "Profile · Default", level: .problem, title: "The Default Claude runs Code sessions in another account",
                             detail: "It was started with \(ProfileManager.tildify(observed!)), so its new Code sessions go to that account. Restart it once nothing is running.",
                             fix: .restartDesktop(profile: d.id), fixLabel: "Restart"))
        }
        for p in f.profiles where !p.isDefault {
            let s = f.statuses[p.id] ?? ProfileStatus()
            let area = "Profile · \(p.displayName)"
            if let d = p.desktop {
                if !s.launcherExists {
                    out.append(.init(id: "\(p.id)-launcher", area: area, level: .problem, title: "Its Dock app is missing",
                                     detail: "\(ProfileManager.tildify(d.appPath)) doesn't exist. Remove the profile and create it again."))
                }
                if !FileManager.default.fileExists(atPath: d.dataDir) && s.launcherExists {
                    out.append(.init(id: "\(p.id)-data", area: area, level: .info, title: "Not opened yet",
                                     detail: "Its data folder is created the first time you open it."))
                } else if !s.desktopSignedIn {
                    out.append(.init(id: "\(p.id)-signin", area: area, level: .info, title: "Not signed in to Claude for Mac",
                                     detail: "Open it and sign in to the account this profile is for."))
                }
                switch s.copy {
                case .behind:
                    out.append(.init(id: "\(p.id)-copy", area: area, level: .warning, title: "Its copy of Claude is out of date",
                                     detail: s.desktopRunning ? "It's updated when you quit it." : "Your main Claude is newer.",
                                     fix: s.desktopRunning ? nil : .updateCopy(profile: p.id), fixLabel: "Update"))
                case .unknown:
                    out.append(.init(id: "\(p.id)-copy", area: area, level: .info, title: "Its copy of Claude has no version", detail: ""))
                default: break
                }
                if d.color != nil, s.launcherExists, f.hasCustomIcon[p.id] == false {
                    out.append(.init(id: "\(p.id)-color", area: area, level: .warning, title: "Its Dock colour is gone",
                                     detail: "An update replaced the app and dropped its tinted icon.",
                                     fix: .reapplyColor(profile: p.id), fixLabel: "Reapply"))
                }
                if let observed = f.runningConfigDirs[p.id], observed != expectedConfigDir(p) {
                    out.append(.init(id: "\(p.id)-env", area: area, level: .problem, title: "Its Claude runs Code sessions in the wrong account",
                                     detail: "It was started with \(observed.map(ProfileManager.tildify) ?? "no profile folder") instead of \(expectedConfigDir(p).map(ProfileManager.tildify) ?? "the default"), so new Code sessions go to another account. Restart it once nothing is running.",
                                     fix: .restartDesktop(profile: p.id), fixLabel: "Restart"))
                }
                if let c = f.sidebarCounts[p.id], c.listed >= 50, c.removable >= 10 {
                    out.append(.init(id: "\(p.id)-tidy", area: area, level: .info, title: "\(c.listed) Code sessions in its sidebar",
                                     detail: "\(c.removable) are empty, broken, old scheduled-task runs or unused for a month.",
                                     fix: .cleanUp(profile: p.id), fixLabel: "Clean Up…"))
                }
                if s.openOnWrongAccount {
                    out.append(.init(id: "\(p.id)-wrong", area: area, level: .warning, title: "Open on the wrong account",
                                     detail: "Its copy of Claude was started without its profile, so it's using the Default account."))
                }
                if !s.sharesAccountWith.isEmpty {
                    out.append(.init(id: "\(p.id)-shared", area: area, level: .warning, title: "Same account as \(s.sharesAccountWith.joined(separator: ", "))",
                                     detail: "Two profiles signed in to one account aren't kept apart. Sign one of them in to another account."))
                }
            }
            if let c = p.code {
                if !s.configDirExists {
                    out.append(.init(id: "\(p.id)-code", area: area, level: .info, title: "Claude Code not used yet",
                                     detail: "\(ProfileManager.tildify(c.configDir)) is created the first time you run \(c.aliasName)."))
                }
                if let names = f.aliasesInRC[c.rcPath], !names.contains(c.aliasName) {
                    out.append(.init(id: "\(p.id)-alias", area: area, level: .warning, title: "The \(c.aliasName) command is missing",
                                     detail: "It isn't in \(ProfileManager.tildify(c.rcPath)) any more. Remove the profile and create it again, or run claude-multiprofile."))
                }
            }
            if !out.contains(where: { $0.area == area }) {
                out.append(.init(id: "\(p.id)-ok", area: area, level: .ok, title: "Looks right",
                                 detail: ["both": "Claude for Mac and Claude Code", "desktop": "Claude for Mac", "code": "Claude Code"][p.type] ?? ""))
            }
        }

        // Bridge
        if !f.bridgeEnabled {
            out.append(.init(id: "bridge", area: "Bridge", level: .info, title: "The bridge is off",
                             detail: "Sessions in different accounts can't reach each other.", fix: .turnBridgeOn, fixLabel: "Turn On"))
        } else {
            switch f.bridgeStatus {
            case .running, .starting:
                out.append(.init(id: "bridge", area: "Bridge", level: .ok, title: "The bridge is running", detail: ""))
            case .waiting(let why):
                out.append(.init(id: "bridge", area: "Bridge", level: .info, title: "The bridge is waiting", detail: why))
            case .paused(let why):
                out.append(.init(id: "bridge", area: "Bridge", level: .warning, title: "The bridge is paused", detail: why,
                                 fix: f.untrustedVersions.isEmpty ? nil : .trustVersions,
                                 fixLabel: f.untrustedVersions.isEmpty ? nil : "Trust \(f.untrustedVersions.joined(separator: ", "))"))
            case .failed(let why):
                out.append(.init(id: "bridge", area: "Bridge", level: .problem, title: "The bridge stopped with an error", detail: why,
                                 fix: .revealLog, fixLabel: "Show Log"))
            case .disabled:
                out.append(.init(id: "bridge", area: "Bridge", level: .info, title: "The bridge is off", detail: "", fix: .turnBridgeOn, fixLabel: "Turn On"))
            }
            if !f.untrustedVersions.isEmpty, !isPaused(f.bridgeStatus) {
                out.append(.init(id: "versions", area: "Bridge", level: .info, title: "New Claude Code version: \(f.untrustedVersions.joined(separator: ", "))",
                                 detail: "Not checked yet with the bridge.", fix: .trustVersions, fixLabel: "Trust"))
            }
            if !f.sessionsNamedLikeBridge.isEmpty {
                out.append(.init(id: "name-clash", area: "Bridge", level: .warning,
                                 title: "A session is also called \"\(f.bridgeName)\"",
                                 detail: "In \(f.sessionsNamedLikeBridge.joined(separator: ", ")). Sessions can't tell it from the bridge when they send to \"\(f.bridgeName)\". Rename the session (/rename), or give the bridge another name in Settings → Bridge."))
            }
            if !f.socketDirWritable {
                out.append(.init(id: "sockets", area: "Bridge", level: .problem, title: "Can't write to \(f.socketDir)",
                                 detail: "Claude Code and the bridge talk through this folder."))
            }
        }

        // Updates
        if !f.usesSparkle {
            if f.ghPath == nil {
                out.append(.init(id: "gh", area: "Updates", level: .warning, title: "The GitHub CLI isn't installed",
                                 detail: "Claude Bridge downloads its updates with gh.", fix: .installGH, fixLabel: "Get gh…"))
            } else if !f.ghSignedIn {
                out.append(.init(id: "gh", area: "Updates", level: .warning, title: "gh isn't signed in",
                                 detail: "Run gh auth login in Terminal so updates can be downloaded."))
            } else {
                out.append(.init(id: "gh", area: "Updates", level: .ok, title: "Updates can be downloaded", detail: "Through gh."))
            }
        }
        return out
    }

    /// The folder a profile's Claude for Mac should hand to Claude Code (its launcher sets it).
    static func expectedConfigDir(_ p: ClaudeProfile) -> String? { p.isDefault ? nil : p.code?.configDir }

    /// The CLAUDE_CONFIG_DIR a running process was started with, read from `ps eww`.
    public static func configDir(ofPID pid: Int32) -> String?? {
        let out = ProfileManager.run("/bin/ps", ["eww", "-o", "command=", "-p", "\(pid)"]).output
        guard !out.isEmpty else { return .none }
        guard let r = out.range(of: " CLAUDE_CONFIG_DIR=") else { return .some(nil) }
        return .some(String(out[r.upperBound...].prefix { !$0.isWhitespace }))
    }

    static func isPaused(_ s: BridgeStatus) -> Bool { if case .paused = s { return true }; return false }

    /// Worst level found, for the menu's summary line.
    public static func worst(_ checks: [Check]) -> Level { checks.map(\.level).max() ?? .ok }

    /// Gathers the facts that don't come from the app's live state (files, gh, aliases).
    public static func gatherLocalFacts(into f: inout Facts) {
        f.claudeAppPath = ProfileManager.findClaudeApp()
        f.claudeCLIPath = ProfileManager.claudeCLI()
        f.registryCorrupt = ProfileRegistry.isCorrupt
        for p in f.profiles {
            if let d = p.desktop { f.hasCustomIcon[p.id] = ProfileColors.hasCustomIcon(d.appPath) }
            if let c = p.code, f.aliasesInRC[c.rcPath] == nil {
                f.aliasesInRC[c.rcPath] = Set(ShellAliases.managedLines(rcPath: c.rcPath).map(\.name))
            }
        }
        var isDir: ObjCBool = false
        f.socketDirWritable = !FileManager.default.fileExists(atPath: f.socketDir, isDirectory: &isDir)
            || (isDir.boolValue && FileManager.default.isWritableFile(atPath: f.socketDir))
        f.ghPath = Updates.ghPath()
        if let gh = f.ghPath { f.ghSignedIn = ProfileManager.run(gh, ["auth", "status"]).status == 0 }
    }

    /// A plain-text report, to paste into an issue.
    public static func report(_ checks: [Check], appVersion: String) -> String {
        let mark: [Level: String] = [.ok: "✓", .info: "·", .warning: "!", .problem: "✗"]
        var lines = ["Claude Bridge \(appVersion) · macOS \(ProcessInfo.processInfo.operatingSystemVersionString)", ""]
        var lastArea = ""
        for c in checks {
            if c.area != lastArea { lines.append(c.area); lastArea = c.area }
            lines.append("  \(mark[c.level] ?? "?") \(c.title)\(c.detail.isEmpty ? "" : " — \(c.detail)")")
        }
        return lines.joined(separator: "\n")
    }
}
