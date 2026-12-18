import Foundation

/// Packs a Claude Code session with its project into one archive, and unpacks it on another Mac.
///
/// Inside the archive:
///   manifest.json            what it is and where it came from
///   history/<id>.jsonl       the conversation (+ history/<id>/ for subagents)
///   project/repo.bundle      git: the current branch with its history
///   project/changes.patch    git: uncommitted changes
///   project/untracked.tar    git: new files git doesn't ignore
///   project/files.tar        not git: the folder without heavy build folders
///   secrets.tar              only when asked: .env files at the project's top level
public enum SessionPackage {
    public struct Manifest: Codable, Sendable, Equatable {
        public var cliSessionId: String
        public var title: String
        public var cwd: String
        public var sourceHome: String
        public var sourceName: String
        public var isGit: Bool
        public var branch: String?
        public var remoteURL: String?
        public var hasProject: Bool
        public var hasSecrets: Bool
        public var format = 1
        /// What the sending side knew it left behind.
        public var leftOut: [String]? = nil

        public init(cliSessionId: String, title: String, cwd: String, sourceHome: String, sourceName: String, isGit: Bool,
                    branch: String? = nil, remoteURL: String? = nil, hasProject: Bool, hasSecrets: Bool) {
            self.cliSessionId = cliSessionId; self.title = title; self.cwd = cwd; self.sourceHome = sourceHome
            self.sourceName = sourceName; self.isGit = isGit; self.branch = branch; self.remoteURL = remoteURL
            self.hasProject = hasProject; self.hasSecrets = hasSecrets
        }
    }

    /// What the sending Mac can tell about a project before packing it.
    public struct ProjectInfo: Codable, Sendable, Equatable {
        public var isGit: Bool
        public var branch: String?
        public var changedFiles: Int
        public var secretFiles: [String]
        /// Ignored folders and other git projects inside this one: they don't travel. nil from versions
        /// that didn't look.
        public var leftOut: [String]? = nil
    }

    static let heavy = ["node_modules", ".build", "build", "dist", ".next", ".venv", "venv", "__pycache__",
                        "DerivedData", ".gradle", "target", ".turbo", ".cache", "Pods"]
    static var fm: FileManager { .default }

    /// Files that look like secrets: they travel only when the user ticks them. Names such as
    /// `password-form.tsx` are code, so words only count in files that hold data.
    public static func isSecret(_ path: String) -> Bool {
        let n = (path as NSString).lastPathComponent.lowercased()
        if n.hasPrefix(".env") || n.hasSuffix(".env") || n.contains(".env.") { return true }
        if n.contains(".local.") || n.hasSuffix(".local") { return true }   // kept out of git by custom
        if ["id_rsa", "id_ed25519", "id_ecdsa", "id_dsa"].contains(where: n.hasPrefix) { return true }
        if [".npmrc", ".netrc", ".pgpass", ".git-credentials"].contains(n) { return true }
        let ext = (n as NSString).pathExtension
        if ["pem", "key", "p8", "p12", "pfx", "jks", "keystore", "ppk", "kdbx"].contains(ext) { return true }
        return ["", "json", "txt", "md", "csv", "yml", "yaml", "xml", "plist", "ini", "conf", "toml", "bak"].contains(ext)
            && ["secret", "password", "credential", "service-account", "service_account"].contains(where: n.contains)
    }

    /// Files below `dir`, as relative paths, without heavy folders. `ownOnly` also leaves out other
    /// git projects inside it.
    static func files(in dir: String, ownOnly: Bool) -> [String] {
        guard let e = fm.enumerator(atPath: dir) else { return [] }
        var out: [String] = []
        while let path = e.nextObject() as? String {
            if e.fileAttributes?[.type] as? FileAttributeType != .typeDirectory { out.append(path); continue }
            let name = (path as NSString).lastPathComponent
            if heavy.contains(name) || (ownOnly && (name == ".git" || fm.fileExists(atPath: "\(dir)/\(path)/.git"))) { e.skipDescendants() }
        }
        return out
    }

    /// The names git lists, exactly as they are on disk (without -z it quotes accents and spaces).
    static func gitList(_ args: [String], in dir: String) -> [String] {
        gitData(args + ["-z"], in: dir).split(separator: 0).map { String(decoding: $0, as: UTF8.self) }
    }

    /// Git's answer without its warnings, byte for byte.
    static func gitData(_ args: [String], in dir: String) -> Data {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        p.arguments = args
        p.currentDirectoryURL = URL(fileURLWithPath: dir)
        p.environment = ProfileManager.cleanEnvironment()
        let pipe = Pipe(); p.standardOutput = pipe; p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return Data() }
        let d = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return p.terminationStatus == 0 ? d : Data()
    }

    /// What a git project can't bring along: ignored files and folders, and other git projects in it.
    static func leftOut(_ cwd: String) -> [String] {
        let ignored = gitList(["ls-files", "--others", "--ignored", "--exclude-standard", "--directory"], in: cwd)
            .filter { p in !p.split(separator: "/").contains { heavy.contains(String($0)) || $0 == ".DS_Store" } && !isSecret(p) }
        let projects = gitList(["ls-files", "--others", "--exclude-standard"], in: cwd).filter { $0.hasSuffix("/") }
        let submodules = gitList(["ls-files", "--stage"], in: cwd).filter { $0.hasPrefix("160000 ") }
            .compactMap { $0.split(separator: "\t", maxSplits: 1).last.map { "\($0)/" } }
        return Set(ignored + projects + submodules).sorted()
    }

    /// A few names for a sentence: "a, b, c and 4 more".
    public static func names(_ list: [String], limit: Int = 4) -> String {
        list.count <= limit ? list.joined(separator: ", ") : list.prefix(limit).joined(separator: ", ") + " and \(list.count - limit) more"
    }

    /// Packs exactly these files.
    static func tar(_ files: [String], from dir: String, to archive: String, scratch: URL) throws {
        let list = scratch.appendingPathComponent("list-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: list) }
        try Data(files.joined(separator: "\0").utf8).write(to: list)
        let t = sh("/usr/bin/tar", ["--no-mac-metadata", "-cf", archive, "--null", "-T", list.path], in: dir)
        guard t.status == 0 else { throw RelayError.refused("Couldn't pack the files: \(t.out.prefix(200))") }
    }

    @discardableResult
    static func sh(_ exe: String, _ args: [String], in dir: String? = nil) -> (status: Int32, out: String) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: exe)
        p.arguments = args
        if let dir { p.currentDirectoryURL = URL(fileURLWithPath: dir) }
        p.environment = ProfileManager.cleanEnvironment()
        let pipe = Pipe(); p.standardOutput = pipe; p.standardError = pipe
        do { try p.run() } catch { return (-1, "\(error)") }
        let d = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return (p.terminationStatus, String(decoding: d, as: UTF8.self))
    }

    static func git(_ args: [String], in dir: String) -> (status: Int32, out: String) {
        sh("/usr/bin/git", args, in: dir)
    }

    public static func projectInfo(_ cwd: String) -> ProjectInfo {
        let isGit = git(["rev-parse", "--is-inside-work-tree"], in: cwd).out.hasPrefix("true")
        let branch = isGit ? git(["rev-parse", "--abbrev-ref", "HEAD"], in: cwd).out.trimmingCharacters(in: .whitespacesAndNewlines) : nil
        let changed = isGit ? git(["status", "--porcelain"], in: cwd).out.split(separator: "\n").count : 0
        // Secrets that are in git travel with its history anyway.
        let tracked = isGit ? Set(gitList(["ls-files"], in: cwd)) : []
        let secrets = files(in: cwd, ownOnly: isGit).filter { isSecret($0) && !tracked.contains($0) }.sorted()
        return ProjectInfo(isGit: isGit, branch: branch, changedFiles: changed, secretFiles: secrets, leftOut: isGit ? leftOut(cwd) : [])
    }

    /// Builds the archive (a .tar.gz) for a session. `history` is its .jsonl file.
    public static func pack(cliSessionId: String, title: String, history: String, cwd: String, sourceName: String,
                            includeProject: Bool, includeSecrets: Bool, into dir: URL) throws -> URL {
        let work = dir.appendingPathComponent("pack-\(UUID().uuidString)")
        let h = work.appendingPathComponent("history"), p = work.appendingPathComponent("project")
        try fm.createDirectory(at: h, withIntermediateDirectories: true)
        try fm.createDirectory(at: p, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: work) }

        try fm.copyItem(atPath: history, toPath: h.appendingPathComponent("\(cliSessionId).jsonl").path)
        let sub = (history as NSString).deletingPathExtension
        if fm.fileExists(atPath: sub) { try fm.copyItem(atPath: sub, toPath: h.appendingPathComponent(cliSessionId).path) }

        let info = projectInfo(cwd)
        var m = Manifest(cliSessionId: cliSessionId, title: title, cwd: cwd, sourceHome: NSHomeDirectory(), sourceName: sourceName,
                         isGit: info.isGit, branch: info.branch, remoteURL: nil, hasProject: false, hasSecrets: false)
        if includeProject && fm.fileExists(atPath: cwd) {
            if info.isGit {
                let branch = info.branch ?? "HEAD"
                let b = git(["bundle", "create", p.appendingPathComponent("repo.bundle").path, branch == "HEAD" ? "HEAD" : branch], in: cwd)
                guard b.status == 0 else { throw RelayError.refused("git bundle failed: \(b.out.prefix(200))") }
                try gitData(["diff", "--binary", "--no-color", "--no-ext-diff", "HEAD"], in: cwd).write(to: p.appendingPathComponent("changes.patch"))
                let untracked = gitList(["ls-files", "--others", "--exclude-standard"], in: cwd).filter { !$0.hasSuffix("/") && !isSecret($0) }
                if !untracked.isEmpty { try tar(untracked, from: cwd, to: p.appendingPathComponent("untracked.tar").path, scratch: dir) }
                m.leftOut = info.leftOut
                let remote = git(["remote", "get-url", "origin"], in: cwd)
                m.remoteURL = remote.status == 0 ? remote.out.trimmingCharacters(in: .whitespacesAndNewlines) : nil
            } else {
                try tar(files(in: cwd, ownOnly: false).filter { !isSecret($0) }, from: cwd, to: p.appendingPathComponent("files.tar").path, scratch: dir)
            }
            m.hasProject = true
        }
        if includeSecrets, !info.secretFiles.isEmpty {
            try tar(info.secretFiles, from: cwd, to: work.appendingPathComponent("secrets.tar").path, scratch: dir)
            m.hasSecrets = true
        }
        let enc = JSONEncoder(); enc.outputFormatting = .prettyPrinted
        try enc.encode(m).write(to: work.appendingPathComponent("manifest.json"))

        let out = dir.appendingPathComponent("session-\(cliSessionId).tar.gz")
        try? fm.removeItem(at: out)
        let t = sh("/usr/bin/tar", ["--no-mac-metadata", "-czf", out.path, "-C", work.path, "."])
        guard t.status == 0 else { throw RelayError.refused("Couldn't pack: \(t.out.prefix(200))") }
        return out
    }

    // MARK: Unpack

    public struct Result: Sendable {
        public var manifest: Manifest
        public var projectPath: String
        public var historyPath: String
        public var note: String
    }

    public static func readManifest(_ archive: URL, scratch: URL) throws -> (Manifest, URL) {
        let work = scratch.appendingPathComponent("unpack-\(UUID().uuidString)")
        try fm.createDirectory(at: work, withIntermediateDirectories: true)
        let t = sh("/usr/bin/tar", ["-xzf", archive.path, "-C", work.path])
        guard t.status == 0 else { throw RelayError.refused("Couldn't open the package: \(t.out.prefix(200))") }
        let m = try JSONDecoder().decode(Manifest.self, from: Data(contentsOf: work.appendingPathComponent("manifest.json")))
        return (m, work)
    }

    /// Where the project should go on this Mac: the same path if it's there (or can be), else the
    /// same place under this Mac's home folder.
    public static func destination(for m: Manifest, home: String = NSHomeDirectory()) -> String {
        var path = m.cwd
        if path.hasPrefix(m.sourceHome + "/") { path = home + path.dropFirst(m.sourceHome.count) }
        return path
    }

    /// Unpacks into `projectPath` and the Claude Code folder `codeFolder`. Never overwrites: a git
    /// project already here gets the work as a new branch (in a worktree if its folder has changes),
    /// a non-git folder that exists gets a sibling folder.
    public static func unpack(_ work: URL, manifest m: Manifest, projectPath: String, codeFolder: String, peerName: String) throws -> Result {
        defer { try? fm.removeItem(at: work) }
        let p = work.appendingPathComponent("project")
        var dest = projectPath
        var note = ""
        let slug = peerName.lowercased().replacingOccurrences(of: " ", with: "-").filter { $0.isLetter || $0.isNumber || $0 == "-" }
        if m.hasProject {
            if m.isGit {
                let bundle = p.appendingPathComponent("repo.bundle").path
                let branch = m.branch ?? "HEAD"
                let isRepo = fm.fileExists(atPath: dest) && git(["rev-parse", "--is-inside-work-tree"], in: dest).out.hasPrefix("true")
                if isRepo {
                    var newBranch = "from-\(slug)/\(branch)"
                    var n = 2
                    while git(["rev-parse", "--verify", "--quiet", newBranch], in: dest).status == 0 { newBranch = "from-\(slug)/\(branch)-\(n)"; n += 1 }
                    let f = git(["fetch", bundle, "\(branch):\(newBranch)"], in: dest)
                    guard f.status == 0 else { throw RelayError.refused("git fetch failed: \(f.out.prefix(200))") }
                    if git(["status", "--porcelain"], in: dest).out.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        let c = git(["checkout", newBranch], in: dest)
                        guard c.status == 0 else { throw RelayError.refused("git checkout failed: \(c.out.prefix(200))") }
                        note = "on branch \(newBranch)"
                    } else {
                        let wt = uniquePath(dest + "-from-\(slug)")
                        let w = git(["worktree", "add", wt, newBranch], in: dest)
                        guard w.status == 0 else { throw RelayError.refused("git worktree failed: \(w.out.prefix(200))") }
                        note = "in \(ProfileManager.tildify(wt)), branch \(newBranch) (your folder had changes, so it wasn't touched)"
                        dest = wt
                    }
                } else {
                    if fm.fileExists(atPath: dest) { dest = uniquePath(dest + "-from-\(slug)") }
                    try fm.createDirectory(atPath: (dest as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
                    let c = sh("/usr/bin/git", ["clone", "--quiet", "--branch", branch, bundle, dest])
                    guard c.status == 0 else { throw RelayError.refused("git clone failed: \(c.out.prefix(200))") }
                    if let r = m.remoteURL { git(["remote", "set-url", "origin", r], in: dest) }
                    note = "in \(ProfileManager.tildify(dest)), branch \(branch)"
                }
                let patch = p.appendingPathComponent("changes.patch")
                if let d = try? Data(contentsOf: patch), !d.isEmpty {
                    let a = git(["apply", "--whitespace=nowarn", patch.path], in: dest)
                    if a.status != 0 { note += "; uncommitted changes didn't apply cleanly, saved as \(ProfileManager.tildify(dest))/from-\(slug).patch"; try? fm.copyItem(atPath: patch.path, toPath: dest + "/from-\(slug).patch") }
                }
                let untracked = p.appendingPathComponent("untracked.tar")
                if fm.fileExists(atPath: untracked.path) { sh("/usr/bin/tar", ["-xkf", untracked.path], in: dest) }
            } else {
                if fm.fileExists(atPath: dest), ((try? fm.contentsOfDirectory(atPath: dest)) ?? []).isEmpty == false { dest = uniquePath(dest + "-from-\(slug)") }
                try fm.createDirectory(atPath: dest, withIntermediateDirectories: true)
                sh("/usr/bin/tar", ["-xkf", p.appendingPathComponent("files.tar").path], in: dest)
                note = "in \(ProfileManager.tildify(dest))"
            }
        } else {
            try fm.createDirectory(atPath: dest, withIntermediateDirectories: true)
        }
        if let left = m.leftOut, !left.isEmpty { note += "; not included, still on \(peerName): \(names(left))" }
        if m.hasSecrets { sh("/usr/bin/tar", ["-xkf", work.appendingPathComponent("secrets.tar").path], in: dest) }

        // The conversation, with the project's old path replaced by the new one.
        let folder = "\(codeFolder)/projects/\(encodeProjectFolder(dest))"
        try fm.createDirectory(atPath: folder, withIntermediateDirectories: true)
        let target = "\(folder)/\(m.cliSessionId).jsonl"
        guard !fm.fileExists(atPath: target) else { throw RelayError.refused("This session is already on this Mac.") }
        var text = try String(contentsOf: work.appendingPathComponent("history/\(m.cliSessionId).jsonl"), encoding: .utf8)
        text = rewritePaths(text, from: m.cwd, to: dest, fromHome: m.sourceHome, toHome: NSHomeDirectory())
        try text.write(toFile: target, atomically: true, encoding: .utf8)
        let sub = work.appendingPathComponent("history/\(m.cliSessionId)")
        if fm.fileExists(atPath: sub.path) { try? fm.copyItem(atPath: sub.path, toPath: "\(folder)/\(m.cliSessionId)") }
        return Result(manifest: m, projectPath: dest, historyPath: target, note: note)
    }

    /// Claude Code keeps a project's sessions in a folder named after its path, every
    /// character other than a letter or digit turned into "-".
    public static func encodeProjectFolder(_ path: String) -> String {
        String(path.map { $0.isASCII && ($0.isLetter || $0.isNumber) ? $0 : "-" })
    }

    /// Replaces the project path (also inside JSON, where "/" may be escaped) and then the home folder.
    public static func rewritePaths(_ text: String, from: String, to: String, fromHome: String, toHome: String) -> String {
        var t = text
        for (a, b) in [(from, to), (fromHome + "/", toHome + "/")] where a != b {
            t = t.replacingOccurrences(of: a, with: b)
            t = t.replacingOccurrences(of: a.replacingOccurrences(of: "/", with: "\\/"), with: b.replacingOccurrences(of: "/", with: "\\/"))
        }
        return t
    }

    static func uniquePath(_ base: String) -> String {
        var p = base, n = 2
        while fm.fileExists(atPath: p) { p = "\(base)-\(n)"; n += 1 }
        return p
    }

    // MARK: Pieces

    public static let pieceSize = 4 * 1024 * 1024

    public static func pieces(of data: Data) -> [Data] {
        stride(from: 0, to: data.count, by: pieceSize).map { data.subdata(in: $0..<min($0 + pieceSize, data.count)) }
    }
}
