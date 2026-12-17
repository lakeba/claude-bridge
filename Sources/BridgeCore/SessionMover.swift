import Foundation

/// Moves a Claude Code session from one profile to another, so it can go on in another account.
///
/// A session is two things on disk: its history, `<config dir>/projects/<project>/<id>.jsonl`
/// (plus a folder of the same name for subagents), and, for sessions of Claude for Mac's Code tab,
/// a record in the app's `claude-code-sessions/<account>/<org>/local_<id>.json` that points at the
/// history through `cliSessionId`. A move copies both into the other profile; the original is kept.
/// Claude for Mac reads its records only when it starts, so the target app needs a restart.
public enum SessionMover {
    public struct AppSession: Identifiable, Hashable, Sendable {
        public var id: String { sessionId }
        public var path: String
        public var sessionId: String
        public var cliSessionId: String
        public var title: String
        public var cwd: String
        public var lastActivity: Date
        /// A run of a scheduled task: each run is its own session.
        public var scheduledTaskId: String? = nil
        public var isScheduledRun: Bool { scheduledTaskId != nil }
        public var isStarred = false
        /// Replies Claude finished in it (nil when the app didn't record it).
        public var completedTurns: Int? = nil
        public var created: Date? = nil
    }

    public enum MoveError: Error, CustomStringConvertible {
        case noHistory, unknownFormat(String), sameProfile, noCodeFolder(String), alreadyThere
        public var description: String {
            switch self {
            case .noHistory: return "This session's history wasn't found."
            case .unknownFormat(let why): return "Claude for Mac's session files look different from what Claude Bridge knows (\(why)). Nothing was moved."
            case .sameProfile: return "Pick another profile."
            case .noCodeFolder(let p): return "\(p) has no Claude Code folder."
            case .alreadyThere: return "This session is already in that profile."
            }
        }
    }

    public struct Result: Sendable {
        public var cliSessionId: String
        public var historyPath: String
        /// The new record in the target app, when the target has Claude for Mac.
        public var appRecordPath: String?
    }

    static var fm: FileManager { .default }

    /// Settings in a record that belong to the account or the running app, not the conversation.
    static let accountBoundKeys = ["remoteMcpServersConfig", "bridgeSessionIds", "pinCopyId", "cuAllowedApps", "cuGrantFlags",
                                   "cuGrantsLastActiveAt", "toolSurfaceSnapshot", "promptAppendSnapshot", "connectorKeyHolders",
                                   "remoteControlAutoEligible", "remoteControlUserEnabled", "spawnSeed", "turnOpenAt",
                                   "interruptedAwaitingPerson", "steeredByRemoteClient", "peerMessaged"]

    public static func codeFolder(_ p: ClaudeProfile) -> String? { p.code?.configDir }

    static func sessionsRoot(_ p: ClaudeProfile) -> String? {
        p.desktop.map { ($0.dataDir as NSString).appendingPathComponent("claude-code-sessions") }
    }

    /// Code sessions Claude for Mac lists for a profile (not archived), most recent first.
    public static func appSessions(of p: ClaudeProfile) -> [AppSession] {
        guard let root = sessionsRoot(p) else { return [] }
        var out: [AppSession] = []
        for file in recordFiles(under: root) {
            guard let o = readJSON(file), o["recordKind"] as? String == "ccd", (o["isArchived"] as? Bool) != true,
                  let sid = o["sessionId"] as? String, let cli = o["cliSessionId"] as? String else { continue }
            let ms = (o["lastActivityAt"] as? NSNumber)?.doubleValue ?? 0
            out.append(AppSession(path: file, sessionId: sid, cliSessionId: cli, title: o["title"] as? String ?? "Untitled",
                                  cwd: o["cwd"] as? String ?? "", lastActivity: Date(timeIntervalSince1970: ms / 1000),
                                  scheduledTaskId: o["scheduledTaskId"] as? String, isStarred: (o["isStarred"] as? Bool) == true,
                                  completedTurns: (o["completedTurns"] as? NSNumber)?.intValue,
                                  created: (o["createdAt"] as? NSNumber).map { Date(timeIntervalSince1970: $0.doubleValue / 1000) }))
        }
        return out.sorted { $0.lastActivity > $1.lastActivity }
    }

    static func recordFiles(under root: String) -> [String] {
        guard let accounts = try? fm.contentsOfDirectory(atPath: root) else { return [] }
        var out: [String] = []
        for a in accounts {
            let ap = (root as NSString).appendingPathComponent(a)
            for o in (try? fm.contentsOfDirectory(atPath: ap)) ?? [] {
                let op = (ap as NSString).appendingPathComponent(o)
                for f in (try? fm.contentsOfDirectory(atPath: op)) ?? [] where f.hasPrefix("local_") && f.hasSuffix(".json") {
                    out.append((op as NSString).appendingPathComponent(f))
                }
            }
        }
        return out
    }

    /// The folder of the target app where the signed-in account keeps its records: the one written to most recently.
    static func recordFolder(in p: ClaudeProfile) -> String? {
        guard let root = sessionsRoot(p) else { return nil }
        let folders = Set(recordFiles(under: root).map { ($0 as NSString).deletingLastPathComponent })
        return folders.max { modified($0) < modified($1) }
    }

    public static func modified(_ path: String) -> Date {
        (try? fm.attributesOfItem(atPath: path)[.modificationDate] as? Date) ?? .distantPast
    }

    static func readJSON(_ path: String) -> [String: Any]? {
        guard let d = fm.contents(atPath: path) else { return nil }
        return try? JSONSerialization.jsonObject(with: d) as? [String: Any]
    }

    /// Where a session's history is, in a Claude Code folder.
    public static func historyFile(cliSessionId: String, in codeFolder: String) -> String? {
        let projects = (codeFolder as NSString).appendingPathComponent("projects")
        for dir in (try? fm.contentsOfDirectory(atPath: projects)) ?? [] {
            let f = "\(projects)/\(dir)/\(cliSessionId).jsonl"
            if fm.fileExists(atPath: f) { return f }
        }
        return nil
    }

    /// Copies a session into another profile. `appRecord` is the source app's record, when the
    /// session comes from Claude for Mac; without it (a terminal session) only the history moves.
    public static func move(cliSessionId: String, appRecord: String?, from source: ClaudeProfile, to target: ClaudeProfile,
                            title: String? = nil, addAppRecord: Bool = true, now: Date = Date()) throws -> Result {
        guard source.id != target.id else { throw MoveError.sameProfile }
        guard let src = codeFolder(source) else { throw MoveError.noCodeFolder(source.displayName) }
        guard let dst = codeFolder(target) else { throw MoveError.noCodeFolder(target.displayName) }
        guard let history = historyFile(cliSessionId: cliSessionId, in: src) else { throw MoveError.noHistory }
        if historyFile(cliSessionId: cliSessionId, in: dst) != nil { throw MoveError.alreadyThere }

        // Check the record before touching anything.
        var record: [String: Any]?
        if let r = appRecord {
            guard let o = readJSON(r) else { throw MoveError.unknownFormat("the record can't be read") }
            guard o["recordKind"] as? String == "ccd", o["cliSessionId"] as? String == cliSessionId,
                  o["sessionId"] is String, o["cwd"] is String else { throw MoveError.unknownFormat("missing fields") }
            record = o
        }

        let project = ((history as NSString).deletingLastPathComponent as NSString).lastPathComponent
        let dstProject = "\(dst)/projects/\(project)"
        try fm.createDirectory(atPath: dstProject, withIntermediateDirectories: true)
        let dstHistory = "\(dstProject)/\(cliSessionId).jsonl"
        try fm.copyItem(atPath: history, toPath: dstHistory)
        let sub = (history as NSString).deletingPathExtension
        if fm.fileExists(atPath: sub) { try? fm.copyItem(atPath: sub, toPath: "\(dstProject)/\(cliSessionId)") }

        var result = Result(cliSessionId: cliSessionId, historyPath: dstHistory, appRecordPath: nil)
        if addAppRecord, var o = record ?? (target.desktop != nil ? newRecord(cliSessionId: cliSessionId, history: history) : nil),
           let folder = recordFolder(in: target) {
            for k in accountBoundKeys { o.removeValue(forKey: k) }
            let id = "local_\(UUID().uuidString.lowercased())"
            let ms = Int(now.timeIntervalSince1970 * 1000)
            let name = title ?? "\(o["title"] as? String ?? "Session") (from \(source.displayName))"
            o["sessionId"] = id
            o["title"] = name
            o["titleSource"] = "user"
            o["titleSetAtMs"] = ms
            o["createdAt"] = ms
            o["lastActivityAt"] = ms
            o["lastFocusedAt"] = ms
            o["isArchived"] = false
            let path = "\(folder)/\(id).json"
            let data = try JSONSerialization.data(withJSONObject: o)
            try data.write(to: URL(fileURLWithPath: path + ".tmp"))
            try fm.moveItem(atPath: path + ".tmp", toPath: path)
            result.appRecordPath = path
        }
        return result
    }

    /// Archives a session in Claude for Mac by its record. Only works while that app is closed:
    /// a running app keeps its list in memory and writes it back.
    public static func archive(recordAt path: String) throws {
        guard var o = readJSON(path), o["recordKind"] as? String == "ccd" else { throw MoveError.unknownFormat("the original's record can't be read") }
        o["isArchived"] = true
        let data = try JSONSerialization.data(withJSONObject: o)
        try data.write(to: URL(fileURLWithPath: path + ".tmp"))
        _ = try fm.replaceItemAt(URL(fileURLWithPath: path), withItemAt: URL(fileURLWithPath: path + ".tmp"))
    }

    /// Deletes the original: its record and its history go to the Trash (so they can still be recovered).
    /// Like archiving, only while its Claude for Mac is closed.
    public static func trash(recordAt path: String?, cliSessionId: String, codeFolder: String?) throws {
        if let path, fm.fileExists(atPath: path) {
            guard readJSON(path)?["recordKind"] as? String == "ccd" else { throw MoveError.unknownFormat("the original's record can't be read") }
            try fm.trashItem(at: URL(fileURLWithPath: path), resultingItemURL: nil)
        }
        if let code = codeFolder, let h = historyFile(cliSessionId: cliSessionId, in: code) {
            let sub = (h as NSString).deletingPathExtension
            try fm.trashItem(at: URL(fileURLWithPath: h), resultingItemURL: nil)
            if fm.fileExists(atPath: sub) { try? fm.trashItem(at: URL(fileURLWithPath: sub), resultingItemURL: nil) }
        }
    }

    public static func isArchived(_ path: String) -> Bool { (readJSON(path)?["isArchived"] as? Bool) == true }

    /// Claude for Mac's own way to add a Claude Code session while it runs: it imports the
    /// session from its account's folder and lists it, asking first if it belongs to another organization.
    public static func resumeLink(_ cliSessionId: String) -> URL? {
        URL(string: "claude://resume?session=\(cliSessionId)")
    }

    /// Sends the resume link to one running Claude for Mac by its path (every profile's Claude
    /// answers claude:// links, so the system's default handler could be the wrong one).
    @discardableResult
    public static func addToRunningApp(at appPath: String, cliSessionId: String) -> Bool {
        guard let link = resumeLink(cliSessionId) else { return false }
        return ProfileManager.run("/usr/bin/open", ["-a", appPath, link.absoluteString]).status == 0
    }

    /// Lists a session in a profile's Claude for Mac that isn't running (it reads the record when it starts).
    @discardableResult
    public static func addRecord(cliSessionId: String, history: String, title: String, to target: ClaudeProfile, now: Date = Date()) -> String? {
        guard var o = newRecord(cliSessionId: cliSessionId, history: history), let folder = recordFolder(in: target) else { return nil }
        let id = "local_\(UUID().uuidString.lowercased())"
        let ms = Int(now.timeIntervalSince1970 * 1000)
        o["sessionId"] = id; o["title"] = title; o["titleSource"] = "user"
        o["createdAt"] = ms; o["lastActivityAt"] = ms; o["lastFocusedAt"] = ms
        let path = "\(folder)/\(id).json"
        guard let data = try? JSONSerialization.data(withJSONObject: o), (try? data.write(to: URL(fileURLWithPath: path))) != nil else { return nil }
        return path
    }

    /// A minimal record for a terminal session going into Claude for Mac.
    static func newRecord(cliSessionId: String, history: String) -> [String: Any]? {
        guard let cwd = firstCwd(history) else { return nil }
        return ["recordKind": "ccd", "sessionId": "", "cliSessionId": cliSessionId, "cwd": cwd, "originCwd": cwd,
                "folderPlace": ["cwd": cwd, "realPath": cwd], "title": (cwd as NSString).lastPathComponent,
                "isArchived": false, "isStarred": false]
    }

    public static func firstCwd(_ history: String) -> String? {
        guard let h = FileHandle(forReadingAtPath: history) else { return nil }
        defer { try? h.close() }
        let head = h.readData(ofLength: 256 * 1024)
        for line in head.split(separator: 0x0A) {
            if let o = try? JSONSerialization.jsonObject(with: line) as? [String: Any], let c = o["cwd"] as? String { return c }
        }
        return nil
    }

    /// What the first reply in the new account will roughly cost: the whole conversation is written
    /// to that account's cache once (1-hour cache, 2× input price).
    public static func firstReplyCost(_ records: [UsageRecord]) -> (tokens: Int, dollars: Double)? {
        guard let last = records.max(by: { $0.time < $1.time }), let rate = Pricing.rate(for: last.model) else { return nil }
        let context = last.input + last.cacheRead + last.cacheWrite5m + last.cacheWrite1h + last.output
        return (context, Double(context) * rate.input * 2 / 1_000_000)
    }
}

/// Originals to archive once their Claude for Mac is closed (it rewrites its records while it runs).
public enum PendingArchives {
    public struct Item: Codable, Hashable, Sendable {
        public var profileID: String; public var recordPath: String; public var added: Date
        /// Delete (to the Trash) instead of archiving; then these say what else goes.
        public var delete: Bool? = nil
        public var cliSessionId: String? = nil
        public var codeFolder: String? = nil
    }

    static var url: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/ClaudeBridge/pending-archives.json")
    }

    public static func load() -> [Item] {
        (try? JSONDecoder().decode([Item].self, from: Data(contentsOf: url))) ?? []
    }

    static func save(_ items: [Item]) {
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let d = try? JSONEncoder().encode(items) { try? d.write(to: url, options: .atomic) }
    }

    public static func add(profileID: String, recordPath: String, delete: Bool = false, cliSessionId: String? = nil, codeFolder: String? = nil) {
        let item = Item(profileID: profileID, recordPath: recordPath, added: Date(), delete: delete ? true : nil,
                        cliSessionId: cliSessionId, codeFolder: codeFolder)
        save(load().filter { $0.recordPath != recordPath } + [item])
    }

    /// Archives the originals of profiles whose app isn't running. Returns how many were done.
    @discardableResult
    public static func apply(runningProfiles: Set<String>) -> Int {
        var items = load()
        guard !items.isEmpty else { return 0 }
        var done = 0
        items.removeAll { item in
            if !FileManager.default.fileExists(atPath: item.recordPath) { return true }
            if Date().timeIntervalSince(item.added) > 30 * 86_400 { return true }
            guard !runningProfiles.contains(item.profileID) else { return false }
            if item.delete == true, let cli = item.cliSessionId {
                if (try? SessionMover.trash(recordAt: item.recordPath, cliSessionId: cli, codeFolder: item.codeFolder)) != nil { done += 1; return true }
            } else if (try? SessionMover.archive(recordAt: item.recordPath)) != nil { done += 1; return true }
            return false
        }
        save(items)
        return done
    }
}
