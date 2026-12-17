import Foundation

/// A Claude profile as claude-multiprofile records it in `~/.config/claude-multiprofile/profiles.json`.
/// The app reads and writes the same file, so profiles made here and by the CLI are interchangeable.
public struct ClaudeProfile: Identifiable, Hashable, Sendable {
    public struct Desktop: Hashable, Sendable {
        public var dataDir: String
        public var appPath: String
        public var claudeAppPath: String
        public var color: String?
    }
    public struct Code: Hashable, Sendable {
        public var configDir: String
        public var aliasName: String
        public var shell: String
        public var rcPath: String
        public var ghConfigDir: String?
    }

    public var name: String
    public var desktop: Desktop?
    public var code: Code?
    public var createdAt: String?
    /// The stock install (`~/.claude`, `Application Support/Claude`), which is not in the registry.
    public var isDefault = false

    public var id: String { isDefault ? "(default)" : name }
    public var displayName: String { isDefault ? "Default" : ProfileNaming.titleCase(name) }

    /// Where this profile's Claude Code sessions register themselves.
    public var sessionsDir: String? {
        code.map { ($0.configDir as NSString).appendingPathComponent("sessions") }
    }

    public var type: String {
        switch (desktop != nil, code != nil) {
        case (true, true): return "both"
        case (true, false): return "desktop"
        default: return "code"
        }
    }

    public static var defaultProfile: ClaudeProfile {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return ClaudeProfile(
            name: "default",
            desktop: Desktop(dataDir: "\(home)/Library/Application Support/Claude",
                             appPath: ProfileManager.findClaudeApp() ?? "/Applications/Claude.app",
                             claudeAppPath: ProfileManager.findClaudeApp() ?? "/Applications/Claude.app", color: nil),
            code: Code(configDir: "\(home)/.claude", aliasName: "claude", shell: "", rcPath: "", ghConfigDir: nil),
            createdAt: nil, isDefault: true)
    }
}

public enum RegistryError: Error, CustomStringConvertible {
    case corrupt(String)
    public var description: String {
        switch self {
        case .corrupt(let p):
            return "The registry at \(p) exists but is not valid JSON. Refusing to overwrite it. Fix it by hand or restore \(p).bak."
        }
    }
}

/// Reads and writes the claude-multiprofile registry, keeping keys this app does not know about.
public enum ProfileRegistry {
    public static var directory: String {
        let base = ProcessInfo.processInfo.environment["XDG_CONFIG_HOME"]
            ?? (FileManager.default.homeDirectoryForCurrentUser.path as NSString).appendingPathComponent(".config")
        return (base as NSString).appendingPathComponent("claude-multiprofile")
    }
    public static var path: String { (directory as NSString).appendingPathComponent("profiles.json") }

    enum State { case missing, ok([String: Any]), corrupt }

    static func readRaw() -> State {
        guard let data = FileManager.default.contents(atPath: path) else { return .missing }
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              obj["profiles"] is [Any] else { return .corrupt }
        return .ok(obj)
    }

    public static var isCorrupt: Bool { if case .corrupt = readRaw() { return true }; return false }

    /// Cross-profile read protection is on unless the registry says `"readProtection": false`.
    public static var readProtection: Bool {
        if case .ok(let obj) = readRaw(), let v = obj["readProtection"] as? Bool { return v }
        return true
    }

    public static func load() -> [ClaudeProfile] {
        guard case .ok(let obj) = readRaw(), let list = obj["profiles"] as? [[String: Any]] else { return [] }
        return list.compactMap(decode)
    }

    static func decode(_ d: [String: Any]) -> ClaudeProfile? {
        guard let name = d["name"] as? String else { return nil }
        var p = ClaudeProfile(name: name, createdAt: d["createdAt"] as? String)
        if let de = d["desktop"] as? [String: Any], let dataDir = de["dataDir"] as? String {
            p.desktop = .init(dataDir: dataDir, appPath: de["appPath"] as? String ?? "",
                              claudeAppPath: de["claudeAppPath"] as? String ?? "/Applications/Claude.app",
                              color: de["color"] as? String)
        }
        if let co = d["code"] as? [String: Any], let configDir = co["configDir"] as? String {
            p.code = .init(configDir: configDir, aliasName: co["aliasName"] as? String ?? "claude-\(name)",
                           shell: co["shell"] as? String ?? "zsh", rcPath: co["rcPath"] as? String ?? "",
                           ghConfigDir: co["ghConfigDir"] as? String)
        }
        return p
    }

    static func encode(_ p: ClaudeProfile) -> [String: Any] {
        var d: [String: Any] = ["name": p.name, "type": p.type,
                                "createdAt": p.createdAt ?? ISO8601DateFormatter.withFractional.string(from: Date())]
        d["desktop"] = p.desktop.map { ["dataDir": $0.dataDir, "appPath": $0.appPath, "claudeAppPath": $0.claudeAppPath,
                                        "color": $0.color as Any? ?? NSNull()] as [String: Any] } ?? NSNull()
        d["code"] = p.code.map { ["configDir": $0.configDir, "aliasName": $0.aliasName, "shell": $0.shell,
                                  "rcPath": $0.rcPath, "ghConfigDir": $0.ghConfigDir as Any? ?? NSNull()] as [String: Any] } ?? NSNull()
        return d
    }

    /// Applies `change` to the profile list and saves, keeping a `.bak` of the last good file.
    static func modify(_ change: (inout [[String: Any]]) -> Void) throws {
        var obj: [String: Any]
        switch readRaw() {
        case .corrupt: throw RegistryError.corrupt(path)
        case .missing: obj = ["version": 1, "profiles": [[String: Any]]()]
        case .ok(let o):
            obj = o
            try? FileManager.default.removeItem(atPath: path + ".bak")
            try? FileManager.default.copyItem(atPath: path, toPath: path + ".bak")
        }
        var list = obj["profiles"] as? [[String: Any]] ?? []
        change(&list)
        obj["profiles"] = list
        try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
        var data = try JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .withoutEscapingSlashes])
        data.append(0x0A)
        try data.write(to: URL(fileURLWithPath: path))
    }

    public static func add(_ p: ClaudeProfile) throws {
        try modify { list in
            list.removeAll { ($0["name"] as? String) == p.name }
            list.append(encode(p))
        }
    }

    /// Records a profile's Dock colour (nil: none), as claude-multiprofile's `color` command does.
    public static func updateDesktopColor(_ name: String, _ color: String?) throws {
        try modify { list in
            for i in list.indices where (list[i]["name"] as? String) == name {
                var desktop = list[i]["desktop"] as? [String: Any] ?? [:]
                desktop["color"] = color ?? NSNull()
                list[i]["desktop"] = desktop
            }
        }
    }

    public static func remove(_ name: String) throws {
        try modify { list in list.removeAll { ($0["name"] as? String) == name } }
    }
}

extension ISO8601DateFormatter {
    static let withFractional: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()
}

public enum ProfileNaming {
    /// Same rule as claude-multiprofile: short names are uppercased ("work" → "WORK"),
    /// others are title-cased per hyphen ("client-acme" → "Client Acme").
    public static func titleCase(_ name: String) -> String {
        if name.count <= 4 { return name.uppercased() }
        return name.split(separator: "-").map { $0.prefix(1).uppercased() + $0.dropFirst() }.joined(separator: " ")
    }

    public static let reserved: [String: String] = [
        "mem": "~/.claude-mem (claude-mem)",
        "profiles": "~/.claude-profiles",
        "multiprofile": "claude-multiprofile's own folders",
        "code": "Claude Code's own naming",
        "desktop": "Claude Desktop's own naming",
    ]

    public static func sanitize(_ raw: String) -> String {
        let lower = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        var out = ""
        var lastDash = false
        for ch in lower {
            if ch.isASCII && (ch.isLetter || ch.isNumber) { out.append(ch); lastDash = false }
            else if !lastDash && !out.isEmpty { out.append("-"); lastDash = true }
        }
        while out.hasSuffix("-") { out.removeLast() }
        return out
    }

    /// An error message, or nil when the name can be used.
    public static func validate(_ raw: String, existing: [ClaudeProfile]) -> String? {
        let name = sanitize(raw)
        if name.isEmpty { return "Enter a name, e.g. work, personal or client-acme." }
        if name != raw.trimmingCharacters(in: .whitespaces).lowercased() {
            return "Use lowercase letters, numbers and hyphens only, e.g. \"\(name)\"."
        }
        if let what = reserved[name] { return "\"\(name)\" is reserved: it would collide with \(what)." }
        if name.hasPrefix("claude-") || name == "claude" {
            return "Leave out \"claude\": it is added for you (the command becomes claude-\(name.replacingOccurrences(of: "claude-", with: "")))."
        }
        if existing.contains(where: { $0.name == name }) { return "A profile named \"\(name)\" already exists." }
        return nil
    }
}
