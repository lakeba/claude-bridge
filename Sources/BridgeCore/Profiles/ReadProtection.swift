import Foundation

/// Cross-profile read protection, as claude-multiprofile does it: each Code profile's
/// `settings.json` gets `permissions.deny` rules for every *other* profile's folders.
/// The rules this tool wrote are tracked under `claudeMultiprofileManagedDeny`, so the
/// user's own deny rules are never touched.
public enum ReadProtection {
    static let markerKey = "claudeMultiprofileManagedDeny"

    static func rule(for path: String) -> String? {
        guard path.hasPrefix("/") else { return nil }
        var p = path
        while p.hasSuffix("/") { p.removeLast() }
        while p.hasPrefix("/") { p.removeFirst() }
        return "Read(//\(p)/**)"
    }

    static func managedRules(for profile: ClaudeProfile, all: [ClaudeProfile]) -> [String] {
        var rules: [String] = []
        for other in all where other.name != profile.name {
            for d in [other.code?.configDir, other.desktop?.dataDir].compactMap({ $0 }) {
                if let r = rule(for: d), !rules.contains(r) { rules.append(r) }
            }
        }
        return rules.sorted()
    }

    /// Whether writing `settings.json` stays inside the profile (not through a symlink to shared config).
    static func safeToWrite(_ configDir: String) -> Bool {
        let p = (configDir as NSString).appendingPathComponent("settings.json")
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: p),
              attrs[.type] as? FileAttributeType == .typeSymbolicLink else { return true }
        let target = (p as NSString).resolvingSymlinksInPath
        let root = (configDir as NSString).resolvingSymlinksInPath
        return target == root || target.hasPrefix(root + "/")
    }

    enum Read { case ok([String: Any]), malformed }

    static func readSettings(_ path: String) -> Read {
        guard let data = FileManager.default.contents(atPath: path) else { return .ok([:]) }
        if String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return .ok([:]) }
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return .malformed }
        return .ok(obj)
    }

    static func writeSettings(_ path: String, _ obj: [String: Any]) throws {
        var data = try JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .withoutEscapingSlashes])
        data.append(0x0A)
        try data.write(to: URL(fileURLWithPath: path))
    }

    /// Rewrites the managed rules of every Code profile. Returns warnings for files it skipped.
    @discardableResult
    public static func resync(_ profiles: [ClaudeProfile], enabled: Bool = ProfileRegistry.readProtection) -> [String] {
        var warnings: [String] = []
        for p in profiles where !p.isDefault {
            guard let dir = p.code?.configDir, FileManager.default.fileExists(atPath: dir) else { continue }
            if !enabled { strip(p); continue }
            guard safeToWrite(dir) else {
                warnings.append("\(p.name): settings.json is a symlink out of the profile; left alone.")
                continue
            }
            let path = (dir as NSString).appendingPathComponent("settings.json")
            guard case .ok(var settings) = readSettings(path) else {
                warnings.append("\(p.name): settings.json is not valid JSON; left alone.")
                continue
            }
            let prev = Set(settings[markerKey] as? [String] ?? [])
            let managed = managedRules(for: p, all: profiles)
            if managed.isEmpty && prev.isEmpty { continue }
            var permissions = settings["permissions"] as? [String: Any] ?? [:]
            var deny = (permissions["deny"] as? [String] ?? []).filter { !prev.contains($0) }
            for r in managed where !deny.contains(r) { deny.append(r) }
            permissions["deny"] = deny
            settings["permissions"] = permissions
            settings[markerKey] = managed.isEmpty ? nil : managed
            do { try writeSettings(path, settings) } catch { warnings.append("\(p.name): \(error.localizedDescription)") }
        }
        return warnings
    }

    /// Removes only the rules this tool wrote from one profile.
    public static func strip(_ p: ClaudeProfile) {
        guard let dir = p.code?.configDir, safeToWrite(dir) else { return }
        let path = (dir as NSString).appendingPathComponent("settings.json")
        guard case .ok(var settings) = readSettings(path), let prev = settings[markerKey] as? [String] else { return }
        var permissions = settings["permissions"] as? [String: Any] ?? [:]
        permissions["deny"] = (permissions["deny"] as? [String] ?? []).filter { !prev.contains($0) }
        settings["permissions"] = permissions
        settings[markerKey] = nil
        try? writeSettings(path, settings)
    }
}
