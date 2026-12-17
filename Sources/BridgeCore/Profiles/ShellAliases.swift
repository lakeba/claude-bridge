import Foundation

/// The managed alias block claude-multiprofile writes into the shell rc file, reproduced exactly
/// so both tools can edit it:
///
///     # >>> claude-multiprofile >>>
///     # Managed by claude-multiprofile. Edits inside this block may be overwritten.
///     # Run `claude-multiprofile list` to see what's configured.
///     # updated 2026-12-17T10:00:00.000Z
///
///     alias claude-work='CLAUDE_CONFIG_DIR="/Users/me/.claude-work" claude'
///
///     # <<< claude-multiprofile <<<
public enum ShellAliases {
    static let start = "# >>> claude-multiprofile >>>"
    static let end = "# <<< claude-multiprofile <<<"
    static let stampPrefix = "# updated "

    public static func detectShell(_ env: [String: String] = ProcessInfo.processInfo.environment) -> String {
        let s = env["SHELL"] ?? ""
        if s.hasSuffix("/zsh") { return "zsh" }
        if s.hasSuffix("/bash") { return "bash" }
        if s.hasSuffix("/fish") { return "fish" }
        return "zsh"
    }

    public static func rcPath(for shell: String) -> String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        switch shell {
        case "zsh": return "\(home)/.zshrc"
        case "bash": return "\(home)/.bash_profile"
        case "fish": return "\(home)/.config/fish/config.fish"
        default: return "\(home)/.profile"
        }
    }

    struct Block { var before: String; var inside: String; var after: String; var found: Bool }

    static func split(_ content: String) -> Block {
        guard let s = content.range(of: start), let e = content.range(of: end, range: s.upperBound..<content.endIndex) else {
            return Block(before: content, inside: "", after: "", found: false)
        }
        return Block(before: String(content[..<s.lowerBound]), inside: String(content[s.upperBound..<e.lowerBound]),
                     after: String(content[e.upperBound...]), found: true)
    }

    static func managedName(_ line: String) -> String? {
        let t = line.trimmingCharacters(in: .whitespaces)
        for pattern in [#"^alias\s+([^\s=]+)="#, #"^function\s+([^\s;]+)\s*;"#] {
            if let r = t.range(of: pattern, options: .regularExpression) {
                let m = String(t[r])
                let name = m.replacingOccurrences(of: #"^(alias|function)\s+"#, with: "", options: .regularExpression)
                    .trimmingCharacters(in: CharacterSet(charactersIn: "=; "))
                return name
            }
        }
        return nil
    }

    public static func managedLines(rcPath: String) -> [(name: String, line: String)] {
        let content = (try? String(contentsOfFile: rcPath, encoding: .utf8)) ?? ""
        let b = split(content)
        guard b.found else { return [] }
        return b.inside.components(separatedBy: "\n").compactMap { l in
            managedName(l).map { ($0, l.trimmingCharacters(in: .whitespaces)) }
        }
    }

    static func stamp(rcPath: String) -> String? {
        let b = split((try? String(contentsOfFile: rcPath, encoding: .utf8)) ?? "")
        guard b.found else { return nil }
        for l in b.inside.components(separatedBy: "\n") {
            let t = l.trimmingCharacters(in: .whitespaces)
            if t.hasPrefix(stampPrefix) { return String(t.dropFirst(stampPrefix.count)).trimmingCharacters(in: .whitespaces) }
        }
        return nil
    }

    static func trimEnd(_ s: String) -> String {
        var s = s
        while let c = s.last, c.isWhitespace { s.removeLast() }
        return s
    }
    static func trimStart(_ s: String) -> String { String(s.drop(while: { $0.isWhitespace })) }

    public static func write(lines: [String], rcPath: String) throws {
        let content = (try? String(contentsOfFile: rcPath, encoding: .utf8)) ?? ""
        let b = split(content)
        var next: String
        if lines.isEmpty {
            guard b.found else { return }
            next = trimEnd(b.before) + "\n" + trimStart(b.after)
            while next.hasPrefix("\n") { next.removeFirst() }
        } else {
            let previous = managedLines(rcPath: rcPath).map(\.line)
            let unchanged = b.found && previous == lines
            let stampValue = unchanged ? stamp(rcPath: rcPath) : ISO8601DateFormatter.withFractional.string(from: Date())
            var block = [start,
                         "# Managed by claude-multiprofile. Edits inside this block may be overwritten.",
                         "# Run `claude-multiprofile list` to see what's configured."]
            if let stampValue { block.append(stampPrefix + stampValue) }
            block += [""] + lines + ["", end]
            let text = block.joined(separator: "\n")
            if b.found {
                // Same splice as claude-multiprofile, byte for byte.
                next = trimEnd(b.before) + "\n\n" + text + "\n" + "\n" + trimStart(b.after)
            } else {
                let t = trimEnd(content)
                next = (t.isEmpty ? "" : t + "\n\n") + text + "\n"
            }
        }
        let dir = (rcPath as NSString).deletingLastPathComponent
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        try next.write(toFile: rcPath, atomically: true, encoding: .utf8)
    }

    public static func aliasLine(shell: String, aliasName: String, configDir: String, ghConfigDir: String?) -> String {
        func quote(_ v: String) -> String {
            let special: Set<Character> = shell == "fish" ? ["\\", "\"", "$"] : ["\\", "\"", "$", "`"]
            return "\"" + v.map { special.contains($0) ? "\\\($0)" : String($0) }.joined() + "\""
        }
        var env = ["CLAUDE_CONFIG_DIR=\(quote(configDir))"]
        if let gh = ghConfigDir { env.append("GH_CONFIG_DIR=\(quote(gh))") }
        let prefix = env.joined(separator: " ")
        if shell == "fish" { return "function \(aliasName); \(prefix) claude $argv; end" }
        let body = "\(prefix) claude".replacingOccurrences(of: "'", with: "'\\''")
        return "alias \(aliasName)='\(body)'"
    }

    public static func add(aliasName: String, configDir: String, ghConfigDir: String?, shell: String, rcPath: String) throws {
        var lines = managedLines(rcPath: rcPath).filter { $0.name != aliasName }.map(\.line)
        lines.append(aliasLine(shell: shell, aliasName: aliasName, configDir: configDir, ghConfigDir: ghConfigDir))
        try write(lines: lines.sorted(), rcPath: rcPath)
    }

    public static func remove(aliasName: String, rcPath: String) throws {
        let lines = managedLines(rcPath: rcPath).filter { $0.name != aliasName }.map(\.line)
        try write(lines: lines.sorted(), rcPath: rcPath)
    }
}
