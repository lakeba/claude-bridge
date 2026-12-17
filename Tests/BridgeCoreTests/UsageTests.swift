import Foundation
import Testing
@testable import BridgeCore

@Suite struct UsageTests {
    func line(id: String, req: String, model: String = "claude-opus-5-5", out: Int, speed: String = "standard",
              ts: String = "2026-12-17T10:00:00.000Z") -> String {
        """
        {"type":"assistant","timestamp":"\(ts)","cwd":"/Users/me/Projects/shop","sessionId":"s1","requestId":"\(req)","message":{"id":"\(id)","model":"\(model)","content":[{"type":"text","text":"hi"}],"usage":{"input_tokens":1000,"output_tokens":\(out),"cache_read_input_tokens":2000,"cache_creation_input_tokens":500,"cache_creation":{"ephemeral_5m_input_tokens":0,"ephemeral_1h_input_tokens":500},"speed":"\(speed)"}}}
        """
    }

    @Test func parsesAndDeduplicatesRepliesSplitOverLines() {
        let text = [line(id: "m1", req: "r1", out: 10), line(id: "m1", req: "r1", out: 40),
                    #"{"type":"user","message":{"role":"user","content":"x"}}"#,
                    line(id: "m2", req: "r2", model: "<synthetic>", out: 5),
                    line(id: "m3", req: "r3", out: 7)].joined(separator: "\n") + "\n"
        let rs = UsageScanner.parse(Data(text.utf8))
        #expect(rs.count == 2)
        #expect(rs[0].output == 40)
        #expect(rs[0].project == "shop")
        #expect(rs[0].cacheWrite1h == 500)
    }

    @Test func estimatesCost() throws {
        let r = try #require(UsageScanner.parse(Data((line(id: "m", req: "r", out: 1000) + "\n").utf8)).first)
        // 1000×4 + 1000×20 + 500×4×2 + 2000×0.20 = 4000 + 20000 + 4000 + 400 = 28400 per million
        #expect(abs(r.cost! - 0.0284) < 1e-9)
        var fast = r; fast.fast = true
        #expect(abs(fast.cost! - 0.0568) < 1e-9)
        var unknown = r; unknown.model = "claude-unknown-9"
        #expect(unknown.cost == nil)
        #expect(Pricing.rate(for: "claude-opus-5-5")?.input == 4)
        #expect(Pricing.rate(for: "claude-opus-5")?.input == 5)
    }

    @Test func scansIncrementally() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("usage-\(UUID().uuidString)")
        let proj = dir.appendingPathComponent("projects/p")
        try FileManager.default.createDirectory(at: proj, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = proj.appendingPathComponent("s.jsonl")
        let now = UsageScanner.iso.string(from: Date())
        try (line(id: "a", req: "1", out: 1, ts: now) + "\n").write(to: file, atomically: true, encoding: .utf8)
        let scanner = UsageScanner(cacheURL: dir.appendingPathComponent("cache.json"))
        #expect(scanner.scan(configDirs: [dir.path])[dir.path]?.count == 1)
        let h = try FileHandle(forWritingTo: file); h.seekToEndOfFile()
        h.write(Data((line(id: "b", req: "2", out: 2, ts: now) + "\n" + "{\"partial").utf8)); try h.close()
        #expect(scanner.scan(configDirs: [dir.path])[dir.path]?.count == 2)
        // A fresh scanner reads the cache instead of starting over.
        let again = UsageScanner(cacheURL: dir.appendingPathComponent("cache.json"))
        #expect(again.scan(configDirs: [dir.path])[dir.path]?.count == 2)
    }

    @Test func reports() {
        let cal = Calendar.current
        let now = Date()
        func rec(_ daysAgo: Int, _ project: String) -> UsageRecord {
            UsageRecord(time: cal.date(byAdding: .day, value: -daysAgo, to: now)!, model: "claude-sonnet-5-5", input: 1_000_000,
                        output: 0, cacheWrite5m: 0, cacheWrite1h: 0, cacheRead: 0, fast: false, project: project, session: "s")
        }
        let rs = [rec(0, "a"), rec(0, "b"), rec(3, "a")]
        let days = UsageReport.daily(rs, days: 7, now: now)
        #expect(days.count == 7)
        #expect(days.last!.1 == 4)
        #expect(UsageReport.grouped(rs) { $0.project }.first?.0 == "a")
        #expect(UsageReport.csv([("Work", rs)]).split(separator: "\n").count == 4)
        #expect(UsagePeriod.week.start(now: now) <= cal.startOfDay(for: now))
    }
}
