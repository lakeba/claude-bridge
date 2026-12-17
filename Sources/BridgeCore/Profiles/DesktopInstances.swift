import Foundation

/// A running Claude Desktop main process, matched to the profile it belongs to.
public struct DesktopInstance: Hashable, Sendable, Identifiable {
    public var pid: Int32
    public var appPath: String
    /// The `--user-data-dir` it was started with, if any.
    public var dataDir: String?
    /// The profile it serves (nil: none matched).
    public var profileID: String?
    /// A profile's own copy of Claude running without `--user-data-dir`: it is on the
    /// default account while looking like the profile (Dock pin, Spotlight, self-update).
    public var wrongAccountCopyOf: String?
    public var id: Int32 { pid }
}

public enum DesktopInstances {
    /// Parses `ps -axww -o pid=,command=`.
    public static func find(in psOutput: String, profiles: [ClaudeProfile]) -> [DesktopInstance] {
        var out: [DesktopInstance] = []
        for raw in psOutput.split(separator: "\n") {
            let line = raw.trimmingCharacters(in: .whitespaces)
            guard let space = line.firstIndex(of: " "), let pid = Int32(line[..<space]) else { continue }
            let command = String(line[line.index(after: space)...])
            guard let r = command.range(of: ".app/Contents/MacOS/Claude") else { continue }
            let afterExe = command[r.upperBound...]
            // Main process only: the executable name ends there, and helpers carry --type=.
            guard afterExe.isEmpty || afterExe.hasPrefix(" "), !command.contains(" --type=") else { continue }
            let appPath = String(command[..<r.lowerBound]) + ".app"
            var inst = DesktopInstance(pid: pid, appPath: appPath)
            if let d = command.range(of: " --user-data-dir=") {
                let rest = command[d.upperBound...]
                // Paths contain spaces; the data dir runs until the next " --" flag or the end.
                let end = rest.range(of: " --")?.lowerBound ?? rest.endIndex
                inst.dataDir = String(rest[..<end])
            }
            if let dir = inst.dataDir {
                inst.profileID = profiles.first { $0.desktop?.dataDir == dir }?.id
            } else if let owner = profiles.first(where: { !$0.isDefault && ProfileManager.clonePath(for: $0.name) == appPath }) {
                inst.wrongAccountCopyOf = owner.id
            } else {
                inst.profileID = profiles.first { $0.isDefault }?.id
            }
            out.append(inst)
        }
        return out
    }

    /// Profiles signed in to the same Claude account as another profile: the isolation failed.
    public static func sharedAccounts(_ profiles: [ClaudeProfile]) -> [String: [String]] {
        var byAccount: [String: [String]] = [:]
        for p in profiles {
            guard let dir = p.desktop?.dataDir, let id = accountID(dataDir: dir) else { continue }
            byAccount[id, default: []].append(p.id)
        }
        var result: [String: [String]] = [:]
        for ids in byAccount.values where ids.count > 1 {
            for id in ids { result[id] = ids.filter { $0 != id } }
        }
        return result
    }

    public static func accountID(dataDir: String) -> String? {
        let cfg = (dataDir as NSString).appendingPathComponent("config.json")
        guard let data = FileManager.default.contents(atPath: cfg),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let id = obj["lastKnownAccountUuid"] as? String, !id.isEmpty else { return nil }
        return id
    }
}
