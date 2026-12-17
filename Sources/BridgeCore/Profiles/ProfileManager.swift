import Foundation

/// What the user picked in the New Profile sheet.
public struct NewProfileRequest: Sendable {
    public var name: String
    public var desktop: Bool
    public var code: Bool
    /// Copy settings, CLAUDE.md, skills, commands, agents, hooks, plugins and MCP servers from `~/.claude`.
    public var seedCodeSetup: Bool
    /// Copy the default Desktop profile's MCP connectors (their settings may carry credentials).
    public var copyDesktopConnectors: Bool
    /// Give the profile its own GitHub CLI login (`GH_CONFIG_DIR`).
    public var isolateGitHub: Bool
    /// Give the Desktop profile its own copy of Claude.app (focus instead of a new window on click).
    public var ownCopy: Bool
    /// Dock colour (one of ProfileColors.hues), or nil for the standard icon. Needs `ownCopy`.
    public var color: String? = nil

    public init(name: String, desktop: Bool = true, code: Bool = true, seedCodeSetup: Bool = true,
                copyDesktopConnectors: Bool = false, isolateGitHub: Bool = false, ownCopy: Bool = true) {
        self.name = name; self.desktop = desktop; self.code = code; self.seedCodeSetup = seedCodeSetup
        self.copyDesktopConnectors = copyDesktopConnectors; self.isolateGitHub = isolateGitHub; self.ownCopy = ownCopy
    }
}

/// The paths a new profile will get, shown before anything is created.
public struct ProfilePlan: Sendable {
    public var dataDir: String?
    public var launcherPath: String?
    public var configDir: String?
    public var aliasName: String?
    public var rcPath: String?
    public var ghConfigDir: String?
}

public struct ProfileStatus: Sendable, Equatable {
    public var desktopRunning = false
    public var desktopSignedIn = false
    public var launcherExists = false
    public var configDirExists = false
    public var desktopPIDs: [Int32] = []
    /// The profile's own copy is running without its profile, so on the default account.
    public var openOnWrongAccount = false
    /// Other profiles signed in to the same Claude account.
    public var sharesAccountWith: [String] = []
    public var copy: ProfileManager.CopyState = .missing
    public init() {}
}

public enum ProfileError: Error, CustomStringConvertible {
    case invalidName(String), noClaudeApp, inUse(String), failed(String)
    public var description: String {
        switch self {
        case .invalidName(let s): return s
        case .noClaudeApp: return "Claude.app was not found in /Applications or ~/Applications."
        case .inUse(let s): return "\(s) is open. Quit it first."
        case .failed(let s): return s
        }
    }
}

public enum ProfileManager {
    static var home: String { FileManager.default.homeDirectoryForCurrentUser.path }
    static let fm = FileManager.default

    public static func findClaudeApp() -> String? {
        ["/Applications/Claude.app", "\(home)/Applications/Claude.app"].first { fm.fileExists(atPath: $0) }
    }

    /// The `claude` command as a login shell finds it (apps started from the Dock lack the shell's PATH).
    public static func claudeCLI() -> String? {
        for p in ["\(home)/.local/bin/claude", "/opt/homebrew/bin/claude", "/usr/local/bin/claude"]
            where fm.isExecutableFile(atPath: p) { return p }
        let r = run("/bin/zsh", ["-lc", "command -v claude"])
        let path = r.output.trimmingCharacters(in: .whitespacesAndNewlines)
        return r.status == 0 && path.hasPrefix("/") ? path : nil
    }

    /// Every profile, the default install first.
    public static func allProfiles() -> [ClaudeProfile] {
        [ClaudeProfile.defaultProfile] + ProfileRegistry.load()
    }

    // MARK: - Status

    public static func status(of p: ClaudeProfile, processList: String = runningCommands()) -> ProfileStatus {
        var s = ProfileStatus()
        if let d = p.desktop {
            s.launcherExists = fm.fileExists(atPath: d.appPath)
            if p.isDefault {
                s.desktopRunning = processList.split(separator: "\n").contains {
                    $0.contains("/Claude.app/Contents/MacOS/Claude") && !$0.contains("--user-data-dir=") && !$0.contains("--type=")
                }
            } else {
                s.desktopRunning = dataDirInUse(d.dataDir, processList: processList)
            }
            let cfg = (d.dataDir as NSString).appendingPathComponent("config.json")
            if let data = fm.contents(atPath: cfg),
               let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let id = obj["lastKnownAccountUuid"] as? String, !id.isEmpty {
                s.desktopSignedIn = true
            }
        }
        if let c = p.code { s.configDirExists = fm.fileExists(atPath: c.configDir) }
        return s
    }

    public static func runningCommands() -> String {
        run("/bin/ps", ["-axww", "-o", "pid=,command="]).output
    }

    static func dataDirInUse(_ dataDir: String, processList: String) -> Bool {
        let flag = " --user-data-dir=\(dataDir)"
        return processList.split(separator: "\n").contains { line in
            guard let r = line.range(of: flag) else { return false }
            return r.upperBound == line.endIndex || line[r.upperBound] == " "
        }
    }

    // MARK: - Opening

    /// Opens the profile's Claude Desktop through its launcher, so the CLI's launch helper
    /// (copy refresh, wrong-account check) runs exactly as when clicking it in the Dock.
    public static func openDesktop(_ p: ClaudeProfile) throws {
        guard let d = p.desktop else { return }
        let target = p.isDefault ? d.claudeAppPath : d.appPath
        let r = run("/usr/bin/open", [target])
        if r.status != 0 { throw ProfileError.failed("Could not open \(target): \(r.output)") }
    }

    /// Opens a Terminal window running Claude Code in this profile.
    public static func openTerminal(_ p: ClaudeProfile, resume sessionID: String? = nil, in folder: String? = nil) throws {
        guard let c = p.code else { return }
        let dir = fm.temporaryDirectory.appendingPathComponent("ClaudeBridge", isDirectory: true)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let file = dir.appendingPathComponent("claude-\(p.isDefault ? "default" : p.name).command")
        var script = "#!/bin/zsh -li\n"
        if !p.isDefault { script += "export CLAUDE_CONFIG_DIR=\(shellQuote(c.configDir))\n" }
        if let gh = c.ghConfigDir { script += "export GH_CONFIG_DIR=\(shellQuote(gh))\n" }
        script += "cd \(folder.map(shellQuote) ?? "~")\nclear\n"
        // Name the window after the profile, and keep Claude Code from replacing that title.
        let title = (["Claude", p.displayName] + (folder.map { [($0 as NSString).lastPathComponent] } ?? [])).joined(separator: " · ")
        script += "printf '\\033]0;%s\\007' \(shellQuote(title))\nexport CLAUDE_CODE_DISABLE_TERMINAL_TITLE=1\n"
        script += sessionID.map { "claude --resume \(shellQuote($0))\n" } ?? "claude\n"
        try script.write(to: file, atomically: true, encoding: .utf8)
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: file.path)
        _ = run("/usr/bin/open", ["-a", "Terminal", file.path])
    }

    // MARK: - Plan and create

    public static func plan(_ req: NewProfileRequest) -> ProfilePlan {
        let name = ProfileNaming.sanitize(req.name)
        let title = ProfileNaming.titleCase(name.isEmpty ? "name" : name)
        var plan = ProfilePlan()
        if req.desktop {
            plan.dataDir = "\(home)/Library/Application Support/Claude-\(title)"
            plan.launcherPath = "\(home)/Applications/Claude \(title).app"
        }
        if req.code {
            let configDir = "\(home)/.claude-\(name.isEmpty ? "name" : name)"
            plan.configDir = configDir
            plan.aliasName = "claude-\(name.isEmpty ? "name" : name)"
            plan.rcPath = ShellAliases.rcPath(for: ShellAliases.detectShell())
            if req.isolateGitHub { plan.ghConfigDir = (configDir as NSString).appendingPathComponent("gh") }
        }
        return plan
    }

    /// Creates the profile and records it in the shared registry. Returns notes for the user.
    @discardableResult
    public static func create(_ req: NewProfileRequest) throws -> [String] {
        let existing = ProfileRegistry.load()
        if let problem = ProfileNaming.validate(req.name, existing: existing) { throw ProfileError.invalidName(problem) }
        guard req.desktop || req.code else { throw ProfileError.invalidName("Choose Claude Desktop, Claude Code or both.") }
        if ProfileRegistry.isCorrupt { throw RegistryError.corrupt(ProfileRegistry.path) }
        let name = ProfileNaming.sanitize(req.name)
        let plan = plan(req)
        var notes: [String] = []
        var profile = ClaudeProfile(name: name, createdAt: ISO8601DateFormatter.withFractional.string(from: Date()))

        for dir in [plan.dataDir, plan.configDir].compactMap({ $0 }) where fm.fileExists(atPath: dir) {
            throw ProfileError.invalidName("\(tildify(dir)) already exists and is not a registered profile. Pick another name.")
        }

        // Claude Code half first: the Desktop launcher points Desktop-spawned sessions at it.
        if req.code, let configDir = plan.configDir, let aliasName = plan.aliasName, let rcPath = plan.rcPath {
            if req.seedCodeSetup && fm.fileExists(atPath: "\(home)/.claude") {
                let carried = try seedConfigDir(from: "\(home)/.claude", to: configDir)
                notes.append(carried.isEmpty ? "Code folder created; there was no setup to carry over."
                                             : "Code setup copied: \(carried.joined(separator: ", ")).")
            } else {
                try fm.createDirectory(atPath: configDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
                notes.append("Code folder created (empty).")
            }
            if let gh = plan.ghConfigDir { try fm.createDirectory(atPath: gh, withIntermediateDirectories: true) }
            let shell = ShellAliases.detectShell()
            try ShellAliases.add(aliasName: aliasName, configDir: configDir, ghConfigDir: plan.ghConfigDir, shell: shell, rcPath: rcPath)
            notes.append("Command \(aliasName) added to \(tildify(rcPath)). Open a new terminal to use it.")
            profile.code = .init(configDir: configDir, aliasName: aliasName, shell: shell, rcPath: rcPath, ghConfigDir: plan.ghConfigDir)
        }

        if req.desktop, let dataDir = plan.dataDir, let launcher = plan.launcherPath {
            guard let claudeApp = findClaudeApp() else { throw ProfileError.noClaudeApp }
            try fm.createDirectory(atPath: dataDir, withIntermediateDirectories: true)
            if req.copyDesktopConnectors {
                let n = seedDesktopConnectors(into: dataDir)
                if n > 0 { notes.append("\(n) Desktop MCP connector(s) copied from the default profile.") }
            }
            profile.desktop = .init(dataDir: dataDir, appPath: launcher, claudeAppPath: claudeApp, color: nil)
            var target = claudeApp
            if req.ownCopy {
                do {
                    try ensureCopy(profile, force: true)
                    target = clonePath(for: name)
                    if blockUpdates(dataDir: dataDir) == .created {
                        notes.append("Own copy of Claude created; Claude Bridge refreshes it when Claude updates.")
                    }
                } catch {
                    notes.append("Could not make the profile's own copy of Claude (\(error)); it uses the shared Claude.app.")
                }
            }
            try compileLauncher(name: name, dataDir: dataDir, appPath: launcher, claudeAppPath: target,
                                codeConfigDir: profile.code?.configDir, ghConfigDir: profile.code?.ghConfigDir,
                                dedicatedCopy: target != claudeApp)
            if let color = req.color, target != claudeApp {
                do {
                    try ProfileColors.apply(color, to: profile)
                    profile.desktop?.color = color
                    notes.append("Dock colour: \(color).")
                } catch {
                    notes.append("Could not apply the colour: \(error)")
                }
            }
            notes.append("Launcher created: \(tildify(launcher)). Drag it to the Dock if you like.")
        }

        try ProfileRegistry.add(profile)
        notes += ReadProtection.resync(ProfileRegistry.load())
        return notes
    }

    // MARK: - Remove

    public struct RemoveOptions: Sendable {
        public var trashDesktopData = false
        public var trashCodeConfig = false
        public init(trashDesktopData: Bool = false, trashCodeConfig: Bool = false) {
            self.trashDesktopData = trashDesktopData; self.trashCodeConfig = trashCodeConfig
        }
    }

    /// Removes the launcher, the alias and the registry entry. Data folders go to the Trash
    /// only when asked, so a removal can be undone from Finder.
    @discardableResult
    public static func remove(_ p: ClaudeProfile, options: RemoveOptions) throws -> [String] {
        guard !p.isDefault else { return [] }
        if let d = p.desktop, dataDirInUse(d.dataDir, processList: runningCommands()) {
            throw ProfileError.inUse("Claude \(p.displayName)")
        }
        var notes: [String] = []
        if let d = p.desktop {
            if fm.fileExists(atPath: d.appPath) {
                try fm.trashItem(at: URL(fileURLWithPath: d.appPath), resultingItemURL: nil)
                notes.append("Launcher moved to the Trash.")
            }
            // The CLI keeps a per-profile copy of Claude.app here; it holds no user data.
            let clone = clonePath(for: p.name)
            if fm.fileExists(atPath: clone) { try? fm.removeItem(atPath: clone) }
            if options.trashDesktopData, fm.fileExists(atPath: d.dataDir) {
                try fm.trashItem(at: URL(fileURLWithPath: d.dataDir), resultingItemURL: nil)
                notes.append("Desktop data folder moved to the Trash.")
            }
        }
        if let c = p.code {
            try ShellAliases.remove(aliasName: c.aliasName, rcPath: c.rcPath.isEmpty ? ShellAliases.rcPath(for: c.shell) : c.rcPath)
            notes.append("Command \(c.aliasName) removed.")
            if options.trashCodeConfig, fm.fileExists(atPath: c.configDir) {
                try fm.trashItem(at: URL(fileURLWithPath: c.configDir), resultingItemURL: nil)
                notes.append("Code folder moved to the Trash. Its Keychain sign-in stays: run /logout first next time.")
            } else {
                ReadProtection.strip(p)
            }
        }
        try ProfileRegistry.remove(p.name)
        notes += ReadProtection.resync(ProfileRegistry.load())
        return notes
    }

    // MARK: - Launcher

    static func shellQuote(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }
    static func appleScriptString(_ s: String) -> String {
        "\"" + s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }

    /// The same one-line AppleScript claude-multiprofile compiles for a launcher on the shared Claude.app.
    /// With a dedicated copy, `-n` is dropped: nothing else runs from that path, so `open -a`
    /// focuses the profile's window when it is open instead of starting another one.
    public static func launcherScript(dataDir: String, claudeAppPath: String, codeConfigDir: String?, ghConfigDir: String?,
                                      dedicatedCopy: Bool = false) -> String {
        var line = "open \(dedicatedCopy ? "" : "-n ")-a \(shellQuote(claudeAppPath)) "
        if let c = codeConfigDir { line += "--env \(shellQuote("CLAUDE_CONFIG_DIR=\(c)")) " }
        if let g = ghConfigDir { line += "--env \(shellQuote("GH_CONFIG_DIR=\(g)")) " }
        line += "--args --user-data-dir=\(shellQuote(dataDir)) > /dev/null 2>&1 &"
        return "do shell script \(appleScriptString(line))"
    }

    public static func bundleID(for name: String) -> String {
        var safe = name.lowercased().replacingOccurrences(of: "[^a-z0-9-]+", with: "-", options: .regularExpression)
        safe = safe.trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        return "com.claude-multiprofile.\(safe.isEmpty ? "profile" : safe)"
    }

    static func compileLauncher(name: String, dataDir: String, appPath: String, claudeAppPath: String,
                                codeConfigDir: String?, ghConfigDir: String?, dedicatedCopy: Bool = false) throws {
        let tmp = fm.temporaryDirectory.appendingPathComponent("cb-\(UUID().uuidString)")
        try fm.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tmp) }
        let scriptURL = tmp.appendingPathComponent("launcher.applescript")
        try launcherScript(dataDir: dataDir, claudeAppPath: claudeAppPath, codeConfigDir: codeConfigDir,
                           ghConfigDir: ghConfigDir, dedicatedCopy: dedicatedCopy).write(to: scriptURL, atomically: true, encoding: .utf8)
        let staged = tmp.appendingPathComponent((appPath as NSString).lastPathComponent).path
        let r = run("/usr/bin/osacompile", ["-o", staged, scriptURL.path])
        guard r.status == 0 else { throw ProfileError.failed("osacompile failed: \(r.output)") }
        // An existing launcher only gets its script swapped, so the bundle (and a Dock pin) stays.
        let scriptRel = "Contents/Resources/Scripts/main.scpt"
        if fm.fileExists(atPath: "\(appPath)/\(scriptRel)") {
            try fm.removeItem(atPath: "\(appPath)/\(scriptRel)")
            try fm.copyItem(atPath: "\(staged)/\(scriptRel)", toPath: "\(appPath)/\(scriptRel)")
            _ = run("/usr/bin/touch", [appPath])
            return
        }
        try fm.createDirectory(atPath: (appPath as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        if fm.fileExists(atPath: appPath) { try fm.removeItem(atPath: appPath) }
        try fm.moveItem(atPath: staged, toPath: appPath)

        let plist = "\(appPath)/Contents/Info.plist"
        if run("/usr/libexec/PlistBuddy", ["-c", "Set :CFBundleIdentifier \(bundleID(for: name))", plist]).status != 0 {
            _ = run("/usr/libexec/PlistBuddy", ["-c", "Add :CFBundleIdentifier string \(bundleID(for: name))", plist])
        }
        // Make applet.icns the only icon source (osacompile's asset catalog would shadow it).
        _ = run("/usr/libexec/PlistBuddy", ["-c", "Delete :CFBundleIconName", plist])
        try? fm.removeItem(atPath: "\(appPath)/Contents/Resources/Assets.car")
        // Claude's icon on the launcher.
        let res = "\(claudeAppPath)/Contents/Resources"
        if let icns = (try? fm.contentsOfDirectory(atPath: res))?.first(where: { $0.lowercased().hasSuffix(".icns") }) {
            let target = "\(appPath)/Contents/Resources/applet.icns"
            try? fm.removeItem(atPath: target)
            try? fm.copyItem(atPath: "\(res)/\(icns)", toPath: target)
        }
        _ = run("/usr/bin/xattr", ["-dr", "com.apple.quarantine", appPath])
        _ = run("/usr/bin/touch", [appPath])
        _ = run("/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister", ["-f", appPath])
    }

    // MARK: - Seeding

    static let seedItems = ["settings.json", "CLAUDE.md", "keybindings.json", "skills", "commands", "agents", "hooks", "output-styles"]
    static let seedPluginItems = ["installed_plugins.json", "known_marketplaces.json", "config.json", "blocklist.json",
                                  "cache", "marketplaces", "repos"]

    /// Copies setup (never conversations, history, sessions or sign-in) from an allowlist, like claude-multiprofile.
    static func seedConfigDir(from: String, to: String) throws -> [String] {
        try fm.createDirectory(atPath: to, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        var carried: [String] = []
        for item in seedItems {
            let src = "\(from)/\(item)"
            guard fm.fileExists(atPath: src) else { continue }
            if item == "settings.json" {
                try fm.copyItem(atPath: (src as NSString).resolvingSymlinksInPath, toPath: "\(to)/\(item)")
            } else {
                clone(src, "\(to)/\(item)")
            }
            carried.append(item)
        }
        if fm.fileExists(atPath: "\(from)/plugins") {
            try fm.createDirectory(atPath: "\(to)/plugins", withIntermediateDirectories: true)
            for item in seedPluginItems where fm.fileExists(atPath: "\(from)/plugins/\(item)") {
                clone("\(from)/plugins/\(item)", "\(to)/plugins/\(item)")
            }
            for manifest in ["installed_plugins.json", "known_marketplaces.json"] {
                rebaseJSON("\(to)/plugins/\(manifest)", from: from, to: to)
            }
            carried.append("plugins")
        }
        rebaseJSON("\(to)/settings.json", from: from, to: to)
        // User-scope MCP servers live in ~/.claude.json; only that entry is carried over.
        if let data = fm.contents(atPath: "\(home)/.claude.json"),
           let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let servers = obj["mcpServers"] as? [String: Any], !servers.isEmpty {
            let file = "\(to)/.claude.json"
            var out = try JSONSerialization.data(withJSONObject: ["mcpServers": servers], options: [.prettyPrinted, .withoutEscapingSlashes])
            out.append(0x0A)
            fm.createFile(atPath: file, contents: out, attributes: [.posixPermissions: 0o600])
            rebaseJSON(file, from: from, to: to)
            carried.append("\(servers.count) MCP server(s)")
        }
        return carried
    }

    static func clone(_ src: String, _ dst: String) {
        if run("/bin/cp", ["-Rc", src, dst]).status != 0 { _ = run("/bin/cp", ["-R", src, dst]) }
    }

    /// Points paths into the source folder at the new profile, where the target exists there.
    static func rebaseJSON(_ file: String, from: String, to: String) {
        guard let data = fm.contents(atPath: file),
              let obj = try? JSONSerialization.jsonObject(with: data) else { return }
        var changed = false
        func walk(_ v: Any) -> Any {
            if let s = v as? String, s.hasPrefix(from + "/") {
                let candidate = to + s.dropFirst(from.count)
                if fm.fileExists(atPath: candidate) { changed = true; return candidate }
                return s
            }
            if let d = v as? [String: Any] { return d.mapValues(walk) }
            if let a = v as? [Any] { return a.map(walk) }
            return v
        }
        let out = walk(obj)
        guard changed, var bytes = try? JSONSerialization.data(withJSONObject: out, options: [.prettyPrinted, .withoutEscapingSlashes]) else { return }
        bytes.append(0x0A)
        try? bytes.write(to: URL(fileURLWithPath: file))
    }

    /// Adds the default Desktop profile's MCP connectors the new profile lacks. Returns how many.
    static func seedDesktopConnectors(into dataDir: String) -> Int {
        let source = "\(home)/Library/Application Support/Claude/claude_desktop_config.json"
        guard let data = fm.contents(atPath: source),
              let servers = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["mcpServers"] as? [String: Any],
              !servers.isEmpty else { return 0 }
        let file = (dataDir as NSString).appendingPathComponent("claude_desktop_config.json")
        var config: [String: Any] = [:]
        if let existing = fm.contents(atPath: file) {
            guard let parsed = try? JSONSerialization.jsonObject(with: existing) as? [String: Any] else { return 0 }
            config = parsed
        }
        var merged = config["mcpServers"] as? [String: Any] ?? [:]
        let added = servers.keys.filter { merged[$0] == nil }
        for k in added { merged[k] = servers[k] }
        guard !added.isEmpty else { return 0 }
        config["mcpServers"] = merged
        guard var out = try? JSONSerialization.data(withJSONObject: config, options: [.prettyPrinted, .withoutEscapingSlashes]) else { return 0 }
        out.append(0x0A)
        try? out.write(to: URL(fileURLWithPath: file))
        return added.count
    }

    // MARK: - claude-multiprofile CLI

    /// The installed CLI, if any (it is optional: the app does not need it).
    public static func multiprofileCLI() -> String? {
        let r = run("/bin/zsh", ["-lc", "command -v claude-multiprofile"])
        let path = r.output.trimmingCharacters(in: .whitespacesAndNewlines)
        return r.status == 0 && path.hasPrefix("/") ? path : nil
    }

    /// Runs a claude-multiprofile command in a Terminal window, so the user sees and answers it.
    public static func runCLIInTerminal(_ args: [String]) throws {
        let dir = fm.temporaryDirectory.appendingPathComponent("ClaudeBridge", isDirectory: true)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let file = dir.appendingPathComponent("claude-multiprofile.command")
        let script = "#!/bin/zsh -li\nclear\nclaude-multiprofile \(args.map(shellQuote).joined(separator: " "))\necho\nread -k1 '?Press any key to close.'\n"
        try script.write(to: file, atomically: true, encoding: .utf8)
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: file.path)
        _ = run("/usr/bin/open", ["-a", "Terminal", file.path])
    }

    // MARK: - Helpers

    public static func tildify(_ p: String) -> String {
        p.hasPrefix(home) ? "~" + p.dropFirst(home.count) : p
    }

    @discardableResult
    /// Settings that pick a Claude account or say a program runs inside Claude Code. Claude Bridge
    /// may itself be started from a Claude Code session (with one of them set); whatever it opens
    /// must never inherit them, or a profile's Claude would run on another account's folder.
    public static func isClaudeSetting(_ name: String) -> Bool {
        (name.hasPrefix("CLAUDE") && !name.hasPrefix("CLAUDE_BRIDGE_")) || name.hasPrefix("ANTHROPIC_") || name == "GH_CONFIG_DIR"
    }

    /// The environment without Claude settings.
    public static func cleanEnvironment(_ env: [String: String] = ProcessInfo.processInfo.environment) -> [String: String] {
        env.filter { !isClaudeSetting($0.key) }
    }

    /// Removes Claude settings from this process, before anything is opened. Returns the names removed.
    @discardableResult
    public static func clearClaudeSettings() -> [String] {
        let names = ProcessInfo.processInfo.environment.keys.filter(isClaudeSetting).sorted()
        for n in names { unsetenv(n) }
        return names
    }

    static func run(_ exe: String, _ args: [String]) -> (status: Int32, output: String) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: exe)
        p.arguments = args
        p.environment = cleanEnvironment()
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = pipe
        do { try p.run() } catch { return (-1, "\(error)") }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return (p.terminationStatus, String(decoding: data, as: UTF8.self))
    }
}
