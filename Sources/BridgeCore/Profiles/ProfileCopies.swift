import Foundation

/// Each Desktop profile's own copy of Claude.app, as claude-multiprofile makes it:
/// an APFS clone in `~/Library/Application Support/claude-multiprofile/apps/Claude <name>.app`,
/// with Claude's self-updater blocked for that profile and the copy rebuilt when the
/// main Claude.app is newer. A dedicated copy lets the launcher use `open -a <copy>`
/// without `-n`, so clicking the profile focuses its window instead of opening another.
extension ProfileManager {
    public static var copiesFolder: String { "\(home)/Library/Application Support/claude-multiprofile/apps" }

    public static func clonePath(for name: String) -> String { "\(copiesFolder)/Claude \(name).app" }

    public enum CopyState: String, Sendable { case missing, current, behind, ahead, unknown }

    public static func appVersion(_ appPath: String) -> String? {
        guard let d = NSDictionary(contentsOfFile: "\(appPath)/Contents/Info.plist") else { return nil }
        return d["CFBundleShortVersionString"] as? String
    }

    static func compareVersions(_ a: String, _ b: String) -> Int {
        let x = a.split(separator: ".").map { Int($0) ?? 0 }, y = b.split(separator: ".").map { Int($0) ?? 0 }
        for i in 0..<max(x.count, y.count) {
            let l = i < x.count ? x[i] : 0, r = i < y.count ? y[i] : 0
            if l != r { return l < r ? -1 : 1 }
        }
        return 0
    }

    public static func copyState(_ p: ClaudeProfile) -> CopyState {
        guard let d = p.desktop, !p.isDefault else { return .missing }
        let clone = clonePath(for: p.name)
        guard fm.fileExists(atPath: clone) else { return .missing }
        guard let c = appVersion(clone), let s = appVersion(d.claudeAppPath) else { return .unknown }
        switch compareVersions(c, s) { case 0: return .current; case ..<0: return .behind; default: return .ahead }
    }

    static func copyIsRunning(_ clone: String, processList: String) -> Bool {
        processList.contains("\(clone)/Contents/MacOS/")
    }

    /// Builds or refreshes the profile's copy. Never touches a copy that is running.
    /// Returns true when it (re)built the copy.
    @discardableResult
    public static func ensureCopy(_ p: ClaudeProfile, force: Bool = false, processList: String = runningCommands()) throws -> Bool {
        guard let d = p.desktop, !p.isDefault else { return false }
        let clone = clonePath(for: p.name)
        let state = copyState(p)
        guard force || state == .missing || state == .behind else { return false }
        guard !copyIsRunning(clone, processList: processList) else { return false }
        try fm.createDirectory(atPath: copiesFolder, withIntermediateDirectories: true)
        if fm.fileExists(atPath: clone) { try fm.removeItem(atPath: clone) }
        if run("/bin/cp", ["-Rc", d.claudeAppPath, clone]).status != 0 {
            let r = run("/bin/cp", ["-R", d.claudeAppPath, clone])
            guard r.status == 0 else { throw ProfileError.failed("Could not copy Claude.app: \(r.output)") }
        }
        // A fresh copy has the standard icon: put the profile's colour back.
        if let color = d.color { try? ProfileColors.apply(color, to: p) }
        return true
    }

    /// Gives an existing profile its own copy: builds it, blocks its self-updates and
    /// points the launcher at it (in place, so a Dock pin keeps working).
    public static func adoptCopy(_ p: ClaudeProfile) throws -> [String] {
        guard let d = p.desktop, !p.isDefault else { return [] }
        if dataDirInUse(d.dataDir, processList: runningCommands()) { throw ProfileError.inUse("Claude \(p.displayName)") }
        var notes: [String] = []
        if try ensureCopy(p) { notes.append("Own copy of Claude created.") }
        switch blockUpdates(dataDir: d.dataDir) {
        case .created: notes.append("Self-updates blocked for this copy; Claude Bridge refreshes it when Claude updates.")
        case .foreign: notes.append("This profile has its own Claude configuration (-3p folder); left alone, so the copy may update itself.")
        case .already: break
        }
        try compileLauncher(name: p.name, dataDir: d.dataDir, appPath: d.appPath, claudeAppPath: clonePath(for: p.name),
                            codeConfigDir: p.code?.configDir, ghConfigDir: p.code?.ghConfigDir, dedicatedCopy: true)
        notes.append("Launcher now opens the profile's own copy.")
        return notes
    }

    /// Whether this profile's launcher goes through claude-multiprofile's launch helper,
    /// which keeps the copy current by itself.
    public static func launcherUsesCLIHelper(_ p: ClaudeProfile) -> Bool {
        guard let app = p.desktop?.appPath else { return false }
        return run("/usr/bin/osadecompile", [app]).output.contains("claude-multiprofile/bin/launch.js")
    }

    /// Refreshes copies that fell behind the main Claude.app, skipping running ones and
    /// those whose launcher already does it (claude-multiprofile's helper). Returns names refreshed.
    public static func refreshStaleCopies(_ profiles: [ClaudeProfile]) -> [String] {
        let ps = runningCommands()
        var done: [String] = []
        for p in profiles where !p.isDefault && copyState(p) == .behind && !launcherUsesCLIHelper(p) {
            if (try? ensureCopy(p, processList: ps)) == true { done.append(p.name) }
        }
        return done
    }

    // MARK: - Blocking the copy's own updater

    public enum BlockResult { case created, already, foreign }

    /// Claude's "Block auto-updates" policy, read from `<dataDir>-3p/configLibrary`, written
    /// exactly as claude-multiprofile does (same marker file), so both tools recognise it.
    @discardableResult
    public static func blockUpdates(dataDir: String) -> BlockResult {
        let root = dataDir.hasSuffix("-3p") ? dataDir : dataDir + "-3p"
        let lib = "\(root)/configLibrary"
        let marker = "\(root)/.claude-multiprofile"
        func json(_ path: String) -> [String: Any]? {
            fm.contents(atPath: path).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        }
        if let meta = json("\(lib)/_meta.json") {
            let applied = meta["appliedId"] as? String
            let ours = (json(marker)?["entryId"] as? String) == applied && applied != nil
            if !ours { return .foreign }
            if let applied, (json("\(lib)/\(applied).json")?["disableAutoUpdates"] as? Bool) == true { return .already }
        }
        if fm.fileExists(atPath: lib) && !fm.fileExists(atPath: marker) { return .foreign }
        try? fm.removeItem(atPath: lib)
        try? fm.createDirectory(atPath: lib, withIntermediateDirectories: true)
        let id = UUID().uuidString.lowercased()
        func write(_ obj: Any, _ path: String, pretty: Bool) {
            var data = (try? JSONSerialization.data(withJSONObject: obj, options: pretty ? [.prettyPrinted] : [])) ?? Data()
            data.append(0x0A)
            fm.createFile(atPath: path, contents: data)
        }
        write(["disableAutoUpdates": true], "\(lib)/\(id).json", pretty: true)
        write(["appliedId": id, "entries": [["id": id, "name": "Default"]]], "\(lib)/_meta.json", pretty: false)
        write(["entryId": id, "writtenBy": "claude-multiprofile",
               "why": "blocks this profile's copy of Claude from updating itself; see issue #9"], marker, pretty: true)
        return .created
    }
}
