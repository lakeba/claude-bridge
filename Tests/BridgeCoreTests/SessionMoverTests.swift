import Foundation
import Testing
@testable import BridgeCore

@Suite struct SessionMoverTests {
    let fm = FileManager.default

    func makeProfile(_ root: URL, _ name: String, records: Bool) throws -> ClaudeProfile {
        let data = root.appendingPathComponent("\(name)-app")
        let code = root.appendingPathComponent(".claude-\(name)")
        try fm.createDirectory(at: code.appendingPathComponent("projects"), withIntermediateDirectories: true)
        if records {
            try fm.createDirectory(at: data.appendingPathComponent("claude-code-sessions/acct/org"), withIntermediateDirectories: true)
        }
        var p = ClaudeProfile(name: name)
        p.desktop = .init(dataDir: data.path, appPath: "/x.app", claudeAppPath: "/x.app", color: nil)
        p.code = .init(configDir: code.path, aliasName: "claude-\(name)", shell: "zsh", rcPath: "/rc", ghConfigDir: nil)
        return p
    }

    @Test func movesHistoryAndAppRecord() throws {
        let root = fm.temporaryDirectory.appendingPathComponent("mover-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: root) }
        let a = try makeProfile(root, "personal", records: true)
        let b = try makeProfile(root, "work", records: true)
        // B already has a record folder (its account uses the Code tab).
        try "{}".write(toFile: "\(b.desktop!.dataDir)/claude-code-sessions/acct/org/local_old.json", atomically: true, encoding: .utf8)

        let cli = "11111111-2222-3333-4444-555555555555"
        let proj = "\(a.code!.configDir)/projects/-Users-me-shop"
        try fm.createDirectory(atPath: "\(proj)/\(cli)/subagents", withIntermediateDirectories: true)
        try #"{"cwd":"/Users/me/shop","sessionId":"x"}"#.write(toFile: "\(proj)/\(cli).jsonl", atomically: true, encoding: .utf8)
        let record: [String: Any] = ["recordKind": "ccd", "sessionId": "local_src", "cliSessionId": cli, "cwd": "/Users/me/shop",
                                     "title": "Shop", "isArchived": false, "lastActivityAt": 1_000, "pinCopyId": "secret-ish",
                                     "remoteMcpServersConfig": [["name": "x"]]]
        let recPath = "\(a.desktop!.dataDir)/claude-code-sessions/acct/org/local_src.json"
        try JSONSerialization.data(withJSONObject: record).write(to: URL(fileURLWithPath: recPath))

        #expect(SessionMover.appSessions(of: a).map(\.title) == ["Shop"])
        #expect(SessionMover.appSessions(of: a).first?.isScheduledRun == false)
        let r = try SessionMover.move(cliSessionId: cli, appRecord: recPath, from: a, to: b)
        #expect(fm.fileExists(atPath: "\(b.code!.configDir)/projects/-Users-me-shop/\(cli).jsonl"))
        #expect(fm.fileExists(atPath: "\(b.code!.configDir)/projects/-Users-me-shop/\(cli)/subagents"))
        #expect(fm.fileExists(atPath: "\(proj)/\(cli).jsonl"))   // original kept
        let movedPath = try #require(r.appRecordPath)
        let moved = try #require(SessionMover.readJSON(movedPath))
        #expect(moved["title"] as? String == "Shop (from Personal)")
        #expect(moved["cliSessionId"] as? String == cli)
        #expect(moved["sessionId"] as? String != "local_src")
        #expect(moved["pinCopyId"] == nil && moved["remoteMcpServersConfig"] == nil)
        #expect(SessionMover.appSessions(of: b).map(\.title) == ["Shop (from Personal)"])

        #expect(throws: SessionMover.MoveError.self) { try SessionMover.move(cliSessionId: cli, appRecord: recPath, from: a, to: b) }

        try SessionMover.archive(recordAt: recPath)
        #expect(SessionMover.isArchived(recPath))
        #expect(SessionMover.appSessions(of: a).isEmpty)
        #expect(SessionMover.readJSON(recPath)?["title"] as? String == "Shop")

        try SessionMover.trash(recordAt: recPath, cliSessionId: cli, codeFolder: a.code!.configDir)
        #expect(!fm.fileExists(atPath: recPath))
        #expect(!fm.fileExists(atPath: "\(proj)/\(cli).jsonl"))
        #expect(!fm.fileExists(atPath: "\(proj)/\(cli)"))
        #expect(fm.fileExists(atPath: "\(b.code!.configDir)/projects/-Users-me-shop/\(cli).jsonl"))   // the copy stays
    }

    @Test func refusesUnknownRecordFormat() throws {
        let root = fm.temporaryDirectory.appendingPathComponent("mover-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: root) }
        let a = try makeProfile(root, "a", records: true)
        let b = try makeProfile(root, "b", records: false)
        let cli = "abc"
        try fm.createDirectory(atPath: "\(a.code!.configDir)/projects/p", withIntermediateDirectories: true)
        try "{}".write(toFile: "\(a.code!.configDir)/projects/p/\(cli).jsonl", atomically: true, encoding: .utf8)
        let rec = "\(a.desktop!.dataDir)/claude-code-sessions/acct/org/local_x.json"
        try #"{"kind":"new-format"}"#.write(toFile: rec, atomically: true, encoding: .utf8)
        #expect(throws: SessionMover.MoveError.self) { try SessionMover.move(cliSessionId: cli, appRecord: rec, from: a, to: b) }
        #expect(!fm.fileExists(atPath: "\(b.code!.configDir)/projects/p/\(cli).jsonl"))
        // A terminal session (no record) still moves; with no record folder in B there is no app record.
        let r = try SessionMover.move(cliSessionId: cli, appRecord: nil, from: a, to: b)
        #expect(r.appRecordPath == nil)
    }

    @Test func estimatesFirstReply() {
        let r = UsageRecord(time: Date(), model: "claude-opus-5-5", input: 10, output: 90, cacheWrite5m: 0, cacheWrite1h: 900,
                            cacheRead: 99_000, fast: false, project: "p", session: "s")
        let e = SessionMover.firstReplyCost([r])!
        #expect(e.tokens == 100_000)
        #expect(abs(e.dollars - 0.8) < 1e-9)
    }
}
