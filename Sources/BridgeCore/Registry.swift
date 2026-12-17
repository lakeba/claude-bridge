import Foundation
import Darwin

/// A live Claude Code session read from an account's session registry (`<pid>.json`).
public struct SessionRecord: Hashable, Identifiable, Sendable {
    public var accountID: String
    public var pid: Int32
    public var name: String
    public var socketPath: String?
    public var version: String?
    public var peerProtocol: Int?
    public var status: String?
    public var kind: String?
    /// The registry entry has every field the bridge relies on.
    public var hasRequiredFields = true
    /// Claude Code's id for the conversation (the name of its history file).
    public var sessionId: String?
    /// Where the session works, and how it was started (cli, claude-desktop, …).
    public var cwd: String?
    public var entrypoint: String?

    public var id: String { "\(accountID)#\(pid)" }

    public init(accountID: String, pid: Int32, name: String, socketPath: String?, version: String? = nil,
                peerProtocol: Int? = nil, status: String? = nil, kind: String? = nil) {
        self.accountID = accountID
        self.pid = pid
        self.name = name
        self.socketPath = socketPath
        self.version = version
        self.peerProtocol = peerProtocol
        self.status = status
        self.kind = kind
    }
}

public enum Registry {
    /// Fields of a registry entry the bridge reads or writes.
    public static let requiredKeys = ["pid", "sessionId", "procStart", "version", "peerProtocol", "messagingSocketPath",
                                      "name", "status", "kind", "pidDomain", "updatedAt"]

    public static func isAlive(_ pid: Int32) -> Bool {
        pid > 0 && (kill(pid, 0) == 0 || errno == EPERM)
    }

    /// Whether a pid is a Claude Bridge app (this one or another copy), judged by its executable,
    /// so a Claude session that happens to carry the bridge's name is never mistaken for it.
    public static func isBridgeProcess(_ pid: Int32) -> Bool {
        var buf = [CChar](repeating: 0, count: 4096)
        guard proc_pidpath(pid, &buf, UInt32(buf.count)) > 0 else { return false }
        return (String(cString: buf) as NSString).lastPathComponent == "ClaudeBridge"
    }

    /// The app a process runs inside (Terminal, iTerm, VS Code, Claude…): its pid, found by
    /// following parent processes up to the first one whose program sits in an .app bundle.
    public static func hostApp(of pid: Int32) -> (pid: Int32, path: String)? {
        var p = pid
        for _ in 0..<12 {
            // ps can read the parent of any process; proc_pidinfo can't for system-owned ones (login).
            guard let parent = Int32(ProfileManager.run("/bin/ps", ["-o", "ppid=", "-p", "\(p)"]).output
                .trimmingCharacters(in: .whitespacesAndNewlines)) else { return nil }
            guard parent > 1 else { return nil }
            var buf = [CChar](repeating: 0, count: 4096)
            if proc_pidpath(parent, &buf, UInt32(buf.count)) > 0 {
                let path = String(cString: buf)
                if let r = path.range(of: ".app/Contents/MacOS/") { return (parent, String(path[..<r.lowerBound]) + ".app") }
            }
            p = parent
        }
        return nil
    }

    /// The terminal device a process writes to, such as /dev/ttys012 (nil when it has none).
    public static func tty(of pid: Int32) -> String? {
        let t = ProfileManager.run("/bin/ps", ["-o", "tty=", "-p", "\(pid)"]).output.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.isEmpty || t.hasPrefix("?") ? nil : "/dev/" + t
    }

    /// Live sessions with an inbox socket in one account, excluding the bridge's own pid.
    public static func scan(_ account: AccountConfig, excludingPID ownPID: Int32) -> [SessionRecord] {
        let dir = account.sessionsDir
        guard let files = try? FileManager.default.contentsOfDirectory(atPath: dir) else { return [] }
        var out: [SessionRecord] = []
        for file in files where file.hasSuffix(".json") {
            let path = (dir as NSString).appendingPathComponent(file)
            guard let data = FileManager.default.contents(atPath: path),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let pidNum = obj["pid"] as? NSNumber else { continue }
            let pid = pidNum.int32Value
            guard pid != ownPID, isAlive(pid) else { continue }
            out.append(SessionRecord(
                accountID: account.id,
                pid: pid,
                name: (obj["name"] as? String) ?? "pid \(pid)",
                socketPath: obj["messagingSocketPath"] as? String,
                version: obj["version"] as? String,
                peerProtocol: (obj["peerProtocol"] as? NSNumber)?.intValue,
                status: obj["status"] as? String,
                kind: obj["kind"] as? String))
            out[out.count - 1].hasRequiredFields = requiredKeys.allSatisfy { obj[$0] != nil }
            out[out.count - 1].sessionId = obj["sessionId"] as? String
            out[out.count - 1].cwd = obj["cwd"] as? String
            out[out.count - 1].entrypoint = obj["entrypoint"] as? String
        }
        return out.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    /// The process start time as Claude Code records it: `ps -o lstart=` in UTC.
    public static func procStartUTC(_ pid: Int32) -> String {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/ps")
        p.arguments = ["-o", "lstart=", "-p", String(pid)]
        var env = ProcessInfo.processInfo.environment
        env["TZ"] = "UTC"
        p.environment = env
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return "" }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public static func entryPath(_ account: AccountConfig, pid: Int32) -> String {
        (account.sessionsDir as NSString).appendingPathComponent("\(pid).json")
    }

    /// Writes (or refreshes) the bridge's own entry in one account's registry.
    public static func writeEntry(_ account: AccountConfig, name: String, pid: Int32, sessionID: String, procStart: String,
                                  startedAt: Date, socketPath: String, version: String, cwd: String) throws {
        let now = Int64(Date().timeIntervalSince1970 * 1000)
        let started = Int64(startedAt.timeIntervalSince1970 * 1000)
        let rec: [String: Any] = [
            "pid": Int(pid), "sessionId": sessionID, "cwd": cwd,
            "startedAt": started, "procStart": procStart, "version": version,
            "peerProtocol": 1, "peerFeatures": [String](), "kind": "interactive", "entrypoint": "cli",
            "pidDomain": "darwin", "asksForConvertedSkills": NSNull(),
            "messagingSocketPath": socketPath, "name": name, "nameSource": "user",
            "nameSince": started, "status": "idle", "updatedAt": now, "statusUpdatedAt": now,
        ]
        let data = try JSONSerialization.data(withJSONObject: rec)
        try data.write(to: URL(fileURLWithPath: entryPath(account, pid: pid)), options: .atomic)
    }

    public static func removeEntry(_ account: AccountConfig, pid: Int32) {
        try? FileManager.default.removeItem(atPath: entryPath(account, pid: pid))
    }

    /// Removes entries left behind by earlier bridge runs that died without cleaning up:
    /// only entries carrying one of the bridge's names, whose pid is no longer alive.
    @discardableResult
    public static func removeStaleBridgeEntries(_ account: AccountConfig, bridgeNames: Set<String>) -> Int {
        let dir = account.sessionsDir
        guard let files = try? FileManager.default.contentsOfDirectory(atPath: dir) else { return 0 }
        var removed = 0
        for file in files where file.hasSuffix(".json") {
            let path = (dir as NSString).appendingPathComponent(file)
            guard let data = FileManager.default.contents(atPath: path),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let name = obj["name"] as? String, bridgeNames.contains(name),
                  (obj["entrypoint"] as? String) == "cli",
                  let pid = (obj["pid"] as? NSNumber)?.int32Value, !isAlive(pid) else { continue }
            try? FileManager.default.removeItem(atPath: path)
            if let sock = obj["messagingSocketPath"] as? String { unlink(sock) }
            removed += 1
        }
        return removed
    }
}
