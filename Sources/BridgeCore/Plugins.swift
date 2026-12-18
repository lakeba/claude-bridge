import Foundation

/// A Claude Code plugin as one profile has it.
public struct InstalledPlugin: Identifiable, Hashable, Sendable {
    /// `name@marketplace`, or `name@claude.ai` for one the claude.ai account brings.
    public var id: String
    public var name: String
    public var marketplace: String
    public var version: String
    public var enabled: Bool
    public var lastUpdated: Date?
    public var contents: PluginContents
    /// Where the marketplace comes from; nil when another profile can't add it.
    public var source: MarketplaceSource?
    /// Synced from the profile's claude.ai account or organization: it can't be copied or removed here.
    public var fromAccount = false
}

/// What is inside a plugin, for the card and the "what comes across" sheet.
public struct PluginContents: Hashable, Sendable {
    public var skills = 0, commands = 0, agents = 0, hooks = 0, connectors = 0
    /// Starts programs on this Mac by itself: hooks, local connectors, language servers, or
    /// anything this app doesn't recognise.
    public var runsCode = false
    /// A remote connector or options of its own: it may ask for a sign-in or settings.
    public var needsSetup = false
    /// Other plugins it brings along.
    public var dependencies = 0

    public init() {}

    public var asksFirst: Bool { runsCode || needsSetup || dependencies > 0 }

    public var summary: String {
        let parts = [(skills, "skill"), (commands, "command"), (agents, "agent"), (hooks, "hook"), (connectors, "connector")]
            .filter { $0.0 > 0 }.map { "\($0.0) \($0.1)\($0.0 == 1 ? "" : "s")" }
        return parts.isEmpty ? "No details available" : parts.joined(separator: ", ")
    }
}

/// A marketplace's origin, as `claude plugin marketplace add` takes it.
public struct MarketplaceSource: Hashable, Sendable {
    public var argument: String

    /// nil for sources that can't be added by hand with the same meaning (sparse checkouts,
    /// request headers, sources from managed settings…).
    public init?(_ raw: Any?) {
        guard let d = raw as? [String: Any], let kind = d["source"] as? String else { return nil }
        let known: Set<String> = ["source", "repo", "url", "path", "ref"]
        guard Set(d.keys).isSubset(of: known) else { return nil }
        let ref = d["ref"] as? String
        switch kind {
        case "github":
            guard let repo = d["repo"] as? String, d["path"] == nil else { return nil }
            argument = repo + (ref.map { "@\($0)" } ?? "")
        case "git":
            guard let url = d["url"] as? String, d["path"] == nil else { return nil }
            argument = url + (ref.map { "#\($0)" } ?? "")
        case "url":
            guard let url = d["url"] as? String, ref == nil else { return nil }
            argument = url
        case "directory", "file":
            guard let path = d["path"] as? String, path.hasPrefix("/") else { return nil }
            argument = path
        default: return nil
        }
        guard !argument.hasPrefix("-") else { return nil }
    }
}

/// What dropping a plugin on a profile would do.
public enum PluginMove: Equatable, Sendable {
    case copy, update, same
    case blocked(String)

    public var changes: Bool { self == .copy || self == .update }
}

public struct PluginError: Error, CustomStringConvertible, Equatable {
    public var description: String
    public init(_ d: String) { description = d }
}

/// Reads the plugins of a profile from its files. Never writes.
public enum PluginReader {
    private static var fm: FileManager { .default }

    static func json(_ path: String) -> [String: Any] {
        fm.contents(atPath: path).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
    }

    public static func marketplaces(configDir: String) -> [String: MarketplaceSource?] {
        json("\(configDir)/plugins/known_marketplaces.json").mapValues { MarketplaceSource(($0 as? [String: Any])?["source"]) }
    }

    /// Plugins installed for the whole profile (scope "user"), then those of its claude.ai account.
    /// `accountFile` is the profile's `.claude.json`.
    public static func plugins(configDir: String, accountFile: String? = nil) -> [InstalledPlugin] {
        let installed = json("\(configDir)/plugins/installed_plugins.json")["plugins"] as? [String: Any] ?? [:]
        let enabled = json("\(configDir)/settings.json")["enabledPlugins"] as? [String: Any] ?? [:]
        let markets = json("\(configDir)/plugins/known_marketplaces.json")
        var out: [InstalledPlugin] = []
        for (id, value) in installed {
            guard let entry = (value as? [[String: Any]])?.first(where: { $0["scope"] as? String == "user" }),
                  let at = id.lastIndex(of: "@") else { continue }
            let name = String(id[..<at]), market = String(id[id.index(after: at)...])
            let m = markets[market] as? [String: Any]
            out.append(InstalledPlugin(
                id: id, name: name, marketplace: market, version: entry["version"] as? String ?? "unknown",
                enabled: enabled[id] as? Bool ?? false,
                lastUpdated: (entry["lastUpdated"] as? String).flatMap { ISO8601DateFormatter.withFractional.date(from: $0) },
                contents: contents(of: entry["installPath"] as? String ?? "",
                                   marketplaceEntry: marketplaceEntry(name, in: m?["installLocation"] as? String)),
                source: MarketplaceSource(m?["source"])))
        }
        out += accountPlugins(configDir: configDir, accountFile: accountFile)
        return out.sorted { ($0.fromAccount ? 1 : 0, $0.name.lowercased(), $0.id) < ($1.fromAccount ? 1 : 0, $1.name.lowercased(), $1.id) }
    }

    /// claude.ai plugins are kept in `plugins/synced/<organization>_<account>/<plugin>`.
    static func accountPlugins(configDir: String, accountFile: String?) -> [InstalledPlugin] {
        guard let accountFile, let o = json(accountFile)["oauthAccount"] as? [String: Any],
              let org = o["organizationUuid"] as? String, let account = o["accountUuid"] as? String else { return [] }
        let dir = "\(configDir)/plugins/synced/\(org)_\(account)"
        var byName: [String: InstalledPlugin] = [:]
        for item in (try? fm.contentsOfDirectory(atPath: dir)) ?? [] where !item.hasPrefix(".") && fm.fileExists(atPath: "\(dir)/\(item).meta.json") {
            let manifest = json("\(dir)/\(item)/.claude-plugin/plugin.json")
            guard let name = manifest["name"] as? String else { continue }
            byName[name] = InstalledPlugin(
                id: "\(name)@claude.ai", name: name, marketplace: json("\(dir)/\(item).meta.json")["marketplace_name"] as? String ?? "claude.ai",
                version: manifest["version"] as? String ?? "", enabled: true, lastUpdated: nil,
                contents: contents(of: "\(dir)/\(item)"), source: nil, fromAccount: true)
        }
        return Array(byName.values)
    }

    static func marketplaceEntry(_ name: String, in location: String?) -> [String: Any] {
        guard let location else { return [:] }
        let file = location.hasSuffix(".json") ? location : "\(location)/.claude-plugin/marketplace.json"
        return (json(file)["plugins"] as? [[String: Any]])?.first { $0["name"] as? String == name } ?? [:]
    }

    /// Keys that only describe a plugin, or are counted below.
    private static let describingKeys: Set<String> = [
        "$schema", "name", "version", "description", "author", "homepage", "repository", "license", "keywords", "displayName",
        "category", "tags", "source", "strict", "skills", "commands", "agents", "outputStyles", "hooks", "mcpServers",
        "userConfig", "dependencies", "icon", "relevance", "defaultEnabled"]
    private static let plainItems: Set<String> = [
        "skills", "commands", "agents", "hooks", "output-styles", "docs", "assets", "references", "images", "examples",
        "tests", "evals", "scripts", "themes", "src", "node_modules"]

    static func contents(of path: String, marketplaceEntry: [String: Any] = [:]) -> PluginContents {
        var c = PluginContents()
        let items = (try? fm.contentsOfDirectory(atPath: path)) ?? []
        guard !items.isEmpty else { c.runsCode = true; return c }   // can't look inside: treat as if it did
        let manifests = [json("\(path)/.claude-plugin/plugin.json"), marketplaceEntry]
        func paths(_ key: String, _ standard: String) -> [String] {
            let extra = manifests.flatMap { m -> [String] in (m[key] as? String).map { [$0] } ?? m[key] as? [String] ?? [] }
            return Array(Set(([standard] + extra).map { (("\(path)/\($0)") as NSString).standardizingPath }))
        }
        func markdown(_ p: String) -> Int {
            if p.hasSuffix(".md") { return fm.fileExists(atPath: p) ? 1 : 0 }
            return (fm.enumerator(atPath: p)?.compactMap { $0 as? String } ?? []).filter { $0.hasSuffix(".md") }.count
        }
        c.commands = paths("commands", "commands").map(markdown).reduce(0, +)
        c.agents = paths("agents", "agents").map(markdown).reduce(0, +)
        c.skills = paths("skills", "skills").map { p in
            (fm.fileExists(atPath: "\(p)/SKILL.md") ? 1 : 0)
                + ((try? fm.contentsOfDirectory(atPath: p)) ?? []).filter { fm.fileExists(atPath: "\(p)/\($0)/SKILL.md") }.count
        }.reduce(0, +)

        func hookCount(_ d: [String: Any]) -> Int {
            (d["hooks"] as? [String: Any] ?? d).values.compactMap { $0 as? [[String: Any]] }.joined()
                .reduce(0) { $0 + (($1["hooks"] as? [Any])?.count ?? 1) }
        }
        c.hooks = paths("hooks", "hooks/hooks.json").map { hookCount(json($0)) }.reduce(0, +)
            + manifests.compactMap { $0["hooks"] as? [String: Any] }.map(hookCount).reduce(0, +)

        var servers: [String: Any] = [:]
        for p in paths("mcpServers", ".mcp.json") { let d = json(p); servers.merge(d["mcpServers"] as? [String: Any] ?? d) { a, _ in a } }
        for m in manifests { servers.merge(m["mcpServers"] as? [String: Any] ?? [:]) { a, _ in a } }
        c.connectors = servers.count
        let local = servers.values.contains { ($0 as? [String: Any])?["url"] == nil }

        c.dependencies = manifests.map { ($0["dependencies"] as? [Any])?.count ?? ($0["dependencies"] as? [String: Any])?.count ?? 0 }.max() ?? 0
        c.needsSetup = servers.values.contains { ($0 as? [String: Any])?["url"] != nil }
            || manifests.contains { !(($0["userConfig"] as? [String: Any])?.isEmpty ?? true) }
        let unknownFolder = items.contains { item in
            var dir: ObjCBool = false
            return !item.hasPrefix(".") && !plainItems.contains(item)
                && fm.fileExists(atPath: "\(path)/\(item)", isDirectory: &dir) && dir.boolValue
        }
        let hooksDeclared = manifests.contains { $0["hooks"] != nil } || fm.fileExists(atPath: "\(path)/hooks/hooks.json")
        c.runsCode = c.hooks > 0 || hooksDeclared || local || fm.fileExists(atPath: "\(path)/.lsp.json") || unknownFolder
            || manifests.contains { !Set($0.keys).isSubset(of: describingKeys) }
            || manifests.contains { ($0["mcpServers"] as? String)?.hasSuffix(".mcpb") == true }
        return c
    }

    // MARK: Comparing

    /// Positive when `a` is newer than `b`. Versions that aren't numbers (commit ids) are compared by date.
    public static func isNewer(_ a: InstalledPlugin, than b: InstalledPlugin) -> Bool {
        if a.version == b.version { return false }
        func numbers(_ v: String) -> [Int]? {
            let core = v.drop { $0 == "v" }.split(separator: "-", maxSplits: 1).first.map(String.init) ?? ""
            let parts = core.split(separator: ".", omittingEmptySubsequences: false).map { Int($0) }
            return parts.count > 1 && !parts.contains(nil) ? parts.compactMap { $0 } : nil
        }
        if let x = numbers(a.version), let y = numbers(b.version) {
            for i in 0..<max(x.count, y.count) {
                let l = i < x.count ? x[i] : 0, r = i < y.count ? y[i] : 0
                if l != r { return l > r }
            }
            return false
        }
        return (a.lastUpdated ?? .distantPast) > (b.lastUpdated ?? .distantPast)
    }

    public static func move(_ p: InstalledPlugin, to destination: [InstalledPlugin], marketplaces: [String: MarketplaceSource?]) -> PluginMove {
        if p.fromAccount { return .blocked("It stays with its own claude.ai account") }
        guard let source = p.source else { return .blocked("Its marketplace can't be added to another account") }
        if let known = marketplaces[p.marketplace], known != source {
            return .blocked("Another marketplace is already called \(p.marketplace) there")
        }
        guard let there = destination.first(where: { $0.id == p.id }) else { return .copy }
        return isNewer(p, than: there) ? .update : .same
    }
}

/// Changes a profile's plugins with Claude Code's own `claude plugin` commands, so its files are
/// only ever written by Claude. Blocking: call it off the main thread, one change at a time.
public struct PluginChanger: Sendable {
    public var cli: String
    public var timeout: TimeInterval = 180

    public init(cli: String) { self.cli = cli }

    public enum Outcome: Equatable, Sendable {
        case done
        /// The marketplace's current version runs code that wasn't announced: it was turned off.
        case turnedOff
    }

    /// What has to be put back to undo a copy.
    public struct Receipt: Hashable, Sendable {
        public var pluginID: String
        public var addedMarketplace: String?
        public var outcome: Outcome
    }

    /// Installs `p` in the profile. `approvedCode`: the person saw that it runs code.
    public func copy(_ p: InstalledPlugin, to d: ClaudeProfile.Code, isDefault: Bool, approvedCode: Bool) throws -> Receipt {
        guard let source = p.source, !p.fromAccount else { throw PluginError("\(p.name) can't be copied to another account.") }
        let known = PluginReader.marketplaces(configDir: d.configDir)
        if let there = known[p.marketplace] {
            guard there == source else { throw PluginError("Another marketplace is already called \(p.marketplace) there.") }
            // Best effort: without a refresh the copy could be an older version.
            _ = try? run(["marketplace", "update", p.marketplace], d, isDefault)
            try run(["install", p.id, "--scope", "user"], d, isDefault)
        } else {
            try run(["install", p.name, "--marketplace", source.argument, "--scope", "user"], d, isDefault)
        }
        guard let now = PluginReader.plugins(configDir: d.configDir).first(where: { $0.id == p.id }) else {
            throw PluginError("Claude reported that \(p.name) was installed, but it isn't there.")
        }
        var outcome = Outcome.done
        if now.contents.runsCode && !approvedCode {
            try run(["disable", p.id, "--scope", "user"], d, isDefault)
            outcome = .turnedOff
        }
        return Receipt(pluginID: p.id, addedMarketplace: known[p.marketplace] == nil ? p.marketplace : nil, outcome: outcome)
    }

    /// Updates to the marketplace's current version (Claude can't go back to an older one).
    public func update(_ id: String, in d: ClaudeProfile.Code, isDefault: Bool, approvedCode: Bool) throws -> Outcome {
        guard let at = id.lastIndex(of: "@") else { throw PluginError("Not a plugin: \(id)") }
        _ = try? run(["marketplace", "update", String(id[id.index(after: at)...])], d, isDefault)
        try run(["update", id, "--scope", "user"], d, isDefault)
        guard let now = PluginReader.plugins(configDir: d.configDir).first(where: { $0.id == id }) else { return .done }
        if now.enabled && now.contents.runsCode && !approvedCode {
            try run(["disable", id, "--scope", "user"], d, isDefault)
            return .turnedOff
        }
        return .done
    }

    public func setEnabled(_ id: String, _ on: Bool, in d: ClaudeProfile.Code, isDefault: Bool) throws {
        try run([on ? "enable" : "disable", id, "--scope", "user"], d, isDefault)
    }

    /// Keeps the plugin's saved data, so undoing (or installing it again) finds it.
    public func remove(_ id: String, from d: ClaudeProfile.Code, isDefault: Bool) throws {
        try run(["uninstall", id, "--scope", "user", "--keep-data"], d, isDefault)
    }

    /// Removes what a copy added, its marketplace too if nothing else there uses it.
    public func undo(_ r: Receipt, in d: ClaudeProfile.Code, isDefault: Bool) throws {
        try remove(r.pluginID, from: d, isDefault: isDefault)
        if let m = r.addedMarketplace {
            let ids = (PluginReader.json("\(d.configDir)/plugins/installed_plugins.json")["plugins"] as? [String: Any] ?? [:]).keys
            if !ids.contains(where: { $0.hasSuffix("@\(m)") }) { _ = try? run(["marketplace", "remove", m], d, isDefault) }
        }
    }

    @discardableResult
    func run(_ args: [String], _ d: ClaudeProfile.Code, _ isDefault: Bool) throws -> String {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: cli)
        p.arguments = ["plugin"] + args
        // A fixed folder: Claude reads project settings from where it is started.
        p.currentDirectoryURL = URL(fileURLWithPath: d.configDir)
        var env = ProfileManager.cleanEnvironment()
        // The stock install is left without the variable, which would move its .claude.json.
        if !isDefault { env["CLAUDE_CONFIG_DIR"] = d.configDir }
        if let gh = d.ghConfigDir { env["GH_CONFIG_DIR"] = gh }
        env["GIT_TERMINAL_PROMPT"] = "0"
        p.environment = env
        p.standardInput = FileHandle.nullDevice
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = pipe
        do { try p.run() } catch { throw PluginError("Claude Code couldn't be started.") }
        let expired = Flag()
        let stop = DispatchWorkItem { expired.set(); p.terminate() }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: stop)
        let out = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        p.waitUntilExit()
        stop.cancel()
        if expired.value { throw PluginError("Claude Code took too long. Check your internet connection and try again.") }
        guard p.terminationStatus == 0 else { throw PluginError(Self.reason(out)) }
        return out
    }

    /// The readable part of Claude's answer: its last "✘" line, or its last line.
    static func reason(_ output: String) -> String {
        let lines = output.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        let line = lines.last { $0.hasPrefix("✘") } ?? lines.last ?? "Claude Code couldn't make the change."
        return String(line.drop { "✘ ".contains($0) }.prefix(400))
    }

    private final class Flag: @unchecked Sendable {
        private let lock = NSLock(); private var v = false
        func set() { lock.withLock { v = true } }
        var value: Bool { lock.withLock { v } }
    }
}

/// "Personal follows Work": Personal gets Work's plugins, and keeps getting them.
public struct PluginFollow: Codable, Equatable, Sendable {
    public var leader: String
    /// Plugins this rule installed in the follower. Only these are ever removed by it.
    public var managed: Set<String> = []
    /// Plugins the person removed from the follower: not brought back.
    public var skipped: Set<String> = []
    /// Plugins the person agreed to although they run code or need a sign-in.
    public var approved: Set<String> = []

    public init(leader: String) { self.leader = leader }

    public enum Step: Equatable, Sendable {
        case copy(String), update(String), remove(String), enable(String), disable(String)
        /// Waits for the person: it runs code or needs a sign-in, and wasn't agreed to yet.
        case ask(String)
        /// Already removed from the follower by hand: remember it.
        case skip(String)
    }

    /// What would bring the follower in line. Plugins the follower had by itself are left alone,
    /// except that they are updated and switched on or off with the leader's.
    public func plan(leader: [InstalledPlugin], follower: [InstalledPlugin], marketplaces: [String: MarketplaceSource?]) -> [Step] {
        var steps: [Step] = []
        let there = Dictionary(uniqueKeysWithValues: follower.map { ($0.id, $0) })
        for p in leader where !p.fromAccount {
            if managed.contains(p.id) && there[p.id] == nil { steps.append(.skip(p.id)); continue }
            if skipped.contains(p.id) && there[p.id] == nil { continue }
            switch PluginReader.move(p, to: follower, marketplaces: marketplaces) {
            case .copy: steps.append(p.contents.asksFirst && !approved.contains(p.id) ? .ask(p.id) : .copy(p.id))
            case .update:
                steps.append(p.contents.asksFirst && !approved.contains(p.id) ? .ask(p.id) : .update(p.id))
            case .same:
                if let f = there[p.id], f.enabled != p.enabled {
                    // Switching one on that runs code is as good as installing it.
                    if p.enabled { steps.append(f.contents.asksFirst && !approved.contains(p.id) ? .ask(p.id) : .enable(p.id)) }
                    else { steps.append(.disable(p.id)) }
                }
            case .blocked: break
            }
        }
        let leaderIDs = Set(leader.map(\.id))
        steps += managed.subtracting(leaderIDs).filter { there[$0] != nil }.sorted().map { .remove($0) }
        return steps
    }
}

/// Follow rules by follower profile id, in `plugin-follows.json` beside the app's settings.
public enum PluginFollowStore {
    public static var fileURL: URL { ConfigStore.directory.appendingPathComponent("plugin-follows.json") }

    public static func load(_ url: URL = fileURL) -> [String: PluginFollow] {
        (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode([String: PluginFollow].self, from: $0) } ?? [:]
    }

    public static func save(_ f: [String: PluginFollow], to url: URL = fileURL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        try enc.encode(f).write(to: url, options: .atomic)
    }

    /// Whether `follower` can follow `leader` without a circle.
    public static func allowed(_ follower: String, follows leader: String, in rules: [String: PluginFollow]) -> Bool {
        var next: String? = leader, seen: Set<String> = []
        while let n = next, seen.insert(n).inserted {
            if n == follower { return false }
            next = rules[n]?.leader
        }
        return true
    }
}
