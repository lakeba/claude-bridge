import Foundation
import Testing
@testable import BridgeCore

@Suite struct SessionCleanupTests {
    let now = Date()
    func s(_ id: String, title: String = "S", daysAgo: Double = 0, turns: Int? = 3, task: String? = nil, starred: Bool = false) -> SessionMover.AppSession {
        let t = now.addingTimeInterval(-daysAgo * 86_400)
        return .init(path: "/r/\(id).json", sessionId: "local_\(id)", cliSessionId: id, title: title, cwd: "/p", lastActivity: t,
                     scheduledTaskId: task, isStarred: starred, completedTurns: turns, created: t)
    }

    @Test func sortsWhatCanGo() throws {
        let code = FileManager.default.temporaryDirectory.appendingPathComponent("cleanup-\(UUID().uuidString)")
        let proj = code.appendingPathComponent("projects/p")
        try FileManager.default.createDirectory(at: proj, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: code) }
        let all = [s("fresh"), s("old", daysAgo: 40), s("empty", daysAgo: 1, turns: 0), s("justmade", turns: 0),
                   s("run1", daysAgo: 2, task: "t"), s("run2", daysAgo: 1, task: "t"), s("star", daysAgo: 90, starred: true),
                   s("allowed", title: "Lead", daysAgo: 90), s("busy", daysAgo: 90), s("gone", daysAgo: 1)]
        for x in all where x.cliSessionId != "gone" { try "{}".write(to: proj.appendingPathComponent("\(x.cliSessionId).jsonl"), atomically: true, encoding: .utf8) }
        let plan = SessionCleanup.plan(all, codeFolder: code.path, running: ["busy"], allowedNames: ["Lead"], now: now)
        func ids(_ k: SessionCleanup.Kind) -> [String] { (plan.byKind[k] ?? []).map(\.cliSessionId) }
        #expect(ids(.broken) == ["gone"])
        #expect(ids(.empty) == ["empty"])
        #expect(ids(.oldScheduledRuns) == ["run1"])
        #expect(ids(.unused) == ["old"])
        #expect(plan.total == 4)
    }
}
