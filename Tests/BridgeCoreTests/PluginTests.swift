import Foundation
import Testing
@testable import BridgeCore

@Suite struct PluginTests {
    static func plugin(_ id: String, _ version: String = "1.0.0", on: Bool = true, code: Bool = false, account: Bool = false,
                       source: String = "a/b", updated: Date? = nil) -> InstalledPlugin {
        var c = PluginContents(); c.skills = 1; c.runsCode = code
        let at = id.lastIndex(of: "@")!
        return InstalledPlugin(id: id, name: String(id[..<at]), marketplace: String(id[id.index(after: at)...]), version: version,
                               enabled: on, lastUpdated: updated, contents: c,
                               source: account ? nil : MarketplaceSource(["source": "github", "repo": source]), fromAccount: account)
    }

    @Test func sourcesBecomeArguments() {
        #expect(MarketplaceSource(["source": "github", "repo": "o/r", "ref": "v2"])?.argument == "o/r@v2")
        #expect(MarketplaceSource(["source": "git", "url": "https://x/y.git", "ref": "main"])?.argument == "https://x/y.git#main")
        #expect(MarketplaceSource(["source": "directory", "path": "/tmp/m"])?.argument == "/tmp/m")
        // Anything with a meaning that would get lost, or that could be read as an option.
        #expect(MarketplaceSource(["source": "github", "repo": "o/r", "sparsePaths": ["x"]]) == nil)
        #expect(MarketplaceSource(["source": "url", "url": "https://x", "headers": ["A": "b"]]) == nil)
        #expect(MarketplaceSource(["source": "github", "repo": "--evil"]) == nil)
        #expect(MarketplaceSource(["source": "npm", "package": "p"]) == nil)
    }

    @Test func newerVersions() {
        let p = Self.plugin
        #expect(PluginReader.isNewer(p("a@m", "1.10.0", true, false, false, "a/b", nil), than: p("a@m", "1.9.3", true, false, false, "a/b", nil)))
        #expect(!PluginReader.isNewer(Self.plugin("a@m", "1.0"), than: Self.plugin("a@m", "1.0.0")))
        let old = Date(timeIntervalSince1970: 1), new = Date(timeIntervalSince1970: 2)
        #expect(PluginReader.isNewer(Self.plugin("a@m", "ab12cd", updated: new), than: Self.plugin("a@m", "ff00aa", updated: old)))
        #expect(!PluginReader.isNewer(Self.plugin("a@m", "ab12cd", updated: old), than: Self.plugin("a@m", "ff00aa", updated: new)))
    }

    @Test func moves() {
        let a = Self.plugin("a@m", "2.0.0")
        #expect(PluginReader.move(a, to: [], marketplaces: [:]) == .copy)
        #expect(PluginReader.move(a, to: [Self.plugin("a@m")], marketplaces: [:]) == .update)
        #expect(PluginReader.move(Self.plugin("a@m"), to: [a], marketplaces: [:]) == .same)
        let other = MarketplaceSource(["source": "github", "repo": "someone/else"])
        #expect(!PluginReader.move(a, to: [], marketplaces: ["m": other]).changes)
        #expect(!PluginReader.move(Self.plugin("a@m", account: true), to: [], marketplaces: [:]).changes)
    }

    @Test func followPlan() {
        var f = PluginFollow(leader: "w")
        let leader = [Self.plugin("new@m"), Self.plugin("hooked@m", code: true), Self.plugin("off@m", on: false), Self.plugin("acct@claude.ai", account: true)]
        let follower = [Self.plugin("off@m"), Self.plugin("own@m")]
        // The follower's own plugin is never touched; one that runs code waits.
        #expect(f.plan(leader: leader, follower: follower, marketplaces: [:]) == [.copy("new@m"), .ask("hooked@m"), .disable("off@m")])
        f.approved = ["hooked@m"]
        #expect(f.plan(leader: leader, follower: follower, marketplaces: [:]).contains(.copy("hooked@m")))
        // Removed by hand from the follower: not brought back.
        f.managed = ["new@m"]
        #expect(f.plan(leader: leader, follower: follower, marketplaces: [:]).first == .skip("new@m"))
        // Gone from the leader: only what the rule installed goes.
        #expect(f.plan(leader: [], follower: [Self.plugin("new@m"), Self.plugin("own@m")], marketplaces: [:]) == [.remove("new@m")])
    }

    @Test func switchingOnCodeAsks() {
        let f = PluginFollow(leader: "w")
        #expect(f.plan(leader: [Self.plugin("h@m", code: true)], follower: [Self.plugin("h@m", on: false, code: true)], marketplaces: [:]) == [.ask("h@m")])
    }

    @Test func noCircles() {
        let rules = ["b": PluginFollow(leader: "a"), "c": PluginFollow(leader: "b")]
        #expect(!PluginFollowStore.allowed("a", follows: "c", in: rules))
        #expect(!PluginFollowStore.allowed("a", follows: "a", in: rules))
        #expect(PluginFollowStore.allowed("d", follows: "c", in: rules))
    }

    static func write(_ path: String, _ text: String) throws {
        try FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try text.write(toFile: path, atomically: true, encoding: .utf8)
    }

    static func marketplace(_ root: String) throws {
        try write("\(root)/.claude-plugin/marketplace.json", #"{"name":"tmk","owner":{"name":"t"},"plugins":[{"name":"plain","source":"./plain","description":"d"},{"name":"hooked","source":"./hooked","description":"d"}]}"#)
        for n in ["plain", "hooked"] {
            try write("\(root)/\(n)/.claude-plugin/plugin.json", #"{"name":"\#(n)","version":"1.0.0","description":"d"}"#)
            try write("\(root)/\(n)/skills/hi/SKILL.md", "---\nname: hi\ndescription: hi\n---\nhi\n")
        }
        try write("\(root)/hooked/hooks/hooks.json", #"{"hooks":{"PostToolUse":[{"matcher":"Edit","hooks":[{"type":"command","command":"true"}]}]}}"#)
    }

    @Test func looksInside() throws {
        let t = NSTemporaryDirectory() + "cb-plugins-\(UUID().uuidString)"
        defer { try? FileManager.default.removeItem(atPath: t) }
        try Self.marketplace(t)
        let plain = PluginReader.contents(of: "\(t)/plain"), hooked = PluginReader.contents(of: "\(t)/hooked")
        #expect(plain.skills == 1 && !plain.asksFirst)
        #expect(hooked.hooks == 1 && hooked.runsCode && hooked.summary == "1 skill, 1 hook")
        // Declared in the marketplace rather than in the plugin, unknown parts, remote connectors, nothing to read.
        #expect(PluginReader.contents(of: "\(t)/plain", marketplaceEntry: ["hooks": ["Stop": [["hooks": [["type": "command"]]]]]]).runsCode)
        #expect(PluginReader.contents(of: "\(t)/plain", marketplaceEntry: ["somethingNew": true]).runsCode)
        let remote = PluginReader.contents(of: "\(t)/plain", marketplaceEntry: ["mcpServers": ["x": ["type": "http", "url": "https://x"]]])
        #expect(remote.needsSetup && !remote.runsCode)
        #expect(PluginReader.contents(of: "\(t)/missing").runsCode)
    }

    /// The whole round with the real `claude`, on throwaway config folders.
    @Test(.enabled(if: ProfileManager.claudeCLI() != nil && ProcessInfo.processInfo.environment["CI"] == nil))
    func realCommands() throws {
        let t = NSTemporaryDirectory() + "cb-plugins-\(UUID().uuidString)"
        defer { try? FileManager.default.removeItem(atPath: t) }
        try Self.marketplace("\(t)/m")
        func code(_ n: String) throws -> ClaudeProfile.Code {
            try FileManager.default.createDirectory(atPath: "\(t)/\(n)", withIntermediateDirectories: true)
            return .init(configDir: "\(t)/\(n)", aliasName: n, shell: "zsh", rcPath: "", ghConfigDir: nil)
        }
        let a = try code("a"), b = try code("b"), ch = PluginChanger(cli: ProfileManager.claudeCLI()!)
        for n in ["plain", "hooked"] { try ch.run(["install", n, "--marketplace", "\(t)/m"], a, false) }
        let from = PluginReader.plugins(configDir: a.configDir)
        #expect(from.map(\.name) == ["hooked", "plain"] && from.allSatisfy(\.enabled))
        func there() -> [InstalledPlugin] { PluginReader.plugins(configDir: b.configDir) }

        let r = try ch.copy(from[1], to: b, isDefault: false, approvedCode: false)
        #expect(r.outcome == .done && r.addedMarketplace == "tmk" && there().first?.enabled == true)
        // Code nobody agreed to ends up switched off.
        let h = try ch.copy(from[0], to: b, isDefault: false, approvedCode: false)
        #expect(h.outcome == .turnedOff && there().first { $0.name == "hooked" }?.enabled == false)

        try Self.write("\(t)/m/plain/.claude-plugin/plugin.json", #"{"name":"plain","version":"1.2.0","description":"d"}"#)
        #expect(try ch.update("plain@tmk", in: b, isDefault: false, approvedCode: false) == .done)
        #expect(there().first { $0.name == "plain" }?.version == "1.2.0")
        try ch.setEnabled("plain@tmk", false, in: b, isDefault: false)
        #expect(there().first { $0.name == "plain" }?.enabled == false)

        try ch.undo(h, in: b, isDefault: false)
        try ch.undo(r, in: b, isDefault: false)
        #expect(there().isEmpty && PluginReader.marketplaces(configDir: b.configDir).isEmpty)
        #expect(throws: PluginError.self) { try ch.run(["install", "nope@tmk"], b, false) }
    }
}
