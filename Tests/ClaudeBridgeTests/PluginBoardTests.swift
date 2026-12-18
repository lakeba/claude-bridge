import Foundation
import Testing
@testable import BridgeCore
@testable import ClaudeBridge

/// The Plugins window's actions with the real `claude`, on throwaway profiles.
@MainActor
@Suite(.serialized, .enabled(if: ProfileManager.claudeCLI() != nil && ProcessInfo.processInfo.environment["CI"] == nil))
struct PluginBoardTests {
    let root = NSTemporaryDirectory() + "cb-board-\(UUID().uuidString)"

    func write(_ path: String, _ text: String) throws {
        let p = "\(root)/\(path)"
        try FileManager.default.createDirectory(atPath: (p as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try text.write(toFile: p, atomically: true, encoding: .utf8)
    }
    func version(_ name: String, _ v: String) throws { try write("m/\(name)/.claude-plugin/plugin.json", #"{"name":"\#(name)","version":"\#(v)"}"#) }

    func setUp(_ installed: [String]) async throws -> PluginBoard {
        let names = ["plain", "other", "hooked"]
        try write("m/.claude-plugin/marketplace.json", #"{"name":"tmk","owner":{"name":"t"},"plugins":["# + names.map { #"{"name":"\#($0)","source":"./\#($0)"}"# }.joined(separator: ",") + "]}")
        for n in names { try version(n, "1.0.0"); try write("m/\(n)/skills/x/SKILL.md", "---\nname: x\ndescription: x\n---\nx\n") }
        try write("m/hooked/hooks/hooks.json", #"{"hooks":{"Stop":[{"hooks":[{"type":"command","command":"true"}]}]}}"#)
        let profiles = try ["a", "b"].map { n -> ClaudeProfile in
            try write("\(n)/.keep", "")
            return ClaudeProfile(name: n, code: .init(configDir: "\(root)/\(n)", aliasName: n, shell: "zsh", rcPath: "", ghConfigDir: nil))
        }
        let ch = PluginChanger(cli: ProfileManager.claudeCLI()!)
        for n in installed { try ch.run(["install", n, "--marketplace", "\(root)/m"], profiles[0].code!, false) }
        let board = PluginBoard(followsURL: URL(fileURLWithPath: "\(root)/follows.json"), profiles: profiles)
        await board.reload()
        return board
    }
    func names(_ b: PluginBoard, _ p: String) -> [String] { (b.plugins[p] ?? []).map { $0.name + ($0.enabled ? "" : " off") } }
    func settle(_ b: PluginBoard) async { while let q = b.queue { await q.value; await Task.yield() } }
    func cleanUp() { try? FileManager.default.removeItem(atPath: root) }

    @Test func dropUndoRemove() async throws {
        defer { cleanUp() }
        let b = try await setUp(["plain", "hooked"])
        b.drop([.init(profile: "a", plugin: "plain@tmk")], on: ["a", "b"])
        #expect(b.ask == nil)
        await settle(b)
        #expect(names(b, "b") == ["plain"], "\(b.message?.text ?? "")")
        b.message?.undo?(); await settle(b)
        #expect(names(b, "b") == [])

        // A plugin with a hook asks, and does nothing until the answer.
        b.drop([.init(profile: "a", plugin: "hooked@tmk")], on: ["b"]); await settle(b)
        #expect(b.ask != nil && names(b, "b") == [])
        b.ask?.confirm(); await settle(b)
        #expect(names(b, "b") == ["hooked"])

        b.setEnabled(.init(profile: "b", plugin: "hooked@tmk"), false); await settle(b)
        b.remove([.init(profile: "b", plugin: "hooked@tmk")]); await settle(b)
        #expect(names(b, "b") == [])
        b.message?.undo?(); await settle(b)
        #expect(names(b, "b") == ["hooked off"])   // put back as it was

        b.drop([.init(profile: "b", plugin: "hooked@tmk")], on: ["a"])
        #expect(b.message?.undo == nil && b.queue == nil)   // already there
    }

    @Test func follow() async throws {
        defer { cleanUp() }
        let b = try await setUp(["plain"])
        let ch = PluginChanger(cli: ProfileManager.claudeCLI()!), a = b.profiles[0].code!
        b.follow("b", "a")
        #expect(b.follows.isEmpty && b.ask?.jobs.count == 1)   // nothing before the yes
        b.ask?.confirm(); await settle(b)
        #expect(names(b, "b") == ["plain"] && b.follows["b"]?.managed == ["plain@tmk"])
        b.ask = nil
        b.follow("a", "b")
        #expect(b.ask == nil && b.message?.failed == true)     // no circles

        // Later the leader gets a safe one, one that runs code, and an update.
        try ch.run(["install", "other@tmk"], a, false)
        try ch.run(["install", "hooked@tmk"], a, false)
        try version("plain", "2.0.0")
        try ch.run(["update", "plain@tmk"], a, false)
        b.followSoon(); await settle(b)
        #expect(names(b, "b") == ["other", "plain"] && b.waiting["b"] == ["hooked@tmk"])
        #expect(b.plugins["b"]?.first { $0.name == "plain" }?.version == "2.0.0")
        b.review("b"); b.ask?.confirm(); await settle(b)
        b.followSoon(); await settle(b)
        #expect(names(b, "b") == ["hooked", "other", "plain"] && b.waiting["b"] == nil)

        // Removed by hand from the follower: stays away. Removed or switched off in the leader: follows.
        b.remove([.init(profile: "b", plugin: "other@tmk")]); await settle(b)
        b.followSoon(); await settle(b)
        #expect(names(b, "b") == ["hooked", "plain"])
        try ch.run(["uninstall", "hooked@tmk"], a, false)
        try ch.run(["disable", "plain@tmk"], a, false)
        b.followSoon(); await settle(b)
        #expect(names(b, "b") == ["plain off"])
        #expect(PluginFollowStore.load(URL(fileURLWithPath: "\(root)/follows.json")) == b.follows)
    }

    /// An update that quietly adds a hook must not run in a profile where nobody agreed to it.
    @Test func updateThatAddsCode() async throws {
        defer { cleanUp() }
        let b = try await setUp(["plain"])
        b.follow("b", "a"); b.ask?.confirm(); await settle(b)
        #expect(b.follows["b"]?.approved == [])
        try version("plain", "2.0.0")
        try write("m/plain/hooks/hooks.json", #"{"hooks":{"Stop":[{"hooks":[{"type":"command","command":"true"}]}]}}"#)
        try PluginChanger(cli: ProfileManager.claudeCLI()!).run(["update", "plain@tmk"], b.profiles[0].code!, false)
        b.followSoon(); await settle(b)
        #expect(b.plugins["b"]?.first?.version == "1.0.0" && b.waiting["b"] == ["plain@tmk"])
    }
}
